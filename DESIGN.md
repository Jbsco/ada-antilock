# Design decision ledger

Decisions are dated and numbered. A reversal gets a new entry, never an edit.

## D1. The GPL-3.0-or-later license (2026-10-19)

The library shares its license with [adaflight](https://github.com/Jbsco/adaflight), the
flight controller port in SPARK whose repository conventions this one follows, so that
filters, drivers and board support can move between the two in either direction. A
library with no inherited code could take a permissive license; we chose the copyleft so
that a brake controller derived from this one stays open.

## D2. Scope and non-goals (2026-10-19)

The core computes valve commands for a hydraulic unit with two on/off solenoid valves per
wheel (inlet open and outlet closed when de-energized) and a return pump, from four wheel
speed samples, the longitudinal accelerometer, the pedal pressure and switch, the map
switch and the supply voltage. It runs a bounded slip cycle per wheel and a fault monitor,
and it decides the valve relay, the pump and the warning lamp.

Non-goals, enforced:

- No stability control, traction control or engine torque requests.
- No proportional (linear) valves and no three-position valves; a unit of that kind needs
  a different actuator model.
- No brake-by-wire: the de-energized unit is the hydraulic path from the pedal to the
  calipers, and the controller only modulates below the pedal's pressure.
- No vehicle in the library: a vehicle's parameters arrive through its vehicle file (D6),
  and its name never appears here (D15).
- No board drivers in the core: the target crate reads the sensors and drives the coils.

Amended 2026-10-19: the traction and stability non-goals stand, and `ROADMAP.md` records
two candidates for a later entry here: brake traction at crawl speed on a twelve-valve
unit, which is an electronic differential lock and covers launch, and yaw control on
loose surfaces from the board's gyro and a steering angle sensor. The first downstream
vehicle is a part-time four-wheel-drive truck whose owner wants locked four-wheel drive
predictable on loose surfaces at speed, with casual rallycross in view. Both candidates
build pressure without the pedal, which the enable clause of `Antilock.Controller.Step`
forbids, so opening either one splits that claim into no release without the pedal and a
build without it bounded in speed, time, pressure and duty, and adds the hazard to
`docs/safety-case.md` before any code.

Amended 2026-12-13: traction control is a feature of this library, and the first non-goal
above no longer covers it. It acts through the brakes, and engine torque requests stay a
non-goal. `ROADMAP.md` plans it as Phase 7 in two forms. In one, the driver's pedal
supplies pressure, and closed inlets on wheels with grip send it to a spinning wheel. In
the other, a pump builds that pressure with the pedal untouched, as the amendment above
describes. Stability control stays a non-goal, with yaw control a candidate.

No claim proved today changes with this entry. The pedal-sourced form keeps caliper
pressure at or below the pedal's. It closes an inlet on a wheel that is not slipping, and
it acts with the vehicle below the speed floor, so it changes the enable clause and needs
a bound on that hold. The pump-sourced form builds above pedal pressure. The brake-by-wire
non-goal above forbids that, and it stands until a later entry changes it, before any
pump-sourced code.

Both forms need a vehicle speed that a spinning wheel does not raise. The reference of D8
is never below the fastest wheel. With one wheel spinning and the pedal applied, wheels
with grip read slip against it, and the anti-lock cycle can release them. Phase 7 starts
from these claims and from its hazards in `docs/safety-case.md`, before any code.

## D3. Repository layout (2026-10-19)

- `core/` is the SPARK library crate `antilock_core`: hardware independent, proved, no
  platform code.
- `tests/` is the host crate `antilock_tests`: a longitudinal vehicle model and the
  scenario checker, Ada with floating point, outside SPARK.
- `tools/` holds the repository tooling: the vehicle generator and the markdown and
  changed-units checks.
- `params/` holds the example vehicle file. A vehicle keeps its own file in its own
  repository and names it in `.env.override`.
- `docs/` holds the safety case, the hardware notes, the parameter reference and the
  board notes.
- Target crates will sit under `targets/<board>/` as they land.

Each crate is an Alire crate with its own manifest.

## D4. Where SPARK applies (2026-10-19)

Every unit in `core/` is SPARK and proves at level 2 with no `pragma Assume` and no
justified suppression. The proof covers absence of run-time errors (Silver) and the
functional contracts of `docs/safety-case.md`: the valve command follows the phase, a
disabled channel is passive, a release pulse is bounded, release draws on a budget,
release starts only on a slipping wheel, the pump runs with an open outlet, and the
controller energizes nothing without the pedal, below the speed floor, with the map off,
outside the supply range, with a sensor down or after a fault. `prove.do` prints the
assume count on every run. The plant model and the checker are tested, not proved.

## D5. Integer units (2026-10-19)

Speeds are millimetres per second, accelerations millimetres per second squared, slip
permille, pressures kilopascals, durations microseconds, each a range type in
`Antilock.Units`. Intermediate products use 64-bit integers. We chose integers over
floating point because linear integer arithmetic proves at level 2 where floating point
needs bounded subtypes and lemmas, and because 1 mm/s resolves finer than any wheel
sensor. A result that saturates (a speed past 120 m/s, an acceleration past 20 g, a
duration past 2 000 s) states the exact value and the saturated case in its
postcondition, so the bound is proved rather than hidden.

## D6. Vehicle parameters as a generated package (2026-10-19)

`tools/gen-vehicle.py` reads a vehicle YAML file and writes `Antilock.Vehicle`, a package
with one constant of `Antilock.Parameters.Set`. The generator takes every field's range
and default from the Ada specification, so a range exists once; it refuses a value out of
range, an unknown key, and a set that breaks the conditions of
`Antilock.Parameters.Valid`, and the generated package asserts `Valid` again at
elaboration. The core proves for every parameter set that `Valid` admits, so a vehicle
file never changes what is proved. `.env` names the board and the vehicle file for a
build; `.env.override`, untracked, replaces them on one machine.

## D7. The control cycle (2026-10-19)

Each wheel runs the cycle of `Antilock.Channel`: passive, hold when the wheel decelerates
past the map's threshold or slips past the release threshold, release in pulses of
`Release_Pulse_us` while the slip stays past the release threshold without the wheel
re-accelerating and the budget lasts, hold again while the wheel re-accelerates, build
once its slip falls to the recover threshold, as one inlet pulse and then short ones with
pauses, until the wheel decelerates past the threshold again. A hold without recovery or
release lasts at most `Hold_Max_us` and a build at most `Build_Max_us`. Holding through
the recovery matters on ice, where a released wheel takes a second to spin back up: a
release pulse there spends budget without lowering a pressure that is already below the
road's torque, and a build before the recovery locks the wheel again.
The thresholds come from one of eleven maps, selected by a twelve-position switch whose
position 12 is off, the dial convention of the Bosch Motorsport ABS M5, so a driver of
either system meets the same dial.

Amended 2026-12-13: a hold ends at `Hold_Max_us` only while slip is under the release
threshold. Past that threshold with a spent budget, a hold lasts until the budget
refills (D12).

## D8. The reference speed (2026-10-19)

The vehicle reference is the fastest wheel, held up by a ramp when every wheel falls
faster than the vehicle does: the previous reference less the accelerometer's measured
deceleration, capped at the parameter `Max_Vehicle_Decel`, plus a margin, over one loop
period. A locked four-wheel-drive train can bring all four wheels down together; the ramp
keeps the slip visible for the length of the budget. The ramp follows the measurement
rather than the parameter because on ice the vehicle sheds 0.5 m/s2 while the wheels
stop in a tenth of a second: a ramp at the dry-road parameter would run the reference
down to the speed floor within two seconds and end control with the wheels locked. The
accelerometer is therefore part of the controller, and a board without one reports
`Sensors_OK` false.

## D9. The three-channel layout (2026-10-19)

A hydraulic unit with one rear channel (`Rear_Axle_Combined`) takes the axle's speed
sample as the rear left wheel. The rear left channel drives both rear outputs and the
rear right channel is never stepped. The sensor can then sit at the pinion or the
driveshaft, and the rear logic is select-low by construction.

## D10. Faults, the relay and the supply range (2026-10-19)

A fault latches until `Init`: a wheel without edges while the vehicle moves off the pedal
for longer than the grace period, a sensor the board reports failed, or pedal pressure
without the pedal switch. A fault drops the valve relay, which de-energizes every coil
whatever the commands say, and lights the lamp. The supply range only inhibits control
while it lasts, since the voltage sags during cranking and recovers. A wheel without
edges is counted only off the pedal, because a wheel the driver holds locked stops
emitting edges too.

## D11. The pump policy (2026-10-19)

The pump runs while any channel releases, and for `Pump_Run_On_us` after a release, and
only while the controller is enabled. A release without the pump fills the low-pressure
accumulator and the pedal sinks; a pump without a release does nothing but wear.

## D12. The release budget (2026-10-19)

Each channel may release for `Release_Budget_us` within each fixed window of
`Release_Window_us`, and the budget refills at the window's end. Over any sliding
interval of one window's length the release time is therefore at most twice the budget.
The bound caps what a wrong release can take from the driver: a channel that releases on
a bad signal returns the pedal's pressure after the budget, and the window gives it back.

Amended 2026-12-13: a channel does not return the pedal's pressure after its budget while
slip reads past the release threshold. It stays in hold with its inlet closed until the
budget refills, then releases again. The washboard run of D17 has 1.9 s of released
brakes that way, and `ROADMAP.md` has the open question.

## D13. The host plant model (2026-10-19)

`tests/` integrates a longitudinal vehicle: four wheels on the Burckhardt tire curve
(dry asphalt, wet asphalt, snow, ice), caliper pressure as a first-order lag toward the
master cylinder with the inlet open and toward zero with the outlet open, tooth-edge
sensors from the wheel angle, and the longitudinal acceleration of the body. The
scenario checker brakes from 80 km/h on each surface and on a split surface, with the
map on and off, and holds the stopping distance ratio, the longest wheel lock, the valve
behaviour below the speed floor and with the map off, and the fault state against
limits. The limits are a regression gate for the cycle and the monitor, not a prediction
for a vehicle: the model has no load transfer, no lateral dynamics and no valve delay.

Amended 2026-12-13: D17 adds load transfer and road profiles to the model.

## D14. The first target (2026-10-19)

The first board is the CLRacing F4S, an STM32F405RGT6 flight controller with an MPU-6000
on SPI, whose pads the pin plan in `docs/boards/clracing-f4s.md` reassigns to four
wheel speed inputs, ten outputs for the coils, the pump and the relay, two pressure
inputs, the map ladder and the pedal switch. The target crate is roadmap Phase 1. The
plan is taken from the CLRACINGF4 target map and has to be confirmed against a resource
dump of the board before the first bench run.

## D15. Sanitization (2026-10-19)

The library names no downstream vehicle anywhere, and names its sibling projects only in
the README and this ledger. `style.do` checks both on every run, together with local
paths.

Amended 2026-10-19: the board notes under `docs/boards/` cite the flight firmware whose
target map a pin plan comes from, by name, since the provenance of a pin assignment is
part of the plan. The gate allows that name there and nowhere else outside the README and
this ledger. The gate reads tracked files only, so it checks a new file once the file is
staged or committed; the first push failed on exactly this case.

## D16. Ada language level (2026-10-19)

The sources use the Ada 2012 forms of aggregates and assignment, as adaflight does, so
code moves between the two without edits.

## D17. Normal load in the plant model (2026-12-13)

The plant model of D13 gave each wheel a fixed load. `Plant.Normal_Load` adds two effects
where a scenario sets them. Pitch transfer moves load from rear axle to front axle in
proportion to braking force and to `CG_Height` over `Wheelbase`, behind a first-order lag
of `Tau_Pitch`. A road profile scales each axle's load, pitch transfer included, while it
passes a stretch: a crest leaves a fraction of that load, and washboard swings the
fraction about one.

The five scenarios of D13 run with `CG_Height` at zero on a level road. Their traces equal
those of the model before this entry in each column that it had, and gain a load column
per wheel. We kept them unchanged so that the gate for the cycle did not move with the
model. Four scenarios add a center of gravity 0.65 m high over a 2.65 m wheelbase, braking
from 80 km/h on map 6 as the others do.

| Scenario | Map on | Map off | Limit on the ratio |
|---|---|---|---|
| Pitch transfer, dry asphalt | 31.5 m | 31.0 m | 1.10 |
| Pitch transfer, wet asphalt | 35.4 m | 48.4 m | 0.85 |
| Crest on dry asphalt: 3 m at 0.1 of wheel load, 13.9 m into the stop | 37.5 m | 36.3 m | 1.10 |
| Washboard on dry asphalt: load swing of 0.6 every 0.75 m, from 8.9 m into the stop | 36.5 m | 31.3 m | 1.25 |

Each run with the map on keeps wheel lock under 0.3 s. Past the crest the slowest wheel
turns at 0.8 of vehicle speed 0.05 s after its load returns, against a limit of 0.10 s.
Its caliper is back at 0.9 of its earlier pressure after 0.56 s, against a limit of 0.60
s. The checker also confirms that each profile has a run that reached its full depth, and
that locked wheels slow the vehicle in proportion to the load that a profile leaves.

Three of these runs stop no shorter with the map on, and the limits record that without
accepting it.

With pitch transfer on dry asphalt, 8000 kPa at the pedal does not lock a front wheel of
this plant. With the map off, a front wheel stays at 0.95 of vehicle speed and each rear
wheel locks. With the map on, the front left channel enters hold on the deceleration
trigger 0.13 s after the pedal moves, at 1.9 % slip and 3500 kPa. Its build comes within
50 kPa of pedal pressure about 1.3 s later, and the run ends about 0.5 m longer.

Over the crest the front left channel releases from 7159 kPa to 580 kPa. The build of D7
returns pressure to 6011 kPa in the 0.5 s that `Build_Max_us` allows, and the channel then
goes passive. Deceleration is 5.0 m/s² during that build, against 9.0 m/s² after it. With
the map off, the rear wheels are locked before the crest, as with pitch transfer alone.
The front wheels lock on it, and all four stay locked past it, at 7.4 m/s².

On washboard, from the start of the stretch down to 3 m/s, the front left channel is in
hold for 0.45 of the trace samples and the rear left for 0.65. Front left pressure is 4634
kPa 2.0 s into the stop, against 7999 kPa with the map off. It seems plausible that the
swing in load reads as wheel deceleration past the map's threshold.

Near its end, that run has its brakes released. For 1.9 s from 3.3 s into the stop, every
caliper is under 100 kPa with 8000 kPa at the pedal, and the vehicle rolls 2.2 m at about
1.2 m/s. No other run with the map on has a sample with every caliper under 100 kPa at
full pedal.

The reference of D8 reads 1.87 m/s when that time begins, above wheels that turn at
vehicle speed, so slip reads 36 %. It falls at 0.2 m/s² to `Speed_Floor`, where each
channel goes passive and pressure returns. Until then each channel stays in hold between
release pulses.

The cause is in the plant model. From 2.9 s into the stop, for 0.19 s, vehicle
deceleration in the model swings by 3.3 m/s² or more within each control period. Early in
that time, at 2.0 m/s, it steps between about 8 and 2 m/s² on alternate integration steps,
and the front wheel speeds step with it.

The checker takes one acceleration sample on every tenth step. In that time each sample is
within 0.3 m/s² of the lowest deceleration of its period. The samples average 1.2 m/s²
while the vehicle slows at 4.2 m/s², so the ramp of D8 falls slower than the vehicle. The
reference is 0.09 m/s above vehicle speed when that time begins and 0.64 m/s above it at
its end.

With the mean acceleration of its ten plant steps as the controller's input, that run has
no sample with every caliper under 100 kPa at full pedal, and it stops in 34.1 m. The
checker's sample is as it was, and that change is left for a later entry.

`docs/safety-case.md` lists an accelerometer that reads low as an open hazard, and `core/`
is as it was before this entry.

The model has no suspension travel, no tire relaxation, no lateral dynamics and no valve
delay, and a locked wheel on a loose surface builds no wedge. These limits are a
regression gate, as in D13, and no prediction for a vehicle.

## D18. Load and drive-train candidates (2026-12-13)

We reviewed proposals for wheel load, unloaded wheels and drive-train state against the
runs of D17. No decision here amends D2 or a proved claim, and `ROADMAP.md` lists each
question that stays open.

- Build after a reload: open question. Past the crest of D17 the build returns pressure to
  6011 kPa in 0.5 s. Wheel re-acceleration marks a reload, so a rule from wheel speed
  alone comes before any load input.
- Load estimate per wheel as an optional core input: candidate, not scheduled. A body
  accelerometer gives pitch transfer and not one wheel's load over washboard, and travel
  sensors are a vehicle matter. An estimate would shorten or defer a build and never
  start a release, so the release claims would stay as proved.
- Unloaded wheel: no rule now. Wheel speeds do not tell a crest from ice, so a hold in
  place of a deep release waits for a load estimate. In the crest run with the map on, the
  reference of D8 stayed within 0.25 m/s of vehicle speed down to 3 m/s.
- Drive-train state input with three states, free, locked and locked low range:
  candidate. The plant model has no coupled train, so a scenario with one comes first.
- Loss of an optional input: rule for each such input. One that fails its range or
  plausibility check goes invalid, the core runs its plain cycle, and no fault latches.
  D10 stays as written for sensors that the cycle depends on.
- Coil-on budget for changeover and intake coils: joins the claims that Phase 7 needs.
- Low-speed turn assist: candidate in the Phase 8 family, last in order.

One measurement came with this review. With the deceleration trigger removed from the
passive phase of D7, the plant stops shorter with the map on in each load scenario of D17.

| Scenario | With the trigger | Without it |
|---|---|---|
| Pitch transfer, dry asphalt | 31.5 m | 29.7 m |
| Pitch transfer, wet asphalt | 35.4 m | 35.3 m |
| Crest on dry asphalt | 37.5 m | 35.8 m |
| Washboard on dry asphalt | 36.5 m | 32.4 m |

On level snow the stop is 0.7 m longer without it. Past the crest, pressure is back after
0.62 s without it, against 0.56 s with it and the 0.60 s limit of D17. The washboard run
with the trigger includes the 2.2 m that D17 records with released brakes. Without it an
outlet is open on 192 channel steps of that run, against 824 with it. The plant has no
valve delay and no tire relaxation, so these runs do not settle whether that trigger
should change.

Not adopted: a rolling radius table by suspension travel, load read from travel alone, a
hold meant to keep an unloaded wheel turning, and travel sensing to find a spinning wheel.
Travel gives spring force without damper force. A caliper at pressure stops an unloaded
wheel, as the crest run with the map off shows. Wheel speeds already find a spinning
wheel. It seems plausible that load changes rolling radius by little against the example
vehicle file's release thresholds of 12 % and more. That change is unmeasured here.
