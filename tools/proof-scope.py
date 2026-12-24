#!/usr/bin/env python3
"""Check that a proof of the core covers all of it.

source: fail on each of these in the given files:
- pragma or aspect that is not listed below
- unit outside Antilock in a with clause
- unit below Antilock that has its name, where Antilock in the name of a type would mean that unit
- word for generics, derived types, renaming, separate bodies, tasks, access types, exceptions,
  dispatching, jumps, floating or fixed point
- real literal
- attribute that is not listed below
- predefined integer type whose size on the proof's target is not its size on a desktop
- representation clause
- default of a parameter or a discriminant
- type of a specification with no constant of that type, whose proof shows that the type has a value
- record type of a specification, where no constant T'(others => <>) takes a default of each component
- range of an array's components in its type declaration, where an empty array would be a value all the same
- package inside a package, where a record type could have the name of another one in its file
- package without aspect Pure, where a variable that nothing sets would count as set
- definition of an operator, which changes what a contract says with no change of its text
- character literal, bracket code, string in percent signs, number with colons or exclamation mark
- character other than printable ASCII and line feed

This script does not read text of the last two kinds exactly. What is listed below is proved
or changes no proof, so a way out of proof fails without being named.

report: read GNATprove's messages on standard input and its summary file. Fail unless each
unit of the given files is analyzed in full with no assumption, and each subprogram is proved
to return.

Usage: proof-scope.py source FILE... | proof-scope.py report SUMMARY FILE..."""
import collections
import pathlib
import re
import sys

PRAGMAS = {"assert", "loop_invariant"}
ASPECTS = {"pure", "spark_mode", "always_terminates", "ghost", "pre", "post"}
WITH_VALUE = {"pre", "post"}
ATTRIBUTES = {"first", "last", "length", "max", "min", "old", "range", "result"}
SIZED = {"long_integer", "long_long_long_integer"}
REFUSED = set("""abort abstract accept access delay delta digits entry exception generic goto interface new
overriding parallel protected raise renames requeue select separate synchronized tagged task terminate
until float short_float long_float long_long_float duration""".split())
TOKEN = re.compile(r"""--[^\n]*|"(?:[^"\n]|"")*"|[a-z]\w*|=>|[^ \n]""", re.ASCII)
# What follows one of these can be code to one reader and a literal or a comment to another.
UNREAD = re.compile(r"""'.'|%|!|\["|[0-9]:|"(?:[^"\n]|"")*$""", re.MULTILINE)


def fail(found):
    sys.exit("\n".join(["Proof scope: not all of the core is proved"] + ["  " + x for x in found]))


def tokens(path):
    """Line and lower-case text of each token, without comments."""
    text = path.read_bytes().decode("latin-1").lower()
    marks = list(TOKEN.finditer(text))
    unread = re.search(r"[^ -~\n]", text) or next(filter(None, (UNREAD.match(text, m.start()) for m in marks)), None)
    if unread:
        fail([f"{path}:{text.count(chr(10), 0, unread.start()) + 1}: text not read, {ascii(unread.group())}"])
    return [(text.count("\n", 0, m.start()) + 1, m.group()) for m in marks if not m.group().startswith("--")]


def aspects(toks, i):
    """Line, name and presence of a value for each aspect after the 'with' at index i."""
    while True:
        i += 1
        line, name = toks[i]
        yield line, name, toks[i + 1][1] == "=>"
        depth = 0
        while depth > 0 or toks[i][1] not in {",", ";", "is", ")"}:
            depth += {"(": 1, "[": 1, ")": -1, "]": -1}.get(toks[i][1], 0)
            i += 1
        if toks[i][1] != ",":
            return


def is_context(toks, i):
    """Whether the 'with' at index i names units, as a statement of its own."""
    while i > 0 and toks[i - 1][1] in {"private", "limited"}:
        i -= 1
    return i == 0 or toks[i - 1][1] == ";"


def is_real(toks, i):
    """Whether the point at index i is that of a real literal, decimal or based."""
    k = i - 1
    while k > 0 and re.fullmatch(r"[0-9a-f_]+", toks[k][1]):
        k -= 1
    return (toks[i - 1][1].isdigit() and toks[i + 1][1].isdigit()) or (k < i - 1 and toks[k][1] == "#")


def unevaluated(files):
    """Each type of a specification with no constant of it, and each record type with no constant that
    takes a default of each of its components."""
    text = {path: " ".join(t for _, t in toks if t[0] != '"') for path, toks in files.items() if path.suffix == ".ads"}
    valued = set(re.findall(r": constant ((?:\w+ \. )+\w+) : =", " ".join(text.values())))
    evaluated = {name for name, _ in re.findall(
        r": constant ((\w+ \. )+\w+) : = \1 ' \( others => < > \) ;", " ".join(text.values()))}
    for path in text:
        records = re.findall(r"\btype (\w+) (?:\([^)]*\) )?is (?:limited )?record\b", text[path])
        for name in dict.fromkeys(re.findall(r"(?<!use )(?<!all )\b(?:sub)?type (\w+)", text[path])):
            full = path.stem.replace("-", " . ") + " . " + name
            if name in records and full not in evaluated:
                yield f"{path}: no constant takes all defaults of {full.replace(' ', '')}"
            elif full not in valued:
                yield f"{path}: no constant of {full.replace(' ', '')}"


