#!/usr/bin/env python3
"""Test tools/gen-vehicle.py on small vehicle files, on specifications with one more condition, and on the package it writes."""
import base64
import concurrent.futures
import itertools
import pathlib
import re
import subprocess
import sys
import tempfile
import typing

ROOT = pathlib.Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "gen-vehicle.py"
SOURCES = ROOT / "core" / "src"
SPEC = (SOURCES / "antilock-parameters.ads").read_text()
UNITS = (SOURCES / "antilock-units.ads").read_text()
# A vehicle file, and a message that refuses it or the values other than defaults in its package.
FILES = [
    ("", []),
    ('a:\n  "teeth\\n": 60\n', ": not a field of Antilock.Parameters.Set"),
    ('maps:\n  3:\n    "slip_release\\n": 300\n', ": not a field of Antilock.Parameters.Thresholds"),
    ("a:\n  loop_period_us: 5000\nb:\n  build_pulse_us: 6_000\n", [("Loop_Period_us", "5000"), ("Build_Pulse_us", "6000")]),
    ("a:\n  loop_period_us: +5000\n", [("Loop_Period_us", "5000")]),
    ("a:\n  teeth: 12\n  pump_run_on_us: 0\n  decel_margin: -0\n", [("Teeth", "12"), ("Decel_Margin", "0"), ("Pump_Run_On_us", "0")]),
    ("a:\n  teeth: +6__0_\n", [("Teeth", "60")]),
    ("a:\n  teeth: 200\n  pedal_pressure_threshold: 10000\n", [("Teeth", "200"), ("Pedal_Pressure_Threshold", "10000")]),
    ("Cycle:\n  teeth: 60\ncycle:\n  speed_floor: 900\n", [("Teeth", "60"), ("Speed_Floor", "900")]),
    ("=:\n  teeth: 60\n", [("Teeth", "60")]),
    ("teeth:\n  speed_floor: 900\n", [("Speed_Floor", "900")]),
    ("'<<':\n  teeth: 60\n<<:\n  b: {speed_floor: 900}\n", [("Teeth", "60"), ("Speed_Floor", "900")]),
    ("h:\n  <<: {speed_floor: 900}\n  !!str <<: {teeth: 60}\n", [("Teeth", "60"), ("Speed_Floor", "900")]),
    ("teeth: 60\nspeed_floor: 900\n", [("Teeth", "60"), ("Speed_Floor", "900")]),
    ("a:\n  teeth: 60\n  <<: {teeth: 70}\n", [("Teeth", "60")]),
    ("maps:\n  default: {slip_release: 300}\n  3: {slip_release: 200}\n", [(f"{n}.Slip_Release", "300") for n in range(1, 12) if n != 3]),
    ("maps:\n  3: {slip_release: 400}\n  default: {slip_release: 300}\n", [(f"{n}.Slip_Release", "400" if n == 3 else "300") for n in range(1, 12)]),
    ("maps:\n  3: {slip_recover: 90}\n  default: {slip_release: 300}\n",
     [(f"{n}.{name}", value) for n in range(1, 12) for name, value in (("Slip_Release", "300"), ("Slip_Recover", "90")) if name == "Slip_Release" or n == 3]),
    ("teeth: 60\na:\n  speed_floor: 900\nmaps:\n  3:\n    slip_release: 300\n", [("Teeth", "60"), ("Speed_Floor", "900"), ("3.Slip_Release", "300")]),
    ("maps: {}\n", []),
    ("maps:\n  default: {}\n  3: {}\n", []),
    ("60:\n  teeth: 60\n2.5:\n  speed_floor: 900\n~:\n  decel_margin: 300\n2026-01-02:\n  hold_max_us: 90000\nyes:\n  build_max_us: 400000\n",
     [("Teeth", "60"), ("Speed_Floor", "900"), ("Decel_Margin", "300"), ("Hold_Max_us", "90000"), ("Build_Max_us", "400000")]),
    ("maps:\n  3:\n    slip_release: 300\n", [("3.Slip_Release", "300")]),
    ("maps:\n  default:\n  3:\n", []),
    ("maps:\n  default: {slip_release: 300}\n  3: {}\n  4:\n", [(f"{position}.Slip_Release", "300") for position in range(1, 12)]),
    ("maps:\n", []),
    ("maps:\n  1:\n    slip_release: 300\n  11:\n    slip_release: 300\n", [("1.Slip_Release", "300"), ("11.Slip_Release", "300")]),
    ("maps:\n  1: &m\n    slip_release: 300\n  2:\n    <<: *m\n    slip_release: 310\n  3: *m\n  4:\n    <<: *m\n",
     [("1.Slip_Release", "300"), ("2.Slip_Release", "310"), ("3.Slip_Release", "300"), ("4.Slip_Release", "300")]),
    ("maps:\n  1:\n    <<: &m\n      <<: {slip_recover: 90}\n      slip_recover: 95\n  2: *m\n", [("1.Slip_Recover", "95"), ("2.Slip_Recover", "95")]),
    ("a:\n  <<: {teeth: 60, teeth: 70}\n", "line 2: teeth is given twice"),
    ("maps:\n  3:\n    <<: {slip_release: 300}\n    <<: {slip_release: 400}\n", "line 4: << is given twice"),
    ("a:\n  <<: [{teeth: 60}, {teeth: 70, speed_floor: 900}]\n", [("Teeth", "60"), ("Speed_Floor", "900")]),
    ("a:\n  <<: [{teeth: 60}]\n  <<: [{teeth: 70}]\n", "line 3: << is given twice"),
    ("a:\n  <<: [{teeth: 60, teeth: 70}]\n", "line 2: teeth is given twice"),
    ("maps:\n  <<: [{3: {slip_release: 300}}]\n  <<: [{3: {slip_release: 400}}]\n", "line 3: << is given twice"),
    ("a: &m\n  teeth: 60\nmaps:\n  3: &n\n    slip_release: 300\n  4:\n    <<: *n\n    <<: *n\n", "line 8: << is given twice"),
    ("a:\n  loop_period_us: 5000\n  loop_period_us: 5000\n", "line 3: loop_period_us is given twice"),
    ("a:\n  loop_period_us: 5000\n  Loop_Period_us: 5000\n", ": loop_period_us is given twice"),
    ("a:\n  loop_period_us: 5000\nb:\n  loop_period_us: 5000\n", ": loop_period_us is given twice"),
    ("teeth: 60\na:\n  Teeth: 60\n", ": teeth is given twice"),
    ("a:\n  teeth: 60\n  Teeth: 61\n", ": teeth is given twice"),
    ("a: &g\n  teeth: 60\nb: *g\n", ": teeth is given twice"),
    ("on:\n  teeth: 60\nyes:\n  speed_floor: 900\n", "line 3: True is given twice"),
    ("1:\n  teeth: 60\non:\n  speed_floor: 900\n", "line 3: True is given twice"),
    ("~:\n  teeth: 60\nnull:\n  speed_floor: 900\n", "line 3: None is given twice"),
    ("maps:\n  1:\n    slip_release: 300\nmaps:\n  2:\n    slip_release: 300\n", "line 4: maps is given twice"),
    ("maps:\n  default:\n    slip_release: 300\n  default:\n    slip_recover: 90\n", "line 4: default is given twice"),
    ("maps:\n  default:\n    slip_release: 200\n    slip_release: 300\n", "line 4: slip_release is given twice"),
    ("maps:\n  3:\n    slip_release: 200\n  3:\n    slip_recover: 90\n", "line 4: 3 is given twice"),
    ("maps:\n  3:\n    slip_release: 200\n  3:\n", "line 4: 3 is given twice"),
    ("maps:\n  3:\n    slip_release: 300\n  +3:\n    slip_release: 400\n", "line 4: 3 is given twice"),
    ("maps:\n  3:\n    slip_release: 300\n  3.0:\n    slip_release: 400\n", "line 4: 3.0 is given twice"),
    ("maps:\n  3:\n    slip_release: 300\n    Slip_Release: 400\n", "maps.3.slip_release is given twice"),
    ("maps:\n  3:\n    slip_release: 300\n    Slip_Release: 300\n", "maps.3.slip_release is given twice"),
    ("a:\n  pedal_pressure_threshold: 0300\n", "line 2: 0300 is not a decimal integer"),
    ("a:\n  teeth: +070\n", "line 2: +070 is not a decimal integer"),
    ("a:\n  pump_run_on_us: 00\n", "line 2: 00 is not a decimal integer"),
    ("a:\n  pedal_pressure_threshold: 0_300\n", "line 2: 0_300 is not a decimal integer"),
    ("a:\n  teeth: !!int '060'\n", "line 2: 060 is not a decimal integer"),
    ("a:\n  teeth: 000060\n", "line 2: 000060 is not a decimal integer"),
    ("a:\n  loop_period_us: 1:23:20\n", "line 2: 1:23:20 is not a decimal integer"),
    ("a:\n  teeth: !!int 0X3C\n", "line 2: 0X3C is not a decimal integer"),
    ("a:\n  decel_margin: -00\n", "line 2: -00 is not a decimal integer"),
    ("a:\n\tteeth: 60\n", "cannot start any token"),
    ("a:\n  <<: {teeth: 60}\n  speed_floor: 900\n  speed_floor: 901\n", "line 4: speed_floor is given twice"),
    ("a:\n  =: 5\n", "=: not a field of Antilock.Parameters.Set"),
    ("a:\n  teeth: 60\n".encode("utf-16").decode(errors="surrogateescape"), [("Teeth", "60")]),
    ("a:\n  pedal_pressure_threshold: 0x30\n", "line 2: 0x30 is not a decimal integer"),
    ("a:\n  pedal_pressure_threshold: 0b11\n", "line 2: 0b11 is not a decimal integer"),
    ("a:\n  pedal_pressure_threshold: 1:30\n", "line 2: 1:30 is not a decimal integer"),
    ("a:\n  loop_period_us: fast\n", "loop_period_us: expected an integer, got 'fast'"),
    ("a:\n  loop_period_us: 5000.0\n", "loop_period_us: expected an integer, got 5000.0"),
    ("a:\n  loop_period_us:\n", "loop_period_us: expected an integer, got None"),
    ("a:\n  loop_period_us: true\n", "loop_period_us: expected an integer, got True"),
    ("a:\n  rear_axle_combined: 1\n", "rear_axle_combined: expected true or false, got 1"),
    ("a:\n  loop_period_us: 999\n", "loop_period_us: 999 is outside 1000 .. 20000"),
    ("a:\n  teeth: 201\n", "teeth: 201 is outside 12 .. 200"),
    ("a:\n  teeth: 201\n  speed_floor: 499\n", "speed_floor: 499 is outside 500 .. 10000"),
    ("maps:\n  3:\n    slip_release: 901\n", "maps.3.slip_release: 901 is outside 50 .. 900"),
    ("maps:\n  default:\n    slip_release: 49\n", "maps.default.slip_release: 49 is outside 50 .. 900"),
    ("a:\n  loop_perod_us: 5000\n", "loop_perod_us: not a field of Antilock.Parameters.Set"),
    ("a:\n  loop-period_us: 5000\n", "loop-period_us: not a field of Antilock.Parameters.Set"),
    ("a:\n  ' teeth': 60\n", ":  teeth: not a field of Antilock.Parameters.Set"),
    ("a:\n  'teeth ': 60\n", "teeth : not a field of Antilock.Parameters.Set"),
    ("maps:\n  3:\n    slip_release: high\n", "maps.3.slip_release: expected an integer, got 'high'"),
    ("maps:\n  default:\n    slip_release: high\n" + "".join(f"  {n}:\n    slip_release: 300\n" for n in range(1, 12)),
     "maps.default.slip_release: expected an integer, got 'high'"),
    ("a:\n  maps:\n    3:\n      slip_release: 300\n", "slip_release: not a field of Antilock.Parameters.Set"),
    ("Maps:\n  3:\n    slip_release: 300\n", "slip_release: not a field of Antilock.Parameters.Set"),
    ("' maps':\n  3:\n    slip_release: 300\n", "slip_release: not a field of Antilock.Parameters.Set"),
    ("a:\n  teeth: 60\n  maps:\n    3:\n      slip_release: 300\n", "slip_release: not a field of Antilock.Parameters.Set"),
    ("a:\n  hold_max_us: 90000\n  maps:\n", "maps: not a field of Antilock.Parameters.Set"),
    ("maps:\n  2:\n    slip_release: 300\n  3: 0\n", "maps: expected a group of fields for default and for each position"),
    ("a:\n  maps: 3\n", "maps: not a field of Antilock.Parameters.Set"),
    ("maps:\n  3:\n    slip: 1\n", "maps.3.slip: not a field of Antilock.Parameters.Thresholds"),
    ("maps:\n  default:\n    slip: 1\n", "maps.default.slip: not a field of Antilock.Parameters.Thresholds"),
    ("maps:\n  3:\n    4: 1\n", "maps.3.4: not a field of Antilock.Parameters.Thresholds"),
    ("maps:\n  12:\n    slip_release: 300\n", "maps.12: expected default or a position 1 .. 11"),
    ("a:\n", "a: not a field of Antilock.Parameters.Set"),
    ("a:\n  - teeth: 60\n", "a: not a field of Antilock.Parameters.Set"),
    ("a: {}\n", "a: not a field of Antilock.Parameters.Set"),
    ("maps:\n  010: {slip_release: 300}\n", "line 2: 010 is not a decimal integer"),
    ("a:\n  0x10:\n    teeth: 60\n", "line 2: 0x10 is not a decimal integer"),
    ("a:\n  teeth: sixty\nb:\n  teeth: 60\n", ": teeth is given twice"),
    ("a:\n  teeth: 60\n  <<: {speed_floor: 900}\n  teeth: 70\n", "line 4: teeth is given twice"),
    ("a:\n  teeth: !!int {=: 60, =: 70}\n", "expected a scalar node"),
    ("a:\n  teeth: !!int {=: 60}\n", "expected a scalar node"),
    ("a:\n  rear_axle_combined: !!bool {=: yes}\n", "expected a scalar node"),
    ("a:\n  teeth: !!float {=: 60}\n", "expected a scalar node"),
    ("a:\n  teeth: !!timestamp {=: 2026-01-02}\n", "expected a scalar node"),
    ("a:\n  teeth: !!binary {=: aGk=}\n", "expected a scalar node"),
    ("a:\n  ? !!binary {=: aGk=}\n  : {teeth: 60}\n", "expected a scalar node"),
    ("a:\n  ? !!str {=: teeth}\n  : 60\n", "expected a scalar node"),
    ("a: !!null {=: ~}\n", "expected a scalar node"),
    ("maps:\n  ? !!int {=: 3}\n  : {slip_release: 300}\n", "expected a scalar node"),
    ("maps:\n  ? !!str {=: default}\n  : {slip_release: 300}\n", "expected a scalar node"),
    ("=: 1\n=: 2\n", "line 2: = is given twice"),
    ("maps:\nmaps:\n  3: {slip_release: 300}\n", "line 2: maps is given twice"),
    ("<<: {a: {teeth: 60}}\n<<: {b: {speed_floor: 900}}\n", "line 2: << is given twice"),
    ("a:\n  - teeth: 50\na:\n  teeth: 60\n", "line 3: a is given twice"),
    ("{teeth: 60, teeth: 70}\n", "line 1: teeth is given twice"),
    ("{a: {teeth: 60}, a: {speed_floor: 900}}\n", "line 1: a is given twice"),
    ("a:\n  pump_run_on_us: 0_\n", "line 2: 0_ is not a decimal integer"),
    ("a:\n  decel_margin: -0_\n", "line 2: -0_ is not a decimal integer"),
    ("a:\n  teeth: !!int _60\n", "line 2: _60 is not a decimal integer"),
    ("a:\n  teeth: !!int +_60\n", "line 2: +_60 is not a decimal integer"),
    ("a:\n  decel_margin: !!int -_60\n", "line 2: -_60 is not a decimal integer"),
    ("a:\n  loop_period_us: 000005000\n", "line 2: 000005000 is not a decimal integer"),
    ("a: [\n", "while parsing"),
    ("? [a, b]\n: 1\n", "unhashable type"),
    ("a: &a\n  b: *a\n", "found unconstructable recursive node"),
    ("a:\n  teeth: \x07\n", "special characters are not allowed"),
    ("a:\n  teeth: 2026-13-01\n", "month must be in 1..12"),
    ("a:\n  teeth: 0x_\n", "line 2: 0x_ is not a decimal integer"),
    ("a:\n  teeth: 0x" + "f" * 3600 + "\n", "f is not a decimal integer"),
    ("a:\n  teeth: " + "9" * 4400 + "\n", "ValueError"),
    ("a:\n  rear_axle_combined: !!bool maybe\n", "KeyError: 'maybe'"),
    ("a: !!map [1]\n", "gen-vehicle: "),
    ("a:\n  teeth: !!python/object/apply:operator.add [30, 30]\n", "could not determine a constructor"),
    ("a:\n  teeth: !!python/int 060\n", "could not determine a constructor"),
    ("a:\n  teeth: !!python/long 60\n", "could not determine a constructor"),
    ("a:\n  rear_axle_combined: !!python/bool yes\n", "could not determine a constructor"),
    ("a:\n  teeth: 60\n---\na:\n  teeth: 70\n", "expected a single document"),
    ("a:\n  teeth: \udcff\n", "invalid start byte"),
    ("a:\n  loop_period_us: 8001\n  build_pulse_us: 9000\n", "loop_period_us <= release_pulse_us does not hold"),
    ("a:\n  release_pulse_us: 50000\n  release_budget_us: 49999\n", "release_pulse_us <= release_budget_us does not hold"),
    ("a:\n  release_window_us: 299999\n", "release_budget_us <= release_window_us does not hold"),
    ("a:\n  build_pulse_us: 4999\n", "loop_period_us <= build_pulse_us does not hold"),
    ("a:\n  build_pause_us: 4999\n", "loop_period_us <= build_pause_us does not hold"),
    ("a:\n  supply_min_mv: 16500\n", "supply_min_mv < supply_max_mv does not hold"),
    ("maps:\n  1:\n    slip_recover: 200\n", "maps.1: slip_recover < slip_release does not hold"),
    ("maps:\n  3: {slip_release: 150}\n  default: {slip_recover: 150}\n", "maps.3: slip_recover < slip_release does not hold"),
]
for other in ("0", "false", "''", "[]", "5", "text", "[1]", "true", "2.5", "!!set {}", "!!set {a}", "!!binary ''", "!!binary aGk="):
    FILES += [(f"{other}\n", "no field in it")]
    FILES += [(f"{maps}{other}\n", "maps: expected a group of fields for default and for each position") for maps in ("maps: ", "maps:\n  3: ", "maps:\n  default: ")]
    FILES += [(f"maps:\n  2:\n    slip_release: 300\n  3: {other}\n", "maps: expected a group of fields for default and for each position"),
              (f"maps:\n  3: {other}\n  2:\n    slip_release: 300\n  default:\n", "maps: expected a group of fields for default and for each position")]
