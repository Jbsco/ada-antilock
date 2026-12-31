#!/usr/bin/env python3
"""Generate the Antilock.Vehicle package from a vehicle YAML file.

Every field of Antilock.Parameters.Set and Antilock.Parameters.Thresholds is read from the
Ada specification with its range and default, and each condition between fields from
Antilock.Parameters.Valid there, so the YAML is checked against what the controller
declares. A field given twice and a number not in decimal are refused, since PyYAML
reads both without a message."""
import argparse
import operator
import pathlib
import re
import sys

try:
    import yaml
except ImportError:
    sys.exit("gen-vehicle: PyYAML is required (python3-yaml)")

ROOT = pathlib.Path(__file__).resolve().parent.parent
SPEC = ROOT / "core" / "src" / "antilock-parameters.ads"
MAP_COUNT = 11
OPERATORS = {"<=": operator.le, "<": operator.lt}


class Loader(yaml.SafeLoader):
    """Safe loader that notes each key given twice in one group and each integer not written in decimal."""

    # SafeLoader's own reads a group with the key = as the value of that key.
    construct_scalar = yaml.constructor.BaseConstructor.construct_scalar

    def __init__(self, stream):
        super().__init__(stream)
        self.errors = []
        self.compared = set()
        self.deep_construct = True

    def flatten_mapping(self, node):
        """Compare the keys that a group is written with, before PyYAML adds those of a merge key to it."""
        if node not in self.compared:
            self.compared.add(node)
            seen = set()
            for key, _ in node.value:
                merge = key.tag == "tag:yaml.org,2002:merge"
                name = "<<" if merge else self.construct_object(key)
                if (merge, name) in seen:
                    self.errors.append(f"line {key.start_mark.line + 1}: {name} is given twice")
                seen.add((merge, name))
        super().flatten_mapping(node)

    def construct_yaml_int(self, node):
        text = self.construct_scalar(node)
        if re.fullmatch(r"[-+]?(0|[1-9][0-9_]*)", text):
            return number(text)
        self.errors.append(f"line {node.start_mark.line + 1}: {text} is not a decimal integer")
        return text


Loader.add_constructor("tag:yaml.org,2002:int", Loader.construct_yaml_int)
Loader.add_constructor("tag:yaml.org,2002:value", Loader.construct_yaml_str)


def ada_text(path):
    """An Ada file without its comments."""
    return re.sub(r"--.*", "", path.read_text())


def number(text):
    return int(text.replace("_", ""))


def type_ranges(units_path):
    """Integer types of Antilock.Units: name -> (low, high)."""
    ranges = {}
    for m in re.finditer(r"type\s+(\w+)\s+is\s+range\s+(-?[\d_]+)\s*\.\.\s*(-?[\d_]+)\s*;", ada_text(units_path)):
        ranges[m.group(1).lower()] = (number(m.group(2)), number(m.group(3)))
    return ranges


def record_fields(spec_text, record):
    """Fields of a record type: name -> dict(type, low, high, default), in declaration order."""
    body = re.search(r"type\s+" + record + r"\s+is\s+record(.*?)end\s+record;", spec_text, re.S).group(1)
    fields = {}
    pattern = re.compile(r"^\s*(\w+)\s*:\s*(\w+)(?:\s+range\s+(-?[\d_]+)\s*\.\.\s*(-?[\d_]+))?\s*:=\s*(.+?);\s*$", re.M)
    for m in pattern.finditer(body):
        name, kind, low, high, default = m.groups()
        fields[name] = {"ada": name, "type": kind,
                        "low": number(low) if low else None, "high": number(high) if high else None,
                        "default": default.strip()}
    return fields


def conditions(spec_text):
    """Conditions of Valid as (left, operator, right): those between fields of a set, then those of each map."""
    body = re.search(r"function\s+Valid\s*\(P\s*:\s*Set\)\s*return\s+Boolean\s+is\s*\((.*?)\);", spec_text, re.S).group(1)
    of_set, of_map = [], []
    for text in re.split(r"\s+and\s+then\s+", " ".join(body.split())):
        for found, prefix, suffix in ((of_set, r"P\.", ""), (of_map, r"P\.Maps \(M\)\.", r"\)")):
            start = r"\(for all M in Active_Map => " if suffix else ""
            m = re.fullmatch(rf"{start}{prefix}(\w+) (<=|<) {prefix}(\w+){suffix}", text)
            if m:
                found.append((m.group(1).lower(), m.group(2), m.group(3).lower()))
                break
        else:
            sys.exit(f"gen-vehicle: condition of Valid not read: {text}")
    return of_set, of_map


def check_conditions(prefix, checks, values, errors):
    for left, sign, right in checks:
        if values[left] is not None and values[right] is not None \
           and not OPERATORS[sign](int(values[left]), int(values[right])):
            errors.append(f"{prefix}{left} {sign} {right} does not hold")


def flatten(tree):
    """Keys with their values, from under any heading."""
    groups = [tree]
    for group in groups:
        for key, value in group.items():
            if value and isinstance(value, dict):
                groups.append(value)
            else:
                yield key, value


def by_name(pairs, prefix, errors):
    """Values by field name in lower case."""
    out = {}
    for key, value in pairs:
        name = str(key).lower()
        if name in out:
            errors.append(f"{prefix}{name} is given twice")
        out[name] = value
    return out


