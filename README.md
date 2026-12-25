# ada-antilock

[![SPARK Proofs](https://github.com/Jbsco/ada-antilock/actions/workflows/prove.yml/badge.svg)](https://github.com/Jbsco/ada-antilock/actions/workflows/prove.yml)
[![Scenario Checks](https://github.com/Jbsco/ada-antilock/actions/workflows/test.yml/badge.svg)](https://github.com/Jbsco/ada-antilock/actions/workflows/test.yml)
[![Style](https://github.com/Jbsco/ada-antilock/actions/workflows/style.yml/badge.svg)](https://github.com/Jbsco/ada-antilock/actions/workflows/style.yml)

An anti-lock brake controller in SPARK and Ada, built as a library. A vehicle configures
it from a vehicle file and runs it on an STM32F4 flight controller board. It drives the
valves and pump of a hydraulic unit with two on/off valves per wheel.

The core is proved:

- no outlet opens on a wheel that is not slipping past its threshold
- no release pulse outlasts its bound or its budget
- nothing is energized without the pedal, below the speed floor, with the map off, outside
  the supply range, with a sensor down or after a fault
- pump runs whenever an outlet is open

The de-energized unit is the plain hydraulic path from the pedal to the calipers, and the
controller only ever modulates below the pedal's pressure.

The repository follows the conventions of [adaflight](https://github.com/Jbsco/adaflight):
Alire crates, a proved core beside a host test crate, one-line gates, and a design ledger.

## Contents

- [Status](#status)
- [Repository layout](#repository-layout)
- [Configuration](#configuration)
- [Development](#development)
- [Safety model](#safety-model)
- [Verification policy](#verification-policy)
- [License](#license)

## Status

The core contains:

<details>
<summary><b>Kinematics</b> (2)</summary>

- integer kinematic units, wheel speed from tooth-edge periods with an aging bound, acceleration
  and slip
- vehicle reference speed with its ramp from the accelerometer

</details>

<details>
<summary><b>Control</b> (2)</summary>

- per-wheel cycle: passive, hold, release in bounded pulses on a budget, build in pulses, with
  thresholds of eleven maps and an off position
- four-wheel controller with fault monitor, enable conditions, valve relay, pump and warning lamp,
  with a three-channel option for one rear sensor

</details>

<details>
<summary><b>Configuration</b> (1)</summary>

- parameter set every vehicle file fills, with ranges and conditions between fields

</details>

The state of `main`:

- Core proves at level 2: every check proved, no `pragma Assume`, no justified suppression
  (`gnatprove` 16.1.0 with its provers CVC5 and Z3, and type sizes of `gnat_arm_elf` 16.1.0
  for the first board).
- Scenario gate passes on the plant model, braking from 80 km/h with the map on against
  the map off. Dry asphalt takes 29.9 m against 33.8 m locked, wet asphalt 36.5 m against
  42.1 m, snow 140.4 m against 192.6 m and a split surface 32.8 m against 37.5 m. The
  longest wheel lock with the map on is 0.55 s on snow and under 0.3 s on the other three.
  On ice neither run stops within the 20 s window, and no wheel locks with the map on.
- Load scenarios on the plant model, with pitch transfer: dry asphalt 31.5 m with the map
  on against 31.0 m with it off, and wet asphalt 35.4 m against 48.4 m. A crest gives 37.5
  m against 36.3 m, and washboard 34.7 m against 31.3 m. Caliper pressure is back 0.56 s
  after a wheel reloads past the crest. `DESIGN.md` D17 has what these runs show.
- Low accelerometer scenarios on the plant model: with a reading at half and at zero,
  dry asphalt takes 93.0 m and 104.5 m against 33.8 m locked, and no fault latches. No gate
  run with the map on has every caliper under 100 kPa at full pedal for as long as 0.4 s.
  `DESIGN.md` D19 has the hold bound behind that figure. `ROADMAP.md` has the open
  question.
- No target builds yet. `docs/boards/clracing-f4s.md` contains the pin plan of the first board
  and `flash.do` the DFU recipe; `ROADMAP.md` has the phases.

## Repository layout

| Path | Contents |
|---|---|
| `core/` | SPARK library crate `antilock_core`: proved, hardware-independent core |
| `tests/` | Host crate `antilock_tests`: plant model and scenario checker |
| `proof/` | Crate `antilock_proof`: GNATprove and the first board's compiler for `prove.do` |
| `tools/` | Vehicle generator with its tests, markdown rendering check, changed-units selection, proof scope check with its test |
| `params/` | Example vehicle file |
| `docs/` | Safety case, hardware notes, parameter reference, board notes |
| `style.do`, `test.do`, `prove.do`, `verify.do`, `flash.do` | Gates and flash recipe, runnable with `bash` or `redo` |
| `DESIGN.md` | Numbered design decisions with their reasons |
| `ROADMAP.md` | Phases and open questions |

## Configuration

A vehicle keeps its parameters in a YAML file in its own repository and names it in
`.env.override`, which replaces the tracked defaults of `.env`:

    ANTILOCK_BOARD=clracing_f4s
    ANTILOCK_VEHICLE=../my-vehicle/antilock-vehicle.yaml

`tools/gen-vehicle.py` turns the file into the `Antilock.Vehicle` package a target build
compiles in, checking every value against the range the core declares and the conditions
between fields; `docs/parameters.md` lists them. The library never contains a vehicle:
its name, its tire, its unit and its tuning live in that file.

    python3 tools/gen-vehicle.py params/vehicle.example.yaml --check

## Development

[Alire](https://alire.ada.dev) provides the compiler and prover; PyYAML provides the
generator's parser.

    cd core && alr build                      # build the core
    bash test.do                              # test the generator, run the scenarios on the example vehicle
    bash prove.do                             # SPARK proof of the core
    bash verify.do                            # every gate, cheapest first
    bash flash.do                             # flash the board named in .env over DFU

A change is finished when `verify.do` is green. Scenario traces land in `tests/out` as
CSV, one per run, with vehicle and wheel speeds, reference, pressures, phases, slip, wheel
accelerations and wheel loads per controller step.

## Safety model

`docs/safety-case.md` lists the claims the core proves, the assumptions the board and
installation have to meet, and hazards with their mitigations. `docs/hardware.md`
describes sensors, the hydraulic units the board can drive, coil drivers, the valve relay
and the supervisor.

The non-goals of `DESIGN.md` D2 are enforced: no stability control, no engine torque
requests, no proportional or three-position valves, no brake by wire, no vehicle and no
drivers in the core. Brake traction at crawl speed is in scope as Phase 7 of `ROADMAP.md`,
with no code in the core yet. Yaw control is a candidate, Phase 8, outside the core until
D2 is amended.

## Verification policy

- Every unit in `core/` is SPARK and proves free of run-time errors and of the
  functional contracts the safety case names, with no `pragma Assume` and no justified
  suppression. `prove.do` fails on either.
- Every procedure in `core/` is proved to return. `prove.do` fails where that proof is
  missing for one of them, or where a unit is not analyzed in full (`DESIGN.md` D4).
- Proof takes type sizes from the first board's compiler and runtime, not from the machine
  that runs it (`DESIGN.md` D4).
- `Antilock.Channel_Rules` states one channel step a second time, from `DESIGN.md`, and the
  proof compares both statements for every input (`DESIGN.md` D20).
- `Antilock.Channel_Durations` proves how long a channel's pump request and build pulse
  last, and that release time is at most twice the release budget over any interval of one
  window's length (`DESIGN.md` D21).
- Every push and pull request proves the whole core, runs the scenarios and the style
  gate. `tools/changed-units.py` selects the units a change touched for a local run. It
  leaves out units that use them, so a change to `Step` needs the whole core to prove its
  rules and durations. So does a changed type or default of a specification, whose
  constant is in `Antilock.Defaults`.
- Scenario gate limits, with the example vehicle: stopping distance ratio, longest wheel
  lock, time with every caliper released at full pedal, valve behaviour below the speed
  floor and with the map off, and fault state. Load
  scenarios add limits on wheel spin-up and pressure recovery after a crest. These limits
  are a regression gate for the cycle, not a prediction for a vehicle (`DESIGN.md` D13).
- Direct checks in the scenario gate step one channel from a set state, once for each way
  out of a hold and a build of an enabled channel. They step a disabled channel on a spent
  budget, within its release window and at its end. They also step a channel whose release
  window is no multiple of its loop period.
- Sweep of one channel steps it from each phase over slip, speed change, budget and window
  time values at their thresholds and range ends, enabled and disabled (`DESIGN.md` D19). It
  also reads pump run-on time and pump request at each step it takes (`DESIGN.md` D11), and
  inlet state, pulse length, pulse time and valve command after each step that ends in build
  (`DESIGN.md` D7). It runs at the example loop period and again at 3 ms and 4.51 ms, and at
  each it also steps from two million drawn states.
- Direct checks of pump run-on read it after `Init` and after one step at named run-on times
  and loop periods, and count request steps after a release (`DESIGN.md` D11).
- Direct checks of one reference update and its largest drop read named inputs
  (`DESIGN.md` D8).
- Direct checks of build pulses step a whole build at 5 ms, 1 ms, 3 ms and 4.5 ms, each with
  and without pump run-on and budget left and at two slips, against D7's pulses (`DESIGN.md`
  D7).
- `style.do` fails on a compile warning, on markdown the local viewer would not render, on
  a local path, on a downstream vehicle's name anywhere, and on a sibling project's name
  outside this file and the design ledger.

## License

GPL-3.0-or-later. See `LICENSE`.