# A field given twice, under two headings and in two letter cases, with each kind of value first and second.
for other in ("sixty", "[]", "[60]", "{}", "2.5", "~", "yes", "!!binary aGk=", "!!set {}", "!!set {a}", "2026-01-02", "''"):
    for name, right, above in (("teeth", "60", "a:\n  {}\nb:\n  {}\n"), ("slip_release", "300", "maps:\n  3:\n    {}\n    {}\n")):
        for first, second in ((other, right), (right, other)):
            FILES += [(above.format(f"{name}: {first}", f"{name.title()}: {second}"), f"{name} is given twice")]
# A position that is none, and how a message shows it.
POSITIONS = {"all": "all", "0": "0", "-1": "-1", "~": "None", "3.0": "3.0", "Default": "Default", "'4'": "4", "yes": "True", "12": "12",
             "defaults": "defaults", "everything": "everything", "maps": "maps", "slip_release": "slip_release", "2026-01-02": "2026-01-02", "''": "",
             "' default'": " default", "100": "100", "101": "101", "1000": "1000", "!!binary Mw==": "b'3'", "!!binary ZGVmYXVsdA==": "b'default'"}
# A key that is no field, and how a message shows it.
UNKNOWN = {"60": "60", "2.5": "2.5", "~": "none", "yes": "true", "2026-01-02": "2026-01-02", "front": "front", "default": "default", "0": "0", "-1": "-1", "''": "",
           "!!binary dGVldGg=": "b'teeth'", "maps": "maps"}
