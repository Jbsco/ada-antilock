#!/usr/bin/env python3
"""Test tools/gen-vehicle.py on random vehicle files, against a second reading of docs/parameters.md that uses no YAML parser.

Each file is composed from keys and values whose meaning is known, most often a right file with one fault put in.
Usage: test-gen-vehicle-random.py [FILES [SEED]]"""
import base64
import concurrent.futures
import contextlib
import datetime
import importlib.util
import io
import pathlib
import random
import re
import sys
import tempfile

# The generator is loaded as a module, and leaves no cache of it in the tree.
sys.dont_write_bytecode = True
ROOT = pathlib.Path(__file__).resolve().parent.parent
SPEC = re.sub(r"--.*", "", (ROOT / "core/src/antilock-parameters.ads").read_text())
UNITS = (ROOT / "core/src/antilock-units.ads").read_text()
TYPES = {name: (int(low), int(high)) for name, low, high in re.findall(r"type (\w+)\s+is range (\S+) \.\. (\S+);", UNITS)}
MERGE, NOT_DECIMAL, NOT_A_SCALAR = object(), object(), object()
DATE = datetime.date(2026, 1, 2)
# A key or a value is its text with what it is read as.
WRONG = [("sixty", "sixty"), ("'60'", "60"), ("0X3C", "0X3C"), ("60.0", 60.0), ("2.5", 2.5), ("", None), ("~", None), ("[]", []), ("[60]", [60]), ("''", ""), ("{}", {}), ("yes", True), ("off", False),
         ("-1", -1), ("0", 0), ("1", 1), ("'no'", "no"), ("y", "y"), ("6.0e+1", 60.0), ("!!float 60", 60.0), ("99_999_999", 99999999), ("5", 5), ("60", 60), ("300", 300), ("5000", 5000)] \
    + [("!!set {}", set()), ("!!set {teeth}", {"teeth"}), ("!!binary aGk=", b"hi"), ("2026-01-02", DATE), ("=", "="), ("'<<'", "<<")] \
    + [(text, NOT_DECIMAL) for text in ("060", "0x3c", "0b11", "1:00", "0300", "-010", "-000", "0_", "00", "!!int 6-0", "!!int ' 60'", "!!int '60 '", "!!int \u0666\u0660", "!!bool 1")] \
    + [(text, NOT_DECIMAL) for text in ("!!int _60", "!!int +_60", "!!int -_60")] \
    + [(text, NOT_A_SCALAR) for text in ("!!int {=: 60}", "!!bool {=: yes}", "!!str {=: teeth}", "!!float {=: 60}", "!!null {=: ~}", "{=: 60, =: 60}")]
HEADINGS = [(text, text) for text in ("a", "b", "Cycle", "cycle", "teeth", "slip_release", "default")] \
    + [("7", 7), ("+7", 7), ("7.0", 7.0), ("yes", True), ("on", True), ("1", 1), ("'<<'", "<<"), ("'7'", "7"), ("2.5", 2.5), ("~", None), ("=", "="), ("2026-01-02", DATE), ("!!binary aGk=", b"hi")]
ODD = [("0", 0), ("12", 12), ("101", 101), ("-3", -3), ("3.0", 3.0), ("yes", True), ("'3'", "3"), ("Default", "Default"), ("a", "a"), ("~", None)] \
    + [("!!str {=: teeth}", NOT_A_SCALAR), ("!!int {=: 3}", NOT_A_SCALAR)] \
    + [(text, NOT_DECIMAL) for text in ("010", "03", "0x3", "0b11", "1:1")]


class Group:
    def __init__(self, entries=()):
        self.entries = list(entries)  # each a key with a value, a group or, for a merge key, a list of groups


class Refused(Exception):
    pass


def fields(record):
    """Fields of a record: name in lower case -> name, range or None for a Boolean, and default."""
    found = re.findall(r"(\w+)\s*: (\w+)(?: range (\S+) \.\. (\S+))? *:= (\w+);", SPEC.split(f"type {record} is record")[1].split("end record")[0])
    return {name.lower(): (name, None if kind == "Boolean" else tuple(int(end) for end in ((low, high) if low else TYPES[kind])), default)
            for name, kind, low, high, default in found}