def opt_outs(path, toks):
    depth = 0
    packages = 0
    for i, (line, tok) in enumerate(toks):
        depth += {"(": 1, ")": -1}.get(tok, 0)
        packages += tok == "package"
        if tok == "package" and packages > 1:
            yield f"{path}:{line}: package inside a package"
        elif tok == "package" and toks[i + 1][1] != "body":
            head = [t for _, t in toks[i:next((k for k in range(i, len(toks)) if toks[k][1] == "is"), len(toks))]]
            if "with" not in head or "pure" not in [name for _, name, _ in aspects(toks, i + head.index("with"))]:
                yield f"{path}:{line}: package without aspect Pure"
        if tok == ":" and toks[i + 1][1] == "=" and depth > 0:
            yield f"{path}:{line}: default of a parameter or a discriminant"
        if tok in REFUSED:
            yield f"{path}:{line}: word {tok}"
        if tok == "range" and depth == 0 and "array" in [t for _, t in toks[max((k for k in range(i) if toks[k][1] == ";"), default=0):i]]:
            yield f"{path}:{line}: range of components in an array type"
        if tok == "function" and toks[i + 1][1][0] == '"':
            yield f"{path}:{line}: operator {toks[i + 1][1]}"
        if tok in SIZED:
            yield f"{path}:{line}: size of {tok} can differ between targets"
        if tok == "." and is_real(toks, i):
            yield f"{path}:{line}: real literal"
        if tok == "'" and re.match(r"[a-z]", toks[i + 1][1]) and toks[i + 1][1] not in ATTRIBUTES:
            yield f"{path}:{line}: attribute {toks[i + 1][1]}"
        if tok == "pragma" and toks[i + 1][1] not in PRAGMAS:
            yield f"{path}:{line}: pragma {toks[i + 1][1]}"
        if tok == "with" and is_context(toks, i):
            end = next(k for k in range(i, len(toks)) if toks[k][1] == ";")
            for unit in "".join(t for _, t in toks[i + 1:end]).split(","):
                if unit.split(".")[0] != "antilock" or "antilock" in unit.split(".")[1:]:
                    yield f"{path}:{line}: unit {unit}"
        elif tok == "for":
            name = i + 2 if toks[i + 1][1] in {"all", "some"} else i + 1
            if toks[name + 1][1] not in {"in", "of"}:
                yield f"{path}:{line}: representation clause for {toks[name][1]}"
        elif tok == "with":
            for at, name, valued in aspects(toks, i):
                if name not in ASPECTS or (valued and name not in WITH_VALUE):
                    yield f"{path}:{at}: aspect {name}" + (" with a value" if valued else "")


def homographs(files):
    for path in files:
        if "antilock" in path.stem.lower().split("-")[1:]:
            yield f"{path}: unit antilock below antilock"


def is_package(name, place, paths):
    """Whether the line at a place of the summary declares the package of that name."""
    file, line = place.split(":")
    text = paths[file].read_text().split("\n")[int(line) - 1] if file in paths else ""
    return re.match(rf"\s*(private )?package {re.escape(name)}\b(?!\.)", text, re.IGNORECASE) is not None


def gaps(summary, messages, paths):
    # The summary lists each package and subprogram with its place. A proof line names the same place.
    listed = re.findall(r"^  (\S+) at ((\S+)\.ad[sb]:\d+) ", summary, re.MULTILINE)
    size = collections.Counter(unit for _, _, unit in listed)
    whole = {unit for unit, some, total in re.findall(
        r"^in unit (\S+), (\d+) subprograms and packages out of (\d+) analyzed$", summary, re.MULTILINE)
        if int(some) == int(total) == size[unit] > 0}
    for unit in sorted({path.stem for path in paths.values()} - whole):
        yield f"{unit}: not analyzed in full"
    for place, count in re.findall(r"^  \S+ at (\S+) .* (\d+) pragma Assume statements?", summary, re.MULTILINE):
        if int(count):
            yield f"{place}: proved with an assumption"
    subprograms = collections.Counter((place, name.rpartition(".")[2]) for name, place, _ in listed
                                      if not is_package(name, place, paths))
    returns = collections.Counter(re.findall(
        r'^(\S+\.ad[sb]:\d+):\d+: info: (?:implicit )?aspect Always_Terminates on "([^"]+)" has been proved',
        messages, re.MULTILINE))
    for place, name in sorted(subprograms - returns):
        yield f"{place}: {name} not proved to return"


if len(sys.argv) > 2 and sys.argv[1] == "source":
    files = {path: tokens(path) for path in map(pathlib.Path, sys.argv[2:])}
    found = [x for path in files for x in opt_outs(path, files[path])] + list(unevaluated(files)) + list(homographs(files))
elif len(sys.argv) > 3 and sys.argv[1] == "report":
    files = {pathlib.Path(p).name: pathlib.Path(p) for p in sys.argv[3:]}
    found = list(gaps(pathlib.Path(sys.argv[2]).read_text(), sys.stdin.read(), files))
else:
    sys.exit(__doc__)
if found:
    fail(found)