# What a key may have for its value. A group with a key in it makes a heading of a key in the set.
PLAIN = ("1", "", "{}", "[]", "[1]", "[1, 2]", "text", "true", "2.5", "0", "false", "''", "teeth", "slip_release", "default", "maps", "2026-01-02", "-5", "3", "=")
GROUPS = ("{slip_release: 300}", "{teeth: 60}", "{b: 1, c: 2}")
# A key that one group has twice, and how a message shows it.
TWICE = {"a": "a", "60": "60", "2.5": "2.5", "~": "None", "yes": "True", "2026-01-02": "2026-01-02", "'a'": "a", '"60"': "60", "=": "=", "''": "", '""': "",
         "!!binary dGVldGg=": "b'teeth'"}
# One key written in two ways, and the text of its second one in a message. An alias needs a space before the colon.
AGAIN = [("&k teeth", "*k ", "teeth"), ("&k 60", "*k ", "60"), ("&k yes", "*k ", "True"), ("&k ''", "*k ", ""), ("teeth", "'teeth'", "teeth"), ("60", "+6_0", "60"),
         ("60", "60.0", "60.0"), ("yes", "1", "1"), ("on", "true", "True"), ("~", "!!null ''", "None"), ("a", "!!str a", "a"), ("? a\nPAD", "a", "a")]
