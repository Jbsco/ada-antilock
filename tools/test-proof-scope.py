#!/usr/bin/env python3
"""Test tools/proof-scope.py on small units, each with one way out of proof, and on GNATprove reports with one gap."""
import ast
import pathlib
import re
import subprocess
import sys
import tempfile

TOOL = pathlib.Path(__file__).with_name("proof-scope.py")
SPEC = """with Antilock.Units;
package Antilock.P with Pure, SPARK_Mode, Always_Terminates is
   procedure Q (V : in out Integer) with Pre => V > 0, Post => V = V'Old;
   {}
end Antilock.P;
"""
# What the script accepts by name. A name more in one of its lists is a way out of proof.
LISTS = {
    "PRAGMAS": {"assert", "loop_invariant"},
    "ASPECTS": {"pure", "spark_mode", "always_terminates", "ghost", "pre", "post"},
    "WITH_VALUE": {"pre", "post"},
    "ATTRIBUTES": {"first", "last", "length", "max", "min", "old", "range", "result"},
}
# What stands at the empty line of the unit, and what the script says of it.
REFUSED = {
    "pragma Assume (False);": "pragma assume",
    "PRAGMA\n   Assume (False);": "pragma assume",
    'S : constant String := "--"; pragma Assume (False);': "pragma assume",
    'S : constant String := "a"; pragma Assume (False); T : constant String := "b";': "pragma assume",
    "pragma Check (Assume, False);": "pragma check",
    "pragma SPARK_Mode (Off);": "pragma spark_mode",
    "procedure R with SPARK_Mode => Off;": "aspect spark_mode with a value",
    "procedure R with\n   Always_Terminates\n   => False;": "aspect always_terminates with a value",
    "procedure R with Pre => (True), Import;": "aspect import",
    "procedure R with Pre => A = [1, 2] and then F (V), Import;": "aspect import",
    "procedure R with Exceptional_Cases => (Program_Error => True);": "aspect exceptional_cases",
    "procedure R with Pre => ')' /= 'a', Import;": "text not read",
    "S : constant String := %--%; pragma Assume (False);": "text not read",
    '["70"]ragma Assume (False);': "text not read",
    'S : constant String := "a;': "text not read",
    "--  a\x1apragma Assume (False);": "text not read",
    "--  a\rpragma Assume (False);": "text not read",
    "--  a\x0bpragma Assume (False);": "text not read",
    "--  a\x0cpragma Assume (False);": "text not read",
    "--  a\x85pragma Assume (False);": "text not read",
    "N : constant := 16:A.8:;": "text not read",
    "N : constant Integer := 1_6:FF:;": "text not read",
    "B : constant Boolean := V in 1 ! 2;": "text not read",
    "for T'Iterable use (First => F);": "representation clause for t",
    "generic procedure R;": "word generic",
    "subtype W is Long_Integer;": "size of long_integer",
    "subtype W is Standard.Long_Long_Long_Integer;": "size of long_long_long_integer",
    "subtype W is Standard.Duration;": "word duration",
    "N : constant := Standard'Word_Size;": "attribute word_size",
    "N : constant := 0.5;": "real literal",
    "N : constant := 1_0.0_5E1;": "real literal",
    "N : constant := 16#A.8#;": "real literal",
    "N : constant := 16#AB.8#;": "real literal",
    "N : constant := 2#1_1.1#E1;": "real literal",
    "type T is delta 0.1 range 0.0 .. 1.0;": "word delta",
    "subtype T is Float range 0.0 .. 1.0;": "word float",
    "procedure R with Pre'Class => False;": "attribute class",
    "type F is access procedure;": "word access",
    'function F (A, B : Boolean) return Boolean renames "and";': "word renames",
    "package R is\n      type T is record\n         B : Integer := F (0);\n      end record;\n   end R;": "package inside a package",
    'function "=" (A, B : T) return Boolean is (True);': 'operator "="',
    'function\n   "<" (A, B : T) return Boolean;': 'operator "<"',
    "procedure R (V : Integer := F (0));": "default of a parameter or a discriminant",
    "type T is record\n      B : Integer := F (0);\n   end record;\n   V : constant Antilock.Q.T := Antilock.Q.T'(others => <>);": "no constant takes all defaults of antilock.p.t",
    "type T is record\n      B : Integer := F (0);\n   end record;\n   V : constant Antilock.P.T := Antilock.P.T'(B => 0, others => <>);": "no constant takes all defaults of antilock.p.t",
    'type T is record\n      B : Integer := F (0);\n   end record;\n   S : constant String := "V : constant Antilock . P . T : = Antilock . P . T \' ( others => < > ) ;";':
        "no constant takes all defaults of antilock.p.t",
    "type S is record\n      A : Integer := 0;\n   end record;\n   type T is record\n      B : Integer := F (0);\n   end record;\n   V : constant Antilock.P.S := Antilock.P.S'(others => <>);":
        "no constant takes all defaults of antilock.p.t",
    "type T (V : Integer := F (0)) is null record;": "default of a parameter or a discriminant",
    "type T is record\n      A : Integer;\n      B : Integer := F (0);\n   end record;": "no constant takes all defaults of antilock.p.t",
    "type T is limited record\n      B : Integer := F (0);\n   end record;": "no constant takes all defaults of antilock.p.t",
    "type T (V : Boolean) is record\n      B : Integer := F (0);\n   end record;": "no constant takes all defaults of antilock.p.t",
    "type T is record\n      B : Integer := F (0);\n   end record;\n   V : constant Antilock.P.T := Antilock.P.S'(others => <>);":
        "no constant takes all defaults of antilock.p.t",
    "type S is null record;\n   type T is record\n      B : Integer := F (0);\n   end record;\n   V : constant Antilock.P.S := Antilock.P.S'(others => <>);":
        "no constant takes all defaults of antilock.p.t",
    "type T is record\n      A : Integer;\n   end record;\n   N : constant Integer := 1;": "no constant takes all defaults of antilock.p.t",
    "type T is limited record\n      A : Integer;\n   end record;": "no constant takes all defaults of antilock.p.t",
    "subtype E is Integer range 1 .. 0;\n   type T (D : Boolean) is record\n      A : E;\n   end record;": "no constant takes all defaults of antilock.p.t",
    "type T is record\n      A : Integer;\n   end record;\n   V : constant Antilock.P.T := (A => 1);": "no constant takes all defaults of antilock.p.t",
    "type Inputs is record\n      A : Integer;\n   end record;\n   V : constant Antilock.P.Inputs := (A => 1);":
        "no constant takes all defaults of antilock.p.inputs",
    "type T is range 1 .. 0;": "no constant of antilock.p.t",
    "subtype T is Integer range 1 .. 0;\n   N : constant Integer := 1;": "no constant of antilock.p.t",
    "type T is (A, B);": "no constant of antilock.p.t",
    "type S is null record;": "no constant of antilock.p.s",
    "type T is array (Boolean) of Integer;\n   V : constant Antilock.Q.T := (others => 0);": "no constant of antilock.p.t",
    "type S is range 1 .. 5;\n   type T is range 1 .. 0;\n   V : constant Antilock.P.S := 1;": "no constant of antilock.p.t",
    "type T is range 1 .. 0;\n   V : Antilock.P.T;": "no constant of antilock.p.t",
    'type T is range 1 .. 0;\n   S : constant String := "V : constant Antilock . P . T : = 1 ;";': "no constant of antilock.p.t",
    "type T is private;": "no constant of antilock.p.t",
    "type T is range 1 .. 0;\n   V : constant Antilock.P.T;": "no constant of antilock.p.t",
    "type T is array (Positive range <>) of Integer range 1 .. 0;\n   V : constant Antilock.P.T := (1 .. 0 => 0);": "range of components in an array type",
    "type T is array (Boolean) of Integer\n      range 1 .. 5;\n   V : constant Antilock.P.T := (others => 1);": "antilock-p.ads:5: range of components in an array type",
}
WORDS = """abort abstract accept access delay delta digits entry exception generic goto interface new overriding
parallel protected raise renames requeue select separate synchronized tagged task terminate until float short_float
long_float long_long_float duration""".split()
SIZES = ["long_integer", "long_long_long_integer"]
ACCEPTED = [
    "", "type S is null record;\n   V : constant Antilock.P.S := (null record);",
    "type T is range 1 .. 5;\n   V : constant Antilock.P.T := 1;",
    "type T is (A, B);\n   V : constant Antilock.P.T := Antilock.P.T'First;",
    "use type Antilock.Units.Speed;\n   use all type Antilock.Units.Speed;",
    "function Of_Type return Boolean is (True) with Ghost;",
    "type T;\n   type T is array (Boolean) of Integer;\n   V : constant Antilock.P.T := (others => 0);",
    "type T is record\n      A : Integer;\n   end record;\n   V : constant Antilock.P.T := Antilock.P.T'(others => <>);",
    "type T is record\n      A : Integer := 0;\n   end record;\n   V : constant Antilock.P.T := Antilock.P.T'(others => <>);",
    "subtype W is Long_Long_Integer range Integer'(1) .. Wide (T'Length);\n   V : constant Antilock.P.W := 1;",
    "subtype R is Integer range 1..5;\n   V : constant Antilock.P.R := 1;",
    "subtype R is Integer range 16#F# .. 16#FF#;\n   V : constant Antilock.P.R := 16#F#;", "N : constant Integer := (if Antilock.P.F.A > 1 then 16#A# else Antilock.P.F.A);", "--  pragma Assume (False) 'a' % ! 16:A.8:", "X1 : Fade.T;", 'S : constant String := "pragma Assume %";', "pragma Assert (True);", "pragma  --  a\n   Assert (True);",
    "function F return Boolean is (for all I in 1 .. 2 => (for some J in 1 .. 2 => I = J)) with Ghost;",
    "procedure R with Pre => (for all I in 1 .. 2 => I > 0), Post => A = [1, 2], Ghost;",
    "function G return Boolean is (for some E of A => E = 1) with Ghost;",
    "type T is array (Positive range <>) of Integer;\n   V : constant Antilock.P.T := (1 => 0);",
    "type T is array (Integer range 1 .. 3) of Boolean;\n   V : constant Antilock.P.T := (others => A'Range = B'Range);",
    "type T is array (Boolean) of Integer;\n   subtype R is Integer range 1 .. 5;\n   V : constant Antilock.P.T := (others => 0);\n   W : constant Antilock.P.R := 1;",
    "type T is record\n      A : Integer range 1 .. 5 := 1;\n   end record;\n   V : constant Antilock.P.T := Antilock.P.T'(others => <>);",
    "procedure R is\n   begin\n      for E of A loop\n         for I in Integer range 1 .. 2 loop\n            null;\n         end loop;\n      end loop;\n   end R;",
]
SUMMARY = """in unit antilock-p, 2 subprograms and packages out of 2 analyzed
  Antilock.P at antilock-p.ads:2 flow analyzed (0 errors, 0 checks, 0 warnings and 0 pragma Assume statements) and proved (0 checks)
  Antilock.P.Q at antilock-p.ads:3 flow analyzed (0 errors, 0 checks, 0 warnings and 0 pragma Assume statements) and proved (1 checks)
"""
PROOF = 'antilock-p.ads:3:14: info: aspect Always_Terminates on "Q" has been proved, subprogram will terminate\n'
OVERLOAD = SUMMARY.replace("2 sub", "3 sub").replace("of 2", "of 3") + SUMMARY.splitlines()[2].replace(":3", ":4") + "\n"
# Summary, messages and source, and what the script says of them.
REPORTS = [
    (SUMMARY, PROOF, SPEC, ""),
    (SUMMARY, "", SPEC, "antilock-p.ads:3: Q not proved to return"),
    (OVERLOAD, PROOF, SPEC, "antilock-p.ads:4: Q not proved to return"),
    (SUMMARY, PROOF, SPEC.replace("package", "PACKAGE"), ""),
    (OVERLOAD.replace(":4", ":3"), PROOF, SPEC, "antilock-p.ads:3: Q not proved to return"),
    (SUMMARY, PROOF, "\nprocedure Antilock.P;\n", "antilock-p.ads:2: P not proved to return"),
    (SUMMARY, PROOF, "\npackage Antilock.P.R is\n", "antilock-p.ads:2: P not proved to return"),
    ("in unit antilock-p, 0 subprograms and packages out of 0 analyzed\n", PROOF, SPEC, "antilock-p: not analyzed in full"),
    (SUMMARY.replace("2 sub", "1 sub"), PROOF, SPEC, "antilock-p: not analyzed in full"),
    (SUMMARY.replace("of 2", "of 3").replace("2 sub", "3 sub"), PROOF, SPEC, "antilock-p: not analyzed in full"),
    (SUMMARY.replace("of 2", "of 3"), PROOF, SPEC, "antilock-p: not analyzed in full"),
    ("", PROOF, SPEC, "antilock-p: not analyzed in full"),
    (SUMMARY.replace("0 pragma", "1 pragma"), PROOF, SPEC, "antilock-p.ads:3: proved with an assumption"),
    (SUMMARY.replace("0 pragma", "10 pragma"), PROOF, SPEC, "antilock-p.ads:3: proved with an assumption"),
    (SUMMARY.replace("0 pragma Assume statements", "1 pragma Assume statement"), PROOF, SPEC, "antilock-p.ads:3: proved with an assumption"),
    (SUMMARY, PROOF.replace("info", "medium"), SPEC, "antilock-p.ads:3: Q not proved to return"),
    (SUMMARY, PROOF.replace("has been proved", "could be incorrect"), SPEC, "antilock-p.ads:3: Q not proved to return"),
    (SUMMARY, PROOF.replace("Always_Terminates", "Relaxed_Initialization"), SPEC, "antilock-p.ads:3: Q not proved to return"),
    (SUMMARY, "  " + PROOF, SPEC, "antilock-p.ads:3: Q not proved to return"),
    (SUMMARY, PROOF, "\nprocedure Antilock.P;  --  package Antilock.P\n", "antilock-p.ads:2: P not proved to return"),
]