SET, MAP = fields("Set"), fields("Thresholds")
# The range of its type, for each field with a range of its own.
WIDE = {name.lower(): TYPES[kind] for name, kind in re.findall(r"(\w+)\s*: (\w+) range", SPEC)}
CONDITIONS = [(left.lower(), sign, right.lower()) for left, sign, right in re.findall(r"P(?:\.Maps \(M\))?\.(\w+) (<=?) P(?:\.Maps \(M\))?\.(\w+)", SPEC)]


def groups_of(value):
    """A group and each one in it, or those of a list."""
    if isinstance(value, list):
        return [g for part in value for g in groups_of(part)]
    return [value] + [g for _, part in value.entries for g in groups_of(part)] if isinstance(value, Group) else []


def merged(group):
    """What PyYAML reads a group as: the keys of its merge key, from the last group of a list to the first, then its own. A key equal to an earlier one gives that one its value."""
    pairs = []
    for value in [value for key, value in group.entries if key[1] is MERGE]:
        if isinstance(value, tuple):
            # A set is a group whose keys have no value.
            if value[1] not in ({}, []) and not isinstance(value[1], set):
                raise Refused
            pairs += [(read, ("", None)) for read in value[1]]
            continue
        for part in reversed(value if isinstance(value, list) else [value]):
            pairs += merged(part)
    read_as = []
    for read, value in pairs + [(key[1], value) for key, value in group.entries if key[1] is not MERGE]:
        same = [n for n, (known, _) in enumerate(read_as) if known == read]
        if same:
            read_as[same[0]] = (read_as[same[0]][0], value)
        else:
            read_as.append((read, value))
    return read_as


def values_of(pairs, record, base):
    """Values of a record with those given, each as its text in the package, or Refused."""
    values = dict(base)
    names = [str(read).lower() for read, _ in pairs]
    for name, (_, value) in zip(names, pairs):
        read = None if isinstance(value, Group) else value[1]
        if names.count(name) > 1 or name not in record:
            raise Refused
        limits = record[name][1]
        if type(read) is not (bool if limits is None else int) or limits and not limits[0] <= read <= limits[1]:
            raise Refused
        values[name] = str(read)
    return values


def check_conditions(values):
    for left, sign, right in CONDITIONS:
        if left in values:
            first, second = int(values[left]), int(values[right])
            if not (first < second or sign == "<=" and first == second):
                raise Refused


def leaves(pairs):
    """Keys with their values from under any heading. A group with nothing in it is a value."""
    for read, value in pairs:
        inside = merged(value) if isinstance(value, Group) else []
        yield from leaves(inside) if inside else [(read, value)]


def answer(tree):
    """Values that the package of a file has, or None for a file to refuse."""
    try:
        for group in groups_of(tree):
            keys = [(key[1] is MERGE, key[1]) for key, _ in group.entries]
            if any(keys.count(key) > 1 for key in keys) or any(part[1] in (NOT_DECIMAL, NOT_A_SCALAR) for entry in group.entries for part in entry if isinstance(part, tuple)):
                raise Refused
        top = merged(tree)
        of_set = values_of(list(leaves((read, value) for read, value in top if read != "maps")), SET, {name: field[2] for name, field in SET.items()})
        check_conditions(of_set)
        maps = dict(top).get("maps", Group())
        if isinstance(maps, tuple) and maps[1] not in (None, {}) or isinstance(maps, tuple) and maps[1] in (0, []):
            raise Refused
        of_position = {}
        for read, value in merged(maps) if isinstance(maps, Group) else []:
            if read != "default" and not (type(read) is int and 1 <= read <= 11) or isinstance(value, tuple) and value[1] is not None and value[1] != {}:
                raise Refused
            of_position[read] = merged(value) if isinstance(value, Group) else []
        default = values_of(of_position.get("default", []), MAP, {name: field[2] for name, field in MAP.items()})
        of_maps = [values_of(of_position.get(position, []), MAP, default) for position in range(1, 12)]
        for values in of_maps:
            check_conditions(values)
    except Refused:
        return None
    return [(record[name][0], value) for record, values in [(SET, of_set)] + [(MAP, values) for values in of_maps] for name, value in values.items()]