# What such a key may have for its value. PAD starts a group on lines of its own.
KINDS = PLAIN + GROUPS + ("'60'", "[{teeth: 60}]", "\nPAD  speed_floor: 900", "'='", "'<<'", "-1", "~", "!!set {a}", "!!binary aGk=", "*m", "*g", "*f")
# What a merge key may have for its value. The anchor m is a group.
MERGED = ("{}", "[]", "{teeth: 60}", "[{teeth: 60}]", "[{teeth: 60}, {speed_floor: 900}]", "*m")
# A merge key, by its text and by its tag.
MERGES = ("<<", "!!merge n", "!!merge '<<'")
# A heading may have any name. The key maps at top level is no heading.
HEADINGS = ("a", "teeth", "slip_release", "default", "0", "-1", "3", "12", "2.5", "~", "yes", "2026-01-02", "''", "'maps '", "Maps", "!!binary dGVldGg=", "=", "'<<'")
# A letter that casefold() makes an s and lower() leaves as it is.
LONG_S = "\u017f"
# From a letter to its wide form, which NFKC makes that letter again.
WIDE = 0xFEE0
# What a file has for a value, and the text that it is read as: none is a decimal integer.
SPELLINGS = [(text, text) for text in ("060", "0060", "000060", "01", "00", "-00", "+060", "080", "089", "0_60", "0x3c", "0X3C", "0o74", "0b111100",
                                       "1:00", "1:0:0", "6\u0660", "--60")] + [("' 60'", " 60"), ("'60 '", "60 "), ('"60\\n"', "60\n")]
# A vehicle file with two faults, and both messages in order.
BOTH = [
    ("a:\n  teeth: 0x30\n  speed_floor: 0x31\n", ["line 2: 0x30 is not a decimal integer", "line 3: 0x31 is not a decimal integer"]),
    ("a:\n  supply_min_mv: 16500\n  release_pulse_us: 1000\n", ["loop_period_us <= release_pulse_us does not hold", "supply_min_mv < supply_max_mv does not hold"]),
    ("a:\n  supply_min_mv: 16500\n  nothing: 1\n", ["nothing: not a field of Antilock.Parameters.Set", "supply_min_mv < supply_max_mv does not hold"]),
]
LAST = "P.Maps (M).Slip_Recover < P.Maps (M).Slip_Release)"
EACH = "(for all M in Active_Map => P.Maps (M).{} P.Maps (M).{})"
# A vehicle file, a condition more in Valid, and what the generator then says.
CONDITIONS = [
    ("", "P.Hold_Max_us < P.Build_Pause_us", "hold_max_us < build_pause_us does not hold"),
    ("", EACH.format("Slip_Release <=", "Slip_Recover"), "maps.11: slip_release <= slip_recover does not hold"),
    ("a:\n  pump_run_on_us: 0\n", "P.Speed_Floor <= P.Pump_Run_On_us", "speed_floor <= pump_run_on_us does not hold"),
    ("a:\n  supply_min_mv: 16500\n", "P.Teeth <= P.Speed_Floor", "supply_min_mv < supply_max_mv does not hold"),
    ("maps:\n  1:\n    slip_recover: 200\n", EACH.format("Slip_Recover <=", "Decel_Threshold"), "maps.1: slip_recover < slip_release does not hold"),
]
# A condition that the generator cannot read.
UNREAD = [
    "(for all M in 1 .. 3 => P.Maps (M).Slip_Recover < P.Maps (M).Slip_Release)",
    "(for some M in Active_Map => P.Maps (M).Slip_Recover < P.Maps (M).Slip_Release)",
    "(for all M in Active_Map => P.Maps (M).Slip_Recover < P.Maps (1).Slip_Release)",
    "P.Teeth > 40",
    "P.Teeth <= P.Speed_Floor + 1",
    "P.Teeth <= P.Speed_Floor - 1",
    "P.Teeth <= P.Speed_Floor and P.Teeth <= P.Speed_Floor",
    "(P.Teeth <= P.Teeth or else P.Rear_Axle_Combined)",
]
# A vehicle file, and each value of its package that is not a default.
VEHICLE = """
a:
  teeth: 60
b:
  Decel_Margin: 1_000
  rear_axle_combined: yes
maps:
  default:
    slip_release: 210
    reaccel_threshold: 5000
  3:
    slip_release: 300
"""
# The package around its values.
HEAD = """--  Generated by tools/gen-vehicle.py from v.yaml. Edit the vehicle file, not this one.
with Antilock.Parameters; use Antilock.Parameters;

package Antilock.Vehicle with SPARK_Mode is

   Params : constant Set :=
     ("""
TAIL = """);

   --  The conditions between fields, checked by the generator and again here.
   pragma Assert (Valid (Params));

end Antilock.Vehicle;
"""
CHANGED = [("Teeth", "60"), ("Decel_Margin", "1000"), ("Rear_Axle_Combined", "True")]
for position in range(1, 12):
    CHANGED += [(f"{position}.Slip_Release", "300" if position == 3 else "210"), (f"{position}.Reaccel_Threshold", "5000")]

failures = []


def run(vehicle, expected, spec, units=UNITS):
    with tempfile.TemporaryDirectory() as folder:
        d = pathlib.Path(folder)
        (d / "v.yaml").write_bytes(vehicle.encode(errors="surrogateescape"))
        (d / "antilock-parameters.ads").write_text(spec)
        (d / "antilock-units.ads").write_text(units + "--  type Tooth_Count is range 1 .. 2;\n")
        for output, says in (("--check", "valid"), (d / "antilock-vehicle.ads", "wrote")):
            r = subprocess.run([sys.executable, TOOL, d / "v.yaml", output, "--spec", d / "antilock-parameters.ads"],
                               capture_output=True, text=True, timeout=60)
            said = (r.stdout + r.stderr).replace(folder, "")
            if "Traceback" in said or r.returncode != (expected is not None) or said.count(expected or says) != 1:
                failures.append(f"{(vehicle or 'empty file')!r}: expected {expected or says!r}, exit {r.returncode}: {said.strip()[-200:]}")
            if (d / "antilock-vehicle.ads").exists() != (says == "wrote" and expected is None):
                failures.append(f"{(vehicle or 'empty file')!r}: package written for a refused file or by --check, or not written")