wrong = [f"  list {name} of the script is not {sorted(names)}" for name, names in LISTS.items()
         if ast.literal_eval(re.search(rf"^{name} = (.*)$", TOOL.read_text(), re.MULTILINE).group(1)) != names]
with tempfile.TemporaryDirectory() as folder:
    unit, clean, body, summary = (pathlib.Path(folder, name) for name in (
        "antilock-p.ads", "antilock-a.ads", "antilock-a.adb", "gnatprove.out"))
    clean.write_text(SPEC.replace("{}", "").replace("Antilock.P", "Antilock.A"))
    body.write_text("package body Antilock.A is\n   V : constant Antilock.P.T := Antilock.P.T'(others => <>);\nend Antilock.A;\n")

    def check(source, args, said, messages=""):
        unit.write_bytes(source.encode("latin-1"))
        run = subprocess.run([sys.executable, TOOL, *args], input=messages, capture_output=True, text=True)
        if (run.returncode, said in run.stderr) != (1 if said else 0, True):
            wrong.append(f"  expected {said or 'no gap'!r}, got {run.stderr.strip()!r} for:\n{source}")

    UNITS = [("with GNAT.OS_Lib;", "unit gnat.os_lib"), ("with Antilock.Units, GNAT.OS_Lib;", "unit gnat.os_lib"),
             ("private with GNAT.OS_Lib;", "unit gnat.os_lib"), ("limited private with GNAT.OS_Lib;", "unit gnat.os_lib"),
             ("private with Antilock.Units;", ""), ("with Antilock.Antilock.P;", "unit antilock.antilock.p"),
             ("with Antilock.Units, Antilock.Units.Antilock;", "unit antilock.units.antilock")]
    for text, said in [*REFUSED.items(), *((text, "") for text in ACCEPTED), *UNITS]:
        check(text + "\n" + SPEC if "with " in text.split(";")[0] else SPEC.replace("{}", text), ["source", clean, unit, clean], said)
    # A constant in a body takes no default for the gate, and a unit left out of a report of two is named.
    check(SPEC.replace("{}", "type T is record\n      B : Integer := F (0);\n   end record;"), ["source", unit, body],
          "no constant takes all defaults of antilock.p.t")
    check(SPEC.replace("{}", "type T is range 1 .. 0;"), ["source", unit, body], "no constant of antilock.p.t")
    # A constant counts for the type of its own unit alone.
    other = pathlib.Path(folder, "antilock-b.ads")
    other.write_text(SPEC.replace("{}", "type T is range 1 .. 0;").replace("Antilock.P", "Antilock.B"))
    check(SPEC.replace("{}", "type T is range 1 .. 5;\n   V : constant Antilock.P.T := 1;"), ["source", unit, other],
          "no constant of antilock.b.t")
    # A package has to be pure, so that it has no variable. Its body is pure with it, and a subprogram has none.
    for text, said in [
            (SPEC.replace("Pure, ", ""), "package without aspect Pure"),
            ("package Antilock.P is\nend Antilock.P;\n", "package without aspect Pure"),
            ("private package Antilock.P with SPARK_Mode is\nend Antilock.P;\n", "package without aspect Pure"),
            ("package Antilock.Pure with SPARK_Mode is\nend Antilock.Pure;\n", "package without aspect Pure"),
            ("package Antilock.P with SPARK_Mode is\n   function F return Integer with Pure;\nend Antilock.P;\n", "package without aspect Pure"),
            ("package Antilock.P is\n   function F return Integer with Pure;\nend Antilock.P;\n", "package without aspect Pure"),
            ("package Antilock.P with SPARK_Mode => Pure is\nend Antilock.P;\n", "package without aspect Pure"),
            ("package Antilock.P with SPARK_Mode is\n   A, Pure : Integer;\nend Antilock.P;\n", "package without aspect Pure"),
            ("package Antilock.P with Pure => False, SPARK_Mode is\nend Antilock.P;\n", "aspect pure with a value"),
            ("private package Antilock.P with\n  SPARK_Mode,\n  Pure\nis\nend Antilock.P;\n", ""),
            ("procedure Antilock.P with SPARK_Mode, Always_Terminates;\n", "")]:
        check(text, ["source", unit], said and f"{unit}:{2 if text.startswith('with') else 1}: {said}")
    check(SPEC.replace("{}", ""), ["source", unit, body], "")
    # An array type can be the first declaration of a file that has no context clause.
    check(SPEC.split("\n", 2)[1] + "\n   type T is array (Boolean) of Integer range 1 .. 0;\nend Antilock.P;\n", ["source", unit],
          f"{unit}:2: range of components in an array type")
    # Text that the script does not read is named with its line.
    check(SPEC.replace("{}", "S : constant String :=\n     %a%;"), ["source", unit], f"{unit}:5: text not read, '%'")
    # A unit of the name Antilock below it hides it, and a constant there could name a type of another unit.
    for name in ("antilock-antilock.ads", "antilock-a-Antilock.ads"):
        hides = pathlib.Path(folder, name)
        hides.write_text(clean.read_text())
        check(SPEC.replace("{}", ""), ["source", unit, hides], f"{hides}: unit antilock below antilock")
    summary.write_text(SUMMARY)
    check(SPEC, ["report", summary, unit, clean], "antilock-a: not analyzed in full", PROOF)
    check("\n".join(WORDS + SIZES), ["source", unit], "\n".join(
        [f"  {unit}:{n}: word {word}" for n, word in enumerate(WORDS, 1)]
        + [f"  {unit}:{n}: size of {name} can differ between targets" for n, name in enumerate(SIZES, len(WORDS) + 1)]))
    for report, messages, source, said in REPORTS:
        summary.write_text(report)
        check(source, ["report", summary, unit], said, messages)
if wrong:
    sys.exit("\n".join(["Proof scope test: failed"] + wrong))