def check_value(name, field, value, ranges, errors):
    kind = field["type"].lower()
    if kind == "boolean":
        if not isinstance(value, bool):
            errors.append(f"{name}: expected true or false, got {value!r}")
        return "True" if value else "False"
    if isinstance(value, bool) or not isinstance(value, int):
        errors.append(f"{name}: expected an integer, got {value!r}")
        return None
    low, high = field["low"], field["high"]
    if low is None:
        if kind not in ranges:
            sys.exit(f"gen-vehicle: range of {name} not read: {field['type']}")
        low, high = ranges[kind]
    if not low <= value <= high:
        errors.append(f"{name}: {value} is outside {low} .. {high}")
    return str(value)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("vehicle", type=pathlib.Path, help="vehicle YAML file")
    result = parser.add_mutually_exclusive_group(required=True)
    result.add_argument("package", type=pathlib.Path, nargs="?", help="antilock-vehicle.ads to write")
    result.add_argument("--check", action="store_true", help="check the vehicle file alone")
    parser.add_argument("--spec", type=pathlib.Path, default=SPEC, help="antilock-parameters.ads, with antilock-units.ads beside it")
    args = parser.parse_args()
    source = args.vehicle
    try:
        loader = Loader(source.read_bytes())
        tree = loader.get_single_data()
    except Exception as fault:
        sys.exit(f"gen-vehicle: {source}: {type(fault).__name__}: {fault}")
    errors = loader.errors
    if tree is None:
        tree = {}
    if not isinstance(tree, dict):
        sys.exit(f"gen-vehicle: {source}: no field in it")
    spec_text = ada_text(args.spec)
    ranges = type_ranges(args.spec.with_name("antilock-units.ads"))
    set_fields = record_fields(spec_text, "Set")
    threshold_fields = record_fields(spec_text, "Thresholds")
    of_set, of_map = conditions(spec_text)
    maps_tree = tree.pop("maps", None)
    flat = by_name(flatten(tree), "", errors)

    values = {}
    for name, field in set_fields.items():
        key = name.lower()
        if key == "maps":
            continue
        if key in flat:
            text = check_value(key, field, flat.pop(key), ranges, errors)
        else:
            text = field["default"]
        values[key] = text
    for key in flat:
        errors.append(f"{key}: not a field of Antilock.Parameters.Set")

    if maps_tree is None:
        maps_tree = {}
    if not isinstance(maps_tree, dict) or not all(isinstance(v, (dict, type(None))) for v in maps_tree.values()):
        sys.exit(f"gen-vehicle: {source}: maps: expected a group of fields for default and for each position")

    def read_map(position, base):
        given = by_name((maps_tree.get(position) or {}).items(), f"maps.{position}.", errors)
        entry = dict(base)
        for key, value in given.items():
            if key in thresholds:
                entry[key] = check_value(f"maps.{position}.{key}", thresholds[key], value, ranges, errors)
            else:
                errors.append(f"maps.{position}.{key}: not a field of Antilock.Parameters.Thresholds")
        return entry

    thresholds = {name.lower(): field for name, field in threshold_fields.items()}
    default_map = read_map("default", {key: field["default"] for key, field in thresholds.items()})
    maps = []
    for index in range(1, MAP_COUNT + 1):
        maps.append(read_map(index, default_map))
        check_conditions(f"maps.{index}: ", of_map, maps[-1], errors)
    for key in maps_tree:
        if key != "default" and not (type(key) is int and 1 <= key <= MAP_COUNT):
            errors.append(f"maps.{key}: expected default or a position 1 .. {MAP_COUNT}")

    check_conditions("", of_set, values, errors)

    if errors:
        for e in errors:
            print(f"gen-vehicle: {source}: {e}", file=sys.stderr)
        sys.exit(1)
    if args.check:
        print(f"gen-vehicle: {source}: valid")
        return

    lines = [f"--  Generated by tools/gen-vehicle.py from {source.name}. Edit the vehicle file, not this one.",
             "with Antilock.Parameters; use Antilock.Parameters;",
             "",
             "package Antilock.Vehicle with SPARK_Mode is",
             "",
             "   Params : constant Set :="]
    assoc = []
    for name in set_fields:
        key = name.lower()
        if key == "maps":
            continue
        assoc.append(f"{name} => {values[key]}")
    map_lines = []
    names = list(threshold_fields)
    for index, entry in enumerate(maps, start=1):
        first = ", ".join(f"{name} => {entry[name.lower()]}" for name in names[:2])
        second = ", ".join(f"{name} => {entry[name.lower()]}" for name in names[2:])
        map_lines.append(f"{index} => ({first},\n                     {second})")
    assoc.append("Maps => (" + ",\n               ".join(map_lines) + ")")
    lines.append("     (" + ",\n      ".join(assoc) + ");")
    lines += ["",
              "   --  The conditions between fields, checked by the generator and again here.",
              "   pragma Assert (Valid (Params));",
              "",
              "end Antilock.Vehicle;",
              ""]
    args.package.write_text("\n".join(lines))
    print(f"gen-vehicle: wrote {args.package} from {source}")


if __name__ == "__main__":
    main()