def package(vehicle):
    """Fields with their values in the package that the generator writes, in order, and that package."""
    with tempfile.TemporaryDirectory() as folder:
        d = pathlib.Path(folder)
        (d / "v.yaml").write_bytes(vehicle.encode(errors="surrogateescape"))
        (d / "antilock-vehicle.ads").write_text("An older package.\n" * 1000)
        subprocess.run([sys.executable, TOOL, d / "v.yaml", d / "antilock-vehicle.ads"], capture_output=True, check=True, timeout=60)
        text = (d / "antilock-vehicle.ads").read_bytes().decode()
        values = re.findall(r"(\w+) => (\w+)", text)
        if text != layout(values):
            failures.append(f"package with other text between its values than the generator writes: {text}")
        return values, text


def changed(vehicle):
    """Each value of a vehicle file's package that is not a default, with a map's position before its name."""
    names = [name for name, _ in of_set] + [f"{position}.{name}" for position in range(1, 12) for name, _ in of_map]
    return [(name, now[1]) for name, now, default in zip(names, package(vehicle)[0], defaults, strict=True) if now != default]


def layout(values):
    """Text of a package with these values: those of the set, then those of maps 1 to 11."""
    size, start = len(of_map), len(values) - 11 * len(of_map)
    rows = []
    for position in range(1, 12):
        row = [f"{name} => {value}" for name, value in values[start:][(position - 1) * size:position * size]]
        rows.append(f"{position} => ({', '.join(row[:2])},\n                     {', '.join(row[2:])})")
    return HEAD + ",\n      ".join([f"{name} => {value}" for name, value in values[:start]] + ["Maps => (" + ",\n               ".join(rows) + ")"]) + TAIL


class Field(typing.NamedTuple):
    heading: str  # lines above the group that it is in
    prefix: str  # what a message has before its name
    record: str
    name: str
    values: tuple  # ends of its range, or yes and no
    type_ends: tuple = ()  # ends of the range of its type


def fields():
    """Every field of the set, of the default group and of each map, in order."""
    ranges = {name: ends for name, *ends in re.findall(r"type (\w+)\s+is range (\S+) \.\. (\S+);", UNITS)}
    every = []
    for heading, prefix, record in [("a:\n", "", "Set"), ("maps:\n  default:\n", "maps.default.", "Thresholds")] \
            + [(f"  {n}:\n", f"maps.{n}.", "Thresholds") for n in range(1, 12)]:
        part = SPEC.split(f"type {record} is record")[1].split("end record")[0]
        found = re.findall(r"(\w+)\s*: (\w+)(?: range (\S+) \.\. (\S+))? *:=", part)
        assert len(found) == part.count(":=")
        for name, kind, low, high in found:
            if kind == "Boolean":
                every.append(Field(heading, prefix, record, name.lower(), ("yes", "no")))
            elif kind != "Map_Table":
                ends = [low, high] if low else ranges[kind]
                every.append(Field(heading, prefix, record, name.lower(), *(tuple(int(end.replace("_", "")) for end in pair) for pair in (ends, ranges[kind]))))
    return every


def errors(vehicle):
    """Lines that the generator prints for a vehicle file that it refuses. It prints them with --check and with a package to write alike."""
    with tempfile.TemporaryDirectory() as folder:
        source, target = pathlib.Path(folder) / "v.yaml", pathlib.Path(folder) / "antilock-vehicle.ads"
        source.write_text(vehicle)
        both = [subprocess.Popen([sys.executable, TOOL, source, output], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True) for output in ("--check", target)]
        said = [(p.communicate(timeout=60)[1], p.returncode) for p in both]
        if said[0] != said[1] or target.exists() != (said[1][1] == 0):
            failures.append(f"{vehicle[:80]!r}: another answer with --check than with a package to write: {said[0][0].strip()[-100:]!r}, {said[1][0].strip()[-100:]!r}")
        return [line.removeprefix(f"gen-vehicle: {source}: ") for line in said[0][0].splitlines()]


def each_of(check, *arguments):
    """Results of a check on each file, four files at a time."""
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        return list(pool.map(check, *arguments))


def file_of(chosen, lines):
    """A vehicle file with these lines for each of the chosen fields, under the heading of each group."""
    return "".join(heading + "".join(f"    {line}\n" for f in group for line in lines(f))
                   for heading, group in itertools.groupby(chosen, key=lambda f: f.heading))


def check_each(fault, chosen, lines, message):
    """One file with a fault in each of the chosen fields has these messages for each one, and no other but on conditions."""
    said = [line for line in errors(file_of(chosen, lines)) if not line.endswith("does not hold")]
    expected = [m for f in chosen for m in ([message(f)] if isinstance(message(f), str) else message(f))]
    if sorted(said) != sorted(expected):
        failures.append(f"{fault}: not refused once for each field: {sorted(set(said) ^ set(expected))[:4]}")


def check_held():
    """Each condition of Valid with each side left out and within one of the other side's default: refused where it does not hold, and there alone."""
    every = {(f.record, f.name): f for f in fields()}
    default = {("Set" if n < len(of_set) else "Thresholds", name.lower()): value.replace("_", "") for n, (name, value) in enumerate(of_set + of_map)}
    parts = [re.findall(r"(?:P\.Maps \(M\)|P)\.(\w+) (<=?) (?:P\.Maps \(M\)|P)\.(\w+)", line) for line in " ".join(SPEC.split("function Valid")[1].split()).split("and then")]
    conditions = [(record, left.lower(), sign, right.lower()) for part in parts for left, sign, right in part for record in ("Set", "Thresholds") if (record, left.lower()) in every]
    if len(conditions) != len(named):
        failures.append(f"conditions of Valid not each read here: {conditions}")

    def broken(record, given):
        value = {name: int(given.get(name, default[of, name])) for of, name in every if of == record and default[of, name].lstrip("-").isdigit()}
        return [f"{left} {sign} {right} does not hold" for of, left, sign, right in conditions
                if of == record and not (value[left] < value[right] or sign == "<=" and value[left] == value[right])]

    def sides(record, left, right):
        choices = [[None] + [value for value in (int(default[record, other]) + step for step in (-1, 0, 1)) if every[record, name].values[0] <= value <= every[record, name].values[1]]
                   for name, other in ((left, right), (right, left))]
        return [{name: value for name, value in zip((left, right), pair) if value is not None} for pair in itertools.product(*choices)]
    for record, left, _, right in conditions:
        if record == "Set":
            some = sides(record, left, right)
            files = ["a:\n  teeth: 60\n" + "".join(f"  {name}: {value}\n" for name, value in given.items()) for given in some]
            for given, said in zip(some, each_of(errors, files)):
                if said != broken(record, given):
                    failures.append(f"conditions of Valid with {given}: {said}")
        else:
            some = sides(record, left, right)
            for start, base in itertools.product(range(0, len(some), 11), some[::3]):
                maps = dict(enumerate(some[start:start + 11], start=1))
                said = errors(f"maps:\n  default: {base}\n".replace("'", "") + "".join(f"  {n}: {given}\n".replace("'", "") for n, given in maps.items()))
                if said != [f"maps.{n}: {line}" for n in range(1, 12) for line in broken(record, {**base, **maps.get(n, {})})]:
                    failures.append(f"conditions of maps with default {base} and {maps}: {said[:4]}")