class Composer(random.Random):
    """Composes a vehicle file, and writes it in one of the many ways that YAML has."""

    def value(self, record, name):
        limits, default = record[name][1:]
        if limits is None:
            return self.choice([("yes", True), ("true", True), ("ON", True), ("!!bool yes", True), ("no", False), ("False", False), ("off", False)])
        near = [int(record[other][2]) + self.choice((-1, 0, 1)) for left, _, right in CONDITIONS if name in (left, right) for other in (left, right)]
        read = min(max(self.choice([int(default), int(default), *limits, self.randint(*limits), *near]), limits[0]), limits[1])
        return self.choice([str(read), str(read), f"+{read}", f"{read:_}", f"!!int {read}", f'!!int "{read}"'] + [f"{read}_"] * (read > 0)), read

    def wrong(self, entry=None):
        """A value of any kind or, in place of an entry's own, that number written in another way or one near or far past its range."""
        key, value = entry or (("", None), None)
        limits = {**SET, **MAP}.get(str(key[1]).lower(), ("", None))[1]
        if limits and self.random() < 0.3:
            return self.past(str(key[1]).lower())
        if limits and limits[0] == 0 and self.random() < 0.2:
            return self.choice(["0_", "00", "-00", "0_0", "+0_"]), NOT_DECIMAL
        if str(key[1]).lower() in SET and limits is None and self.random() < 0.5:
            return self.choice([("1", 1), ("0", 0), ("'no'", "no"), ("'yes'", "yes"), ("y", "y"), ("!!bool {=: yes}", NOT_A_SCALAR), ("~", None)])
        if isinstance(value, tuple) and type(value[1]) is int and self.random() < 0.5:
            sign, size = "-" if value[1] < 0 else "", abs(value[1])
            texts = [f"0{size:o}", f"00000{size:o}", f"0_{size:o}", hex(size), bin(size)] + [f"{size // 60}:{size % 60:02}"] * (size > 59)
            return sign + self.choice(texts), NOT_DECIMAL
        return self.choice([one for one in WRONG if key[1] is not MERGE or one[1] is not NOT_A_SCALAR])

    def past(self, name):
        """A value outside the range of a field: next to it, at a distance of any size, or in the range of its type."""
        low, high = {**SET, **MAP}[name][1]
        far, (least, most) = self.randint(1, 10 ** self.randint(0, 12)), WIDE.get(name, (low, high))
        values = [low - 1, high + 1, low - far, high + far]
        if least < low:
            values += [least, self.randint(least, low - 1)]
        if most > high:
            values += [most, self.randint(high + 1, most)]
        read = self.choice(values)
        return str(read), read

    def key(self, name):
        name = self.choice([name, name, name, name.title(), name.upper()])
        return self.choice([name, name, name, f"'{name}'", f'"{name}"', f"!!str {name}"]), name

    def near(self, name=None):
        """A key that is almost the name of a field."""
        name = name or self.choice(list({**SET, **MAP}))
        marked = [name[:place] + mark + name[place:] for mark in "\n\t \u00a0\u00ad\u200b\ufeff" for place in (0, 1, 99)]
        read = self.choice([self.choice(marked), self.choice(marked), name.replace("_", "-", 1), name.replace("_", " ", 1), name.replace("_", "__", 1),
                            name.replace("s", "\u017f", 1), name[:-1], name + "s", f"a.{name}", name + ":", name.encode(), "".join(chr(ord(c) + 0xFEE0) for c in name), name + "_"])
        if isinstance(read, bytes):
            return "!!binary " + base64.b64encode(read).decode(), read
        return '"' + read.encode("unicode_escape").decode().replace("\\x", "\\u00") + '"', read

    def some(self, record, most):
        if self.random() < 0.04:
            most = len(record)
            return [(self.key(name), self.value(record, name)) for name in self.sample(list(record), self.randint(most - 2, most))]
        return [(self.key(name), self.value(record, name)) for name in self.sample(list(record), self.randrange(most + 1))]

    def with_merge(self, group, others):
        """Move entries of a group under a merge key, some of them with another value left in place."""
        parts = [Group() for _ in range(self.randint(1, 2))]
        for entry in list(group.entries):
            if self.random() < 0.5:
                self.choice(parts).entries.append(entry)
                if self.random() < 0.6:
                    group.entries.remove(entry)
                elif self.random() < 0.5:
                    parts[-1].entries = [other for other in parts[-1].entries if other is not entry] + [(entry[0], self.wrong(entry))]
        parts += self.sample(others, min(len(others), self.randrange(2)))
        group.entries.insert(self.randint(0, len(group.entries)), ((self.choice(["<<", "<<", "!!merge x"]), MERGE), parts[0] if len(parts) == 1 else parts))

    def right(self):
        tree = Group()
        groups = [tree]
        for _ in range(self.choice((0, 1, 2, 3, 4, 14))):
            heading, parent = self.choice(HEADINGS), self.choice(groups)
            if heading[1] not in [key[1] for key, _ in parent.entries]:
                groups.append(Group())
                parent.entries.append((heading, groups[-1]))
        for entry in self.some(SET, 6) + [(self.key("rear_axle_combined"), self.value(SET, "rear_axle_combined"))] * (self.random() < 0.2):
            if entry[0][1].lower() not in [key[1].lower() for group in groups for key, value in group.entries if isinstance(value, tuple)]:
                self.choice(groups).entries.append(entry)
        for group in reversed(groups):
            group.entries = [entry for entry in group.entries if not isinstance(entry[1], Group) or entry[1].entries]
        if self.random() < 0.8:
            maps, others = Group(), []
            for key in self.sample([("default", "default")] * 3 + [(self.choice([str(n), str(n), f"+{n}"]), n) for n in range(1, 12)], self.randrange(6)):
                if key[1] not in [other[1] for other, _ in maps.entries]:
                    group = self.choice(others) if others and self.random() < 0.15 else Group(self.some(MAP, 3))
                    if self.random() < 0.25 and group not in others:
                        self.with_merge(group, others)
                    others.append(group)
                    maps.entries.append((key, group if group.entries else self.choice([("", None), ("{}", {}), group])))
            tree.entries.append((("maps", "maps"), maps))
            groups.append(maps)
        for group in groups:
            self.shuffle(group.entries)
            if self.random() < 0.1:
                self.with_merge(group, [])
        return tree

    def fault(self, tree):
        """Put one fault, or what looks like one, in a file."""
        group = self.choice(groups_of(tree))
        maps = [value for key, value in tree.entries if key[1] == "maps" and isinstance(value, Group)]
        place = self.randint(0, len(group.entries))
        kind = self.randrange(11)
        if kind <= 1 and group.entries:
            key, value = self.choice(group.entries)
            other = self.choice([value, self.wrong((key, value)), Group([(self.key("teeth"), ("60", 60))])]) if key[1] is not MERGE else self.choice([Group(self.some(SET, 2)), ("[]", [])])
            text = f"!!str '{key[1]}'" if isinstance(key[1], str) and self.random() < 0.5 else self.choice(["<<", "!!merge m", "!!merge n"]) if key[1] is MERGE else key[0]
            if self.random() < 0.3:
                n = group.entries.index((key, value))
                group.entries[n] = (key, self.wrong((key, value)))
            group.entries.insert(place, ((text, key[1]), other))
        elif kind == 2:
            entries = [(g, entry) for g in groups_of(tree) for entry in g.entries if isinstance(entry[1], tuple) and str(entry[0][1]).lower() in {**SET, **MAP}]
            if entries:
                home, entry = self.choice(entries)
                name, same = entry
                record = SET if str(name[1]).lower() in SET else MAP
                group.entries.insert(place, (self.key(str(name[1]).lower()), self.choice([same, self.wrong((name, same)), self.value(record, str(name[1]).lower())])))
                if self.random() < 0.4:
                    # The first of the two with a value of any kind.
                    at = next(n for n, other in enumerate(home.entries) if other is entry)
                    kind = self.choice(sorted({type(read).__name__ for _, read in WRONG}))
                    home.entries[at] = (name, self.choice([one for one in WRONG if type(one[1]).__name__ == kind]))
        elif kind == 3 and group.entries:
            n = self.randrange(len(group.entries))
            key = group.entries[n][0]
            if isinstance(group.entries[n][1], tuple) and str(key[1]).lower() in {**SET, **MAP} and self.random() < 0.3:
                # A right value under a name that is almost its field's.
                group.entries[n] = (self.near(str(key[1]).lower()), group.entries[n][1])
            else:
                group.entries[n] = (key, self.wrong(group.entries[n]))
        elif kind == 4 and group.entries:
            n = self.randrange(len(group.entries))
            group.entries[n] = (self.choice(ODD), group.entries[n][1])
        elif kind == 5:
            unknown = (self.key(self.choice(["nothing", "teet", "teeth_", "maps", "Maps"])), self.wrong())
            twice = self.choice(HEADINGS + ODD)
            group.entries.insert(self.randint(0, len(group.entries)), (twice, self.choice([self.wrong(), Group([(self.key("teeth"), ("60", 60))])])))
            group.entries.insert(place, self.choice([unknown, (self.near(), self.choice([("60", 60), ("300", 300), self.wrong()])), (twice, self.wrong()), *self.some({**SET, **MAP}, 3)]))
        elif kind == 6 and maps:
            tree.entries = [entry for entry in tree.entries if entry[1] is not maps[0]]
            inside = groups_of(maps[0])
            self.choice([g for g in groups_of(tree) if g not in inside]).entries.append((self.choice([("maps", "maps"), ("Maps", "Maps"), ("map", "map")]), maps[0]))
        elif kind == 7 and maps:
            key = self.choice(ODD)
            maps[0].entries.insert(self.randint(0, len(maps[0].entries)), (key, self.choice([("", None), Group(self.some(MAP, 2))])))
        elif kind in (8, 9):
            self.at_condition(tree, maps)
        elif kind == 10:
            entries = [(g, n) for g in groups_of(tree) for n, (key, value) in enumerate(g.entries) if isinstance(value, tuple) and {**SET, **MAP}.get(str(key[1]).lower(), ("", None))[1]]
            if entries:
                home, n = self.choice(entries)
                home.entries[n] = (home.entries[n][0], self.past(str(home.entries[n][0][1]).lower()))

    def at_condition(self, tree, maps):
        """Give the two sides of a condition of Valid values next to each other, or one side a value next to the other's default."""
        left, _, right = self.choice(CONDITIONS)
        record = SET if left in SET else MAP
        middle = self.randint(max(record[left][1][0], record[right][1][0]), min(record[left][1][1], record[right][1][1]))
        values = {left: middle + self.choice((-1, 0, 0, 1)), right: middle}
        if self.random() < 0.3:
            side, other = self.sample((left, right), 2)
            values = {side: int(record[other][2]) + self.choice((-1, 0, 1))}
        if record is MAP and not maps:
            maps = [Group()]
            tree.entries.append((("maps", "maps"), maps[0]))
        inside = groups_of(maps[0]) if maps else []
        for name, read in values.items():
            if record is SET:
                group = self.choice([g for g in groups_of(tree) if g not in inside])
            else:
                key = self.choice([("default", "default"), ("default", "default"), *[(str(n), n) for n in self.sample(range(1, 12), 2)]])
                found = [value for other, value in maps[0].entries if other[1] == key[1] and isinstance(value, Group)]
                if not found:
                    found = [Group()]
                    maps[0].entries = [entry for entry in maps[0].entries if entry[0][1] != key[1]] + [(key, found[0])]
                group = found[0]
            read = min(max(read, record[name][1][0]), record[name][1][1])
            group.entries = [entry for entry in group.entries if str(entry[0][1]).lower() != name] + [(self.key(name), (str(read), read))]
            self.shuffle(group.entries)

    def write(self, tree):
        """Text of a file. A group in two places is written once, with an alias for the other."""
        everywhere, written = [id(group) for group in groups_of(tree)], {}

        def key_text(key, before):
            for (text, read), name in before:
                if read == key[1] and type(read) is type(key[1]) and name and self.random() < 0.5:
                    return f"*{name} ", ""
            name = f"k{len(everywhere)}_{self.randrange(10 ** 9)}" if self.random() < 0.1 and key[1] is not MERGE else ""
            return (f"&{name} " if name else "") + key[0], name

        def text(value, pad, flow):
            if isinstance(value, tuple):
                return f" {value[0]}"
            if isinstance(value, list):
                return " [" + ",".join(text(part, pad, True) for part in value) + "]"
            if id(value) in written:
                return f" *{written[id(value)]}"
            anchor = ""
            if everywhere.count(id(value)) > 1:
                written[id(value)] = f"g{len(written)}"
                anchor = f" &{written[id(value)]}"
            flow = flow or not value.entries or self.random() < 0.3
            rows, before = [], []
            for key, inner in value.entries:
                shown, name = key_text(key, before)
                before.append((key, name))
                asked = not flow and self.random() < 0.1
                rows.append(f"? {shown}\n{pad}:" if asked else f"{shown}:")
                rows[-1] += text(inner, pad + "  ", flow)
            return anchor + (" {" + ", ".join(rows) + "}" if flow else "".join(f"\n{pad}{row}" for row in rows))
        return text(tree, "", False).lstrip("\n") + "\n"