def check_faults():
    every = fields()
    booleans = [f for f in every if f.values == ("yes", "no")]
    integers = [f for f in every if f not in booleans]
    for end, past in ((0, -1), (1, 1)):
        written = [(name.lower(), value) for name, value in package(file_of(every, lambda f: [f"{f.name}: {f.values[end]}"]))[0]]
        if written != [(f.name, {"yes": "True", "no": "False"}.get(f.values[end], str(f.values[end]))) for f in every if f.prefix != "maps.default."]:
            failures.append(f"package of a file with every field at an end of its range differs from that file: {written}")
        check_each("value past a range", integers, lambda f: [f"{f.name}: {f.values[end] + past}"],
                   lambda f: f"{f.prefix}{f.name}: {f.values[end] + past} is outside {f.values[0]} .. {f.values[1]}")
    # Distances of each size, since the type of a field may be far wider than its range.
    for far in [digit * 10 ** size for size in range(14) for digit in (1, 3)] + [2 ** 32, 2 ** 64]:
        for value in (lambda f: f.values[1] + far, lambda f: f.values[0] - far):
            check_each("value far past a range", integers, lambda f: [f"{f.name}: {value(f)}"],
                       lambda f: f"{f.prefix}{f.name}: {value(f)} is outside {f.values[0]} .. {f.values[1]}")
    # Between the range of a field and the end of its type, that end included.
    for between in (lambda f: f.type_ends[0], lambda f: f.type_ends[1], lambda f: (f.type_ends[0] + f.values[0]) // 2, lambda f: (f.values[1] + f.type_ends[1] + 1) // 2,
                    lambda f: 1000 * f.values[1]):
        check_each("value in the range of its type alone", [f for f in integers if not f.values[0] <= between(f) <= f.values[1]], lambda f: [f"{f.name}: {between(f)}"],
                   lambda f: f"{f.prefix}{f.name}: {between(f)} is outside {f.values[0]} .. {f.values[1]}")
    for value in (0, 1, -1):
        check_each(f"value {value}", [f for f in integers if not f.values[0] <= value <= f.values[1]], lambda f: [f"{f.name}: {value}"],
                   lambda f: f"{f.prefix}{f.name}: {value} is outside {f.values[0]} .. {f.values[1]}")
    for tag, (text, read) in itertools.product(("", "!!int "), SPELLINGS):
        said = errors(file_of(integers, lambda f: [f"{f.name}: {tag}{text}"]))
        taken = [f"{f.prefix}{f.name}" for f in integers if said.count(f"{f.prefix}{f.name}: expected an integer, got {read!r}") != 1]
        if taken:
            failures.append(f"value {tag}{text}, no decimal integer, not refused: {taken}")
    others = [("'60'", "'60'"), ("60.0", "60.0"), ("", "None"), ("[60]", "[60]"), ("{}", "{}"), ("no way", "'no way'"), ("''", "''"),
              ("2026-01-02", "datetime.date(2026, 1, 2)"), ("[]", "[]"), ("[60, 61]", "[60, 61]"), ("2.5", "2.5"), ("~", "None"),
              ("!!set {a}", "{'a'}"), ("!!binary aGk=", "b'hi'"), ("teeth", "'teeth'"), ("slip_release", "'slip_release'"), ("default", "'default'"),
              ("maps", "'maps'"), ("=", "'='"), ("'5,000'", "'5,000'"), ("5e3", "'5e3'"), ("5000us", "'5000us'")]
    for value, shown in others + [("yes", "True"), ("no", "False")]:
        check_each(f"value {shown}", integers, lambda f: [f"{f.name}: {value}"], lambda f: f"{f.prefix}{f.name}: expected an integer, got {shown}")
    for value, shown in others + [("60", "60"), ("0", "0"), ("1", "1"), ("'false'", "'false'"), ("'True'", "'True'"), ("!!str yes", "'yes'"), ("y", "'y'"), ("n", "'n'")]:
        check_each(f"value {shown}", booleans, lambda f: [f"{f.name}: {value}"], lambda f: f"{f.prefix}{f.name}: expected true or false, got {shown}")
    for first, second, spelling in (("{0}", "{0}", str.title), ("{1}", "{0}", str.upper), ("", "{0}", str.capitalize), ("{0}", "{1}", str.upper),
                                    ("{1}", "{1}", str.title), ("", "{1}", str.capitalize)):
        check_each("name in two spellings", every, lambda f: [f"{f.name}: {first.format(*f.values)}", f"{spelling(f.name)}: {second.format(*f.values)}"],
                   lambda f: f"{f.prefix}{f.name} is given twice")
    for change, value in ((r"\1s", ""), (r"\1s", "{0}"), (r" \1", "{0}"), (r"\1 ", "{0}"), (r"\1-", "{0}"), (r"_\1", "{0}"), (r"a.\1", "{0}"),
                          (r"\1:", "{0}"), ("\\1\u00e9", "{0}"), (r"\1_", "{0}"), (r"\g<1>2", "{0}"), (r"\1 x", "{0}"), (r"x \1", "{0}")):
        check_each(f"name as {change!r}", every, lambda f: [f"'{re.sub('(.+)', change, f.name)}': {value.format(*f.values)}"],
                   lambda f: f"{f.prefix}{re.sub('(.+)', change, f.name)}: not a field of Antilock.Parameters.{f.record}")
    check_each("long s in a name", [f for f in every if "s" in f.name], lambda f: [f"'{f.name.replace('s', LONG_S, 1)}': {f.values[0]}"],
               lambda f: f"{f.prefix}{f.name.replace('s', LONG_S, 1)}: not a field of Antilock.Parameters.{f.record}")
    check_each("wide letter in a name", every, lambda f: [f"'{chr(ord(f.name[0]) + WIDE)}{f.name[1:]}': {f.values[0]}"],
               lambda f: f"{f.prefix}{chr(ord(f.name[0]) + WIDE)}{f.name[1:]}: not a field of Antilock.Parameters.{f.record}")
    for other in ("-", "", "__", " ", "."):
        check_each(f"{other!r} for each underscore of a name", [f for f in every if "_" in f.name], lambda f: [f"'{f.name.replace('_', other)}': {f.values[0]}"],
                   lambda f: f"{f.prefix}{f.name.replace('_', other)}: not a field of Antilock.Parameters.{f.record}")
    for cut in (slice(None, -1), slice(1, None)):
        check_each("name cut short", every, lambda f: [f"{f.name[cut]}: {f.values[0]}"],
                   lambda f: f"{f.prefix}{f.name[cut]}: not a field of Antilock.Parameters.{f.record}")
    for mark in ("\t", "\u00a0", "\u00ad", "\u200b", "\ufeff"):
        for place in (1, 99):
            check_each(f"name with {mark!r}", every, lambda f: [f"'{f.name[:place]}{mark}{f.name[place:]}': {f.values[0]}"],
                       lambda f: f"{f.prefix}{f.name[:place]}{mark}{f.name[place:]}: not a field of Antilock.Parameters.{f.record}")
    check_each("name as bytes", every, lambda f: [f"!!binary {base64.b64encode(f.name.encode()).decode()}: {f.values[0]}"],
               lambda f: f"{f.prefix}b'{f.name}': not a field of Antilock.Parameters.{f.record}")
    places = [next(group) for _, group in itertools.groupby(every, key=lambda f: f.heading)]
    for value in PLAIN + GROUPS:
        check_each(f"unknown keys with {value}", places[value in GROUPS:], lambda f: [f"{f.name}: {f.values[0]}"] + [f"{key}: {value}" for key in UNKNOWN],
                   lambda f: [f"{f.prefix}{shown}: not a field of Antilock.Parameters.{f.record}" for shown in UNKNOWN.values()])
    for above, value in itertools.product(("", "2.5:\n"), PLAIN):
        keys = {key: shown for key, shown in UNKNOWN.items() if above or key != "maps"}
        said = errors(above + "".join(f"{'  ' if above else ''}{key}: {value}\n" for key in keys))
        if said != [f"{shown}: not a field of Antilock.Parameters.Set" for shown in keys.values()]:
            failures.append(f"unknown keys with {value} under {above!r} not each refused: {said}")
    for (key, shown), value, above in itertools.product(UNKNOWN.items(), ("1", "0", "''"), ("", "1:\n  ")):
        if (above or key != "maps") and errors(f"{above}{key}: {value}\n") != [f"{shown}: not a field of Antilock.Parameters.Set"]:
            failures.append(f"unknown key {key} alone with {value} under {above!r} not refused")
    of_the_set, of_a_map = [f for f in every if f.record == "Set"], [f for f in every if f.prefix == "maps.default."]
    check_each("field of the set in a map", places[1:], lambda f: [f"{g.name}: {g.values[0]}" for g in of_the_set],
               lambda f: [f"{f.prefix}{g.name}: not a field of Antilock.Parameters.Thresholds" for g in of_the_set])
    check_each("field of a map in the set", places[:1], lambda f: [f"{g.name}: {g.values[0]}" for g in of_a_map],
               lambda f: [f"{g.name}: not a field of Antilock.Parameters.Set" for g in of_a_map])
    for value, shown in (("{slip_recover: 90}", "{'slip_recover': 90}"), ("{b: 1, c: 2}", "{'b': 1, 'c': 2}")):
        check_each(f"value {value}", [f for f in every if f.record != "Set"], lambda f: [f"{f.name}: {value}"],
                   lambda f: f"{f.prefix}{f.name}: expected an integer, got {shown}")
    of_one = [f for f in every if f.record == "Set"]
    plain = package("a:\n" + "".join(f"  {f.name}: {f.values[0]}\n" for f in of_one))[0]
    for above in ("", "h:\n", "h:\n  i:\n", "h:\n  maps:\n"):
        pad = "  " * above.count("\n")
        said = errors(above + "".join(f"{pad}{heading}:\n{pad}  x{n}: 1\n" for n, heading in enumerate(HEADINGS)))
        if sorted(said) != sorted(f"x{n}: not a field of Antilock.Parameters.Set" for n in range(len(HEADINGS))):
            failures.append(f"unknown key under each name of a heading, below {above!r}: not each refused: {said[:4]}")
        groups = [(heading, of_one[n::len(HEADINGS)]) for n, heading in enumerate(HEADINGS)]
        if package(above + "".join(f"{pad}{heading}:\n" + "".join(f"{pad}  {f.name}: {f.values[0]}\n" for f in group) for heading, group in groups))[0] != plain:
            failures.append(f"fields under each name of a heading, below {above!r}: another package than under one heading")
    lines, expected = ["base: &m 60", "empty: &g {}", "full: &f {teeth: 60}"], []

    def twice(pad, key, shown, first, second, again=None):
        """Lines of a key with one value and then, as again if given, with another, and what the generator says at its second place, for an alias at its first."""
        place = len(lines) + 1
        for name, value in ((key, first), (again or key, second)):
            lines.extend(f"{pad}{name}:{value and ' ' + value}".replace(" \nPAD", "\nPAD").replace("\nPAD", "\n" + pad).split("\n"))
        expected.append(f"line {place if again and again.startswith('*') else len(lines) - second.count(chr(10))}: {shown} is given twice")
    pairs = list(itertools.product(KINDS, repeat=2))
    for n, ((first, second), quote) in enumerate(itertools.product(pairs, ("", "'", '"'))):
        twice("", f"{quote}k{n}{quote}", f"k{n}", first, second)
    some = [pair for pair in pairs if pair[0] == pair[1] or "1" in pair]
    for n, (first, second) in enumerate(some, start=1000):
        twice("", n, n, first, second)
    for depth in (1, 2):
        lines.extend(["deep:"] * (depth - 1))
        for n, ((key, shown), (first, second)) in enumerate(itertools.product(TWICE.items(), some)):
            lines.append(f"{'  ' * (depth - 1)}h{n}:")
            twice("  " * depth, key, shown, first, second)
        for n, (key, again, shown) in enumerate(AGAIN):
            for m, (first, second) in enumerate(some[::12]):
                lines.append(f"{'  ' * (depth - 1)}g{n}.{m}:")
                twice("  " * depth, key.replace("&k", f"&k{depth}_{n}_{m}"), shown, first, second, again.replace("*k", f"*k{depth}_{n}_{m}"))
    said = [line for line in errors("\n".join(lines) + "\n") if line.startswith("line ") and line.endswith("is given twice")]
    if sorted(said) != sorted(expected):
        failures.append(f"key given twice with each kind of value: not one message for each: {sorted(set(said) ^ set(expected))[:4]}")
    lines, expected = ["base: &m", "  teeth: 60"], []
    for depth in (1, 2):
        lines.extend(["far:"] * (depth - 1))
        for n, (first, second, key, again) in enumerate(itertools.product(MERGED, MERGED, MERGES, MERGES)):
            lines.extend([f"{'  ' * (depth - 1)}h{n}:", f"{'  ' * depth}{key}: {first}", f"{'  ' * depth}{again}: {second}"])
            expected.append(f"line {len(lines)}: << is given twice")
    said = [line for line in errors("\n".join(lines) + "\n") if line.startswith("line ")]
    if sorted(said) != sorted(expected):
        failures.append(f"merge key given twice with each kind of value: not one message for each: {sorted(set(said) ^ set(expected))[:4]}")
    said = errors("".join(f"h{n}:\n  x{n}: 1\n" for n in range(70)))
    if said != [f"x{n}: not a field of Antilock.Parameters.Set" for n in range(70)]:
        failures.append(f"unknown key in each of 70 groups not each refused: {said[:4]}")


for vehicle, expected in BOTH:
    if [line for line in errors(vehicle) if "expected an integer" not in line] != expected:
        failures.append(f"{vehicle!r}: not both of {expected}")
each_of(lambda file: run(file[0], None if isinstance(file[1], list) else file[1], SPEC), FILES)
assert SPEC.count(LAST) == 1
for vehicle, condition, expected in CONDITIONS + [("", condition, f"condition of Valid not read: {condition}") for condition in UNREAD]:
    run(vehicle, expected, SPEC.replace(LAST, f"{LAST}\n      and then {condition}"))
older = "--  function Valid (P : Set) return Boolean is (P.Loop_Period_us <= P.Release_Pulse_us);\n"
wrapped = SPEC.replace(" < P.Supply_Max_mV", "\n             < P.Supply_Max_mV").replace(";\n", ";  --  note\n")
run("a:\n  teeth: 60\n  supply_min_mv: 16500\n", "supply_min_mv < supply_max_mv does not hold", older + wrapped)
run("a:\n  teeth: 60\n", None, older + wrapped)
run("a:\n  teeth: 150\n", "teeth: 150 is outside 12 .. 100", SPEC, UNITS.replace("12 .. 200", "12 .. 100"))
run("a:\n  teeth: 60\n", "range of teeth not read: Positive", SPEC.replace("Tooth_Count :=", "Positive :="))
bare = SPEC.replace("Speed range 500 .. 10_000 :=", "Speed :=").replace("Permille range 50 .. 900 :=", "Permille :=")
assert bare.count(" range ") == SPEC.count(" range ") - 2
run("a:\n  speed_floor: 120000\nmaps:\n  2:\n    slip_release: 1000\n", None, bare)
run("a:\n  speed_floor: 120001\n", "speed_floor: 120001 is outside 0 .. 120000", bare)
run("maps:\n  2:\n    slip_release: 1001\n", "maps.2.slip_release: 1001 is outside 0 .. 1000", bare)
with tempfile.TemporaryDirectory() as folder:
    spec = pathlib.Path(folder) / "antilock-parameters.ads"
    spec.write_text(SPEC)
    spec.with_name("antilock-units.ads").write_text(UNITS)
    r = subprocess.run([sys.executable, TOOL, ROOT / "params" / "vehicle.example.yaml", "--spec", spec], capture_output=True, text=True, timeout=60)
    if "one of the arguments package --check is required" not in r.stderr or spec.read_text() != SPEC:
        failures.append(f"--spec with no package: {(r.stdout + r.stderr).strip()[-200:]}")