def check(part):
    """Failures over a share of the files, and how many of them are to be taken."""
    count, seed = part
    module = importlib.util.spec_from_file_location("gen_vehicle", ROOT / "tools/gen-vehicle.py")
    generator = importlib.util.module_from_spec(module)
    module.loader.exec_module(generator)
    composer, wrong, taken = Composer(seed), [], 0
    with tempfile.TemporaryDirectory() as folder:
        source, target = pathlib.Path(folder) / "v.yaml", pathlib.Path(folder) / "antilock-vehicle.ads"
        for _ in range(count):
            tree = composer.right()
            while answer(tree) is None and composer.random() < 0.9:
                tree = composer.right()
            for _ in range(composer.choice((0, 0, 1, 1, 1, 2))):
                composer.fault(tree)
            vehicle, expected = composer.write(tree), answer(tree)
            if composer.random() < 0.01:
                vehicle, expected = composer.choice([("[]\n", None), ("false\n", None), ("''\n", None), (vehicle + "---\n" + vehicle, None)])
            source.write_text(vehicle)
            sys.argv = ["gen-vehicle.py", str(source), str(target)]
            code, said = 0, io.StringIO()
            with contextlib.redirect_stdout(said), contextlib.redirect_stderr(said):
                try:
                    generator.main()
                except SystemExit as end:
                    code = end.code
                except Exception as fault:
                    wrong.append(f"{vehicle!r}: {type(fault).__name__}: {fault}")
                    continue
            found = None if code else re.findall(r"(\w+) => ([^,()]+)", target.read_text())
            if found != expected or target.exists() != (expected is not None):
                wrong.append(f"{vehicle!r}: expected {'a refusal' if expected is None else 'its package'}, got {code or 'another package' if expected else 'a package'}: {said.getvalue()[-200:]}")
            taken += expected is not None
            target.unlink(missing_ok=True)
    return wrong, taken


if __name__ == "__main__":
    count, seed = [int(text) for text in sys.argv[1:]] + [20000, 1][len(sys.argv) - 1:]
    with concurrent.futures.ProcessPoolExecutor(4) as pool:
        parts = list(pool.map(check, [(count // 4, f"{seed}.{n}") for n in range(4)]))
    failures = [line for wrong, _ in parts for line in wrong]
    for line in failures[:20]:
        print(f"test-gen-vehicle-random: {line}")
    share = sum(taken for _, taken in parts) / (count // 4 * 4)
    if not 0.2 < share < 0.6:
        failures.append("")
        print(f"test-gen-vehicle-random: {share:.0%} of the files are to be taken, so one side is hardly tested")
    sys.exit(1 if failures else 0)