of_map, of_set = (re.findall(r"(\w+)\s*:[^:;]*:=\s*(\w+);", part) for part in SPEC.split("type Map_Table"))
defaults = of_set + of_map * 11
for vehicle, expected in FILES + [(VEHICLE, CHANGED)]:
    if isinstance(expected, list) and changed(vehicle) != expected:
        failures.append(f"{(vehicle or 'empty file')!r}: package with other values than its defaults and {expected}")
check_faults()
if package("a:\n  rear_axle_combined: false\n")[0] != defaults:
    failures.append("package of a file with a default value differs from the defaults of the specification")
each = [[(name, "True" if value == "False" else str(int(value) + n)) for name, value in part] for n, part in enumerate([of_set] + [of_map] * 12, start=1)]
assert not set(sum(each, [])) & set(defaults)
headings = ["a", "maps:\n  default"] + [f"  {n}" for n in range(1, 12)]
groups = ["".join(f"    {name.lower()}: {value}\n" for name, value in part) for part in each]
if package("".join(f"{heading}:\n{group}" for heading, group in zip(headings, groups, strict=True)))[0] != each[0] + sum(each[2:], []):
    failures.append("package of a file with every field differs from that file")
nested = "".join(f"{'  ' * n}a:\n{'  ' * n}  {name}: {value}\n" for n, (name, value) in enumerate(each[0]))
if package(nested)[0] != each[0] + of_map * 11:
    failures.append("package of a file with each field one heading deeper differs from that file")
twice, names, repeats = "".join(f"{heading}:\n{group}{group}" for heading, group in zip(headings, groups, strict=True)), set(), []
for n, line in enumerate(twice.splitlines(), start=1):
    name, _, value = line.strip().partition(":")
    repeats += [f"line {n}: {name} is given twice"] if name in names else []
    names = names | {name} if value else set()
if len(repeats) != len(sum(each, [])) or sorted(errors(twice)) != sorted(repeats):
    failures.append("fields given twice in every group are not each refused once")
for wrong in (range(1, 12, 2), range(2, 12, 2)):
    if errors("maps:\n" + "".join(f"  {n}:\n    slip_recover: 200\n" for n in wrong)) != [f"maps.{n}: slip_recover < slip_release does not hold" for n in wrong]:
        failures.append("condition of a map not checked for each map by itself")
if errors("maps:\n  default:\n    slip_recover: 200\n") != [f"maps.{n}: slip_recover < slip_release does not hold" for n in range(1, 12)]:
    failures.append("condition of a map not checked with the default group")
for group in ("", " {}", "\n    slip_release: 300", "\n    slip_release: 300\n    slip_recover: 90", "\n    b: 1", "\n    teeth: 60"):
    said = errors("maps:\n  2:\n    slip_release: 300\n" + "".join(f"  {position}:{group}\n" for position in POSITIONS))
    # A key of such a group may have a message of its own.
    said = [line for line in said if not line.endswith(": not a field of Antilock.Parameters.Thresholds")]
    if said != [f"maps.{shown}: expected default or a position 1 .. 11" for shown in POSITIONS.values()]:
        failures.append(f"positions that are none not each refused: {said}")
text = package(VEHICLE)[1]
if re.findall(r"(\d+) => \(", text) != [str(n) for n in range(1, 12)] or not (text.startswith(HEAD) and text.endswith(TAIL)):
    failures.append(f"package without maps 1 to 11 in order, or with another text around its values: {text}")
named = {" ".join(m).lower() for m in re.findall(r"P\.(?:Maps \(M\)\.)?(\w+) (<=?) P\.(?:Maps \(M\)\.)?(\w+)", " ".join(SPEC.split()))}
tested = {e.split(": ")[-1].removesuffix(" does not hold") for _, e in FILES if isinstance(e, str) and e.endswith("does not hold")}
check_held()
if named != tested:
    failures.append(f"conditions of Valid with no file here, or files with no condition: {sorted(named ^ tested)}")
for f in failures:
    print(f"test-gen-vehicle: {f}")
sys.exit(1 if failures else 0)
