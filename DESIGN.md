# Design decision ledger

Decisions are dated and numbered. A reversal gets a new entry, never an edit.

## D1. GPL-3.0-or-later license (2026-10-19)

The library shares its license with [adaflight](https://github.com/Jbsco/adaflight), the
flight controller port in SPARK whose repository conventions this one follows, so that
filters, drivers and board support can move between the two in either direction. A
library with no inherited code could take a permissive license; we chose the copyleft so
that a brake controller derived from this one stays open.

## D2. Scope and non-goals (2026-10-19)

The core computes valve commands for a hydraulic unit with a return pump and two on/off
solenoid valves per wheel (inlet open and outlet closed when de-energized). The core's
inputs are four wheel speed samples, the longitudinal accelerometer, pedal pressure, the
pedal and map switches and supply voltage. The core runs a bounded slip cycle per wheel
and a fault monitor, and it decides the valve relay, pump and warning lamp.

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
two candidates for a later entry here. The first is brake traction at crawl speed on a
twelve-valve unit, which is an electronic differential lock and covers launch. The second
is yaw control on loose surfaces from the board's gyro and a steering angle sensor. The
first downstream vehicle is a part-time four-wheel-drive truck whose owner wants locked
four-wheel drive predictable on loose surfaces at speed, with casual rallycross in view.

Both candidates build pressure without the pedal, which the enable clause of
`Antilock.Controller.Step` forbids. Opening either one splits that claim in two: no
release without the pedal, and a build without it bounded in speed, time, pressure and
duty. It also adds the hazard to `docs/safety-case.md` before any code.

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
- `proof/` is the crate `antilock_proof`, with no source of its own: it provides GNATprove
  and the first board's compiler to `prove.do`.
- `tools/` contains repository tooling: the vehicle generator and the markdown,
  changed-units and proof scope checks.
- `params/` contains the example vehicle file. A vehicle keeps its own file in its own
  repository and names it in `.env.override`.
- `docs/` contains the safety case, hardware notes, parameter reference and board notes.
- Target crates will sit under `targets/<board>/` as they land.

Each crate is an Alire crate with its own manifest.

## D4. Where SPARK applies (2026-10-19)

Every unit in `core/` is SPARK and proves at level 2 with no `pragma Assume` and no
justified suppression. The proof covers absence of run-time errors (Silver) and the
functional contracts of `docs/safety-case.md`:

- valve command follows the phase
- disabled channel is passive
- release pulse is bounded
- release draws on a budget
- release starts only on a slipping wheel
- pump runs with an open outlet
- controller energizes nothing without the pedal, below the speed floor, with the map off,
  outside the supply range, with a sensor down or after a fault

`prove.do` fails on `pragma Assume`. The plant model and its checker are
tested, not proved.

Amended 2026-12-14: D19 adds these contracts of `Antilock.Channel.Step`:

- phase timer counts loop periods since its phase began
- hold is bounded in time unless its wheel re-accelerates
- hold of an enabled channel ends in release or in build
- build enters hold for slip only with a release step left in its budget
- build of an enabled channel goes passive only at `Build_Max_us`
- stored speed, acceleration and slip are those of its new wheel speed
- next phase is `Next_Phase` of its phase, phase timer, budget and wheel speed before that
  step, and of that step's inputs
- release window counts each step, its end refills the release budget, and a release
  step alone draws on that budget

Amended 2026-12-22: D20 adds proved rules for each part of a channel step's result.

Amended 2026-12-23: each package in `core/` that declares a procedure has the aspect
`Always_Terminates`, and GNATprove then proves that its procedures return. A procedure that
never returns meets any postcondition, so without that aspect a contract says nothing of a
step that hangs. GNATprove checks functions for it on its own. The proof bounds no execution
time and no stack use.

`prove.do` fails unless GNATprove reports that proof for each subprogram and reports each unit
as analyzed in full with no assumption. `tools/proof-scope.py` reads that report. It also
reads each token of `core/src` and fails on a pragma, an aspect, an attribute or a unit that
is not listed here. A way out of proof, such as `pragma Assume`, `Annotate`, `Import`, an
exception contract or a call that ends the program, then needs a change of this list:

- pragmas `Assert` and `Loop_Invariant`
- aspects `Pre` and `Post`
- aspects `Pure`, `SPARK_Mode`, `Always_Terminates` and `Ghost`, each without a value
- attributes `First`, `Last`, `Length`, `Max`, `Min`, `Old`, `Range` and `Result`
- `Antilock` and its child units in a `with` clause

The core has no generic, derived type, renaming, separate body, task, access type, exception,
dispatching call or jump, and Ada's reserved words for them fail as well. GNATprove reports
nothing on a generic that no unit instantiates. A definition of an operator fails too, so `=`
in a contract is the equality that Ada defines.

GNATprove takes a variable of a package as set where a subprogram reads it: in `core/` it
proved a division by one that nothing sets. Each package specification therefore has to have
aspect `Pure`, and the gate fails on one without it. A pure package has no variable, and no
statement runs when it starts.

GNATprove checks a default only where code evaluates it. `Antilock.Defaults` in `core/` is
ghost code with one constant for each record type of a specification, and each constant takes
a default of every component. The gate fails on such a type without its constant, and on a
default of a parameter or a discriminant. A package inside a package fails as well, since its
record type could have the name of another one in its file. A unit below `Antilock` that has
its name fails too: where one is visible, `Antilock` in the name of a type means that unit.

GNATprove also takes an input as a value of its type. Where a type has no value, each proof
about such an input passes for no input at all: with a field of an empty range in the
controller's inputs, GNATprove proved a step that opens every outlet. `Antilock.Defaults`
therefore has a constant of each type that a specification declares, and the gate fails on a
type without one. A proved constant shows that its type has a value.

A record type's constant takes each default. A component puts that constant outside SPARK
where neither it nor its type has a default, and a default that is not in its type fails a
proof. A type of a body needs no constant: only SPARK code gives it a value, with a check that
GNATprove proves.

An empty array is a value of an unconstrained array type whatever its components are. The gate
therefore fails on a range written for an array's components: those components need a type of
their own, which has a constant where a specification declares it.

GNATprove takes type sizes from a compiler. `prove.do` proves the core for the first board
(D14): target `arm-eabi` with the runtime `light-cortex-m4f`, from the crate in `proof/`, which
provides that compiler. On it `Long_Integer` has 32 bits, and arithmetic on universal
integers, such as a product of an array's `Length`, takes 64. A desktop gives them 64 and 128
bits, and a proof with those sizes says nothing of an overflow on the board. `prove.do` fails
where GNATprove does not get its sizes from that compiler. Another target or runtime needs a
proof of its own.

The scenarios run on a desktop. `Long_Integer` and `Long_Long_Long_Integer` are wider there
than on the board, so the gate fails on both, and a scenario then runs the core with the
integer types that the board has. The core counts in integers (D5), so floating and fixed
point types, `Duration` among them, and real literals fail as well.

A representation clause fails too. So does text that the script does not read exactly: a
character literal, a bracket code, a string in percent signs, a number with colons, an
exclamation mark, and each character other than printable ASCII and line feed.

Amended 2026-12-24: D21 adds proved durations of a channel over any number of steps.

Amended 2026-12-25: `core/antilock_core.gpr` names the provers of this proof, CVC5 and Z3.
Level 2 also runs Alt-Ergo. It proved no check of this core that both others left
unproved, and GNATprove waited on it for checks that another prover had proved. Six proofs
of the whole core, with and without Alt-Ergo by turns, ran on one desktop beside other
work with three prover processes. They took 680, 655 and 235 s with Alt-Ergo, and 209, 164
and 132 s without it. This amendment changes no step or time limit. A check that needs a
third prover fails `prove.do`.

## D5. Integer units (2026-10-19)

Speeds are millimetres per second, accelerations millimetres per second squared, slip
permille, pressures kilopascals, durations microseconds, each a range type in
`Antilock.Units`. Intermediate products use 64-bit integers. We chose integers over
floating point because linear integer arithmetic proves at level 2 where floating point
needs bounded subtypes and lemmas, and because 1 mm/s resolves finer than any wheel
sensor. A result that saturates (a speed past 120 m/s, an acceleration past 200 m/s², a
duration past 2 000 s) states the exact value and the saturated case in its
postcondition, so the bound is proved rather than hidden.

Slip is reference speed less wheel speed, as a share of that reference in permille. A
wheel at or above the reference has zero slip. Acceleration is a wheel's speed change over
one loop period, per second.

Slip and acceleration round toward zero. A wheel reads a threshold once its exact value
reaches it. A hold recovers at any slip under the recover threshold plus one permille,
since slip in that last permille reads as the threshold.

## D6. Vehicle parameters as a generated package (2026-10-19)

`tools/gen-vehicle.py` reads a vehicle YAML file and writes `Antilock.Vehicle`, a package
with one constant of `Antilock.Parameters.Set`. The generator takes every field's range
and default from the Ada specification, so a range exists once. It refuses a value out of
range, an unknown key, and a set that breaks the conditions of
`Antilock.Parameters.Valid`. The generated package asserts `Valid` again at elaboration.
The core proves for every parameter set that `Valid` admits, so a vehicle file never
changes what is proved. `.env` names the board and the vehicle file for a build;
`.env.override`, untracked, replaces them on one machine.

Amended 2026-12-24: the generator reads the conditions of `Valid` from the Ada
specification too, so each exists once. It refuses a field given twice, and a heading
or map position given twice in one group, since the last one won without a message. It
refuses an integer not in decimal, since PyYAML reads `0300` as 192.

## D7. Control cycle (2026-10-19)

Each wheel runs the cycle of `Antilock.Channel`:

- passive
- hold when the wheel decelerates past the map's threshold or slips past the release
  threshold
- release in pulses of `Release_Pulse_us`, while slip stays past the release threshold
  without the wheel re-accelerating and the budget lasts
- hold again while the wheel re-accelerates
- build once its slip falls to the recover threshold, as one inlet pulse and then short
  ones with pauses, until the wheel decelerates past the threshold again

A hold closes the inlet. A release keeps it closed and opens the outlet, so no pedal
pressure reaches a caliper that empties. A build closes the inlet in its pauses alone, and
a passive phase energizes neither valve.

While its channel is enabled, a release ends in hold whatever ends it, and a build starts
from a hold alone. So a wheel whose slip falls to the recover threshold during a release
has at least one step of hold before its build.

A hold without recovery or release lasts at most `Hold_Max_us` and a build at most
`Build_Max_us`.

Holding through recovery matters on ice, where a released wheel takes a second to spin
back up. A release pulse there spends budget without lowering a pressure that is already
below the road's torque. A build before recovery locks the wheel again.

Thresholds come from one of eleven maps, selected by a twelve-position switch whose
position 12 is off. That is the dial convention of the Bosch Motorsport ABS M5, so a
driver of either system meets the same dial.

Amended 2026-12-13: a hold ends at `Hold_Max_us` only while slip is under the release
threshold. Past that threshold with a spent budget, a hold lasts until the budget
refills (D12).

Amended 2026-12-14: D19 removes that exception. A hold lasts under `Hold_Max_us` plus one
loop period unless its wheel re-accelerates, and a build enters hold for slip only while
the budget has a release step left.

Amended 2026-12-14: `Step` of `Antilock.Channel` states a build's pulses in its
postcondition. A build starts with its inlet open for `Build_Pulse_First_us`. While it
goes on, its inlet closes once a pulse has lasted its own length and opens again after
`Build_Pause_us`, and each pulse after a pause lasts `Build_Pulse_us`. A pulse or pause
lasts its length rounded up to a whole loop period. That duration follows from both
clauses by a count of steps, which D21 proves. `Pulse_Over` in `Antilock.Channel`
states when a pulse or pause has ended.

The scenario checker steps a whole build at loop periods of 5 ms, 1 ms, 3 ms and 4.5 ms
and compares its inlet with these pulses. Each runs with and without pump run-on and
budget left, on a wheel at the reference and at the recover slip. At 3 ms and 4.5 ms no
example length is a whole number of loop periods, and 4.5 ms tells rounding up from
rounding to nearest.

The checker's sweep reads inlet state, pulse length, pulse time and valve command after
each step that ends in build (D19). A change made to the body and its contract together
passes those checks where it differs only at values that no check and no drawn state reads.

Amended 2026-12-22: a build ends by time at its first step where that time has reached
`Build_Max_us`, so its limit is rounded up to a whole loop period.

Amended 2026-12-23: a release pulse that nothing ends sooner lasts `Release_Pulse_us`,
rounded up in the same way. An 8 ms pulse takes 10 ms at a loop period of 5 ms.

## D8. Reference speed (2026-10-19)

The vehicle reference is the fastest wheel, held up by a ramp when every wheel falls
faster than the vehicle does. Over one loop period the ramp subtracts the accelerometer's
measured deceleration, capped at the parameter `Max_Vehicle_Decel`, plus a margin, from
the previous reference. A locked four-wheel-drive train can bring all four wheels down
together, and the ramp keeps slip visible for as long as the budget lasts.

The ramp follows the measurement rather than the parameter, because on ice the vehicle
sheds 0.5 m/s2 while its wheels stop in a tenth of a second. A ramp at the dry-road
parameter would run the reference down to the speed floor within two seconds and end
control with wheels locked. The accelerometer is therefore part of the controller, and a
board without one reports `Sensors_OK` false.

Amended 2026-12-14: `Antilock.Reference.Update` states its value in a postcondition. It
returns the fastest wheel's speed, unless its previous value less `Max_Drop` is higher.
That difference is taken in wide arithmetic. No wheel speed is below zero, so a drop
larger than that previous value leaves the result at the fastest wheel's speed.

Direct checks of the scenario checker read the update at named inputs of wheel speed,
previous value and measured acceleration, and its largest drop against `Max_Vehicle_Decel`
and `Decel_Margin` under the cap and at it. A change made to the update and its
postcondition together passes them where it differs only between those inputs.

## D9. Three-channel layout (2026-10-19)

A hydraulic unit with one rear channel (`Rear_Axle_Combined`) takes the axle's speed
sample as the rear left wheel. The rear left channel drives both rear outputs and the rear
right channel is never stepped. The sensor can then sit at the pinion or driveshaft, and
rear logic is select-low by construction.

## D10. Faults, relay and supply range (2026-10-19)

A fault latches until `Init`: a wheel without edges while the vehicle moves off the pedal
for longer than the grace period, a sensor the board reports failed, or pedal pressure
without the pedal switch. A fault drops the valve relay, which de-energizes every coil
whatever the commands say, and lights the lamp. The supply range only inhibits control
while it lasts, since voltage sags during cranking and recovers. A wheel without edges is
counted only off the pedal, because a wheel the driver keeps locked stops emitting edges
too.

Amended 2026-12-14: this rule reads "the vehicle moves" from D8's reference, at twice the
speed floor or more. That reference follows the fastest wheel, so one spinning wheel
beside a wheel at rest latches this fault on a vehicle that does not move. `ROADMAP.md`
has that open question.

## D11. Pump policy (2026-10-19)

The pump runs while any channel releases, and for `Pump_Run_On_us` after a release, and
only while the controller is enabled. A release without the pump fills the low-pressure
accumulator and the pedal sinks; a pump without a release does nothing but wear.

Amended 2026-12-14: `Step` of `Antilock.Channel` is proved to set a channel's run-on time
to `Pump_Run_On_us` at each step of a release and to lower it by one loop period at each
later step, down to zero. `Init` is proved to leave it at zero. `Step` is also proved to
request the pump while that channel releases or its run-on time is above zero.

After a release's last step the request then lasts `Pump_Run_On_us` less one loop period,
rounded up to a whole loop period. With a run-on time of one loop period or less it ends
with that release. That duration follows from both equalities by a count of steps, which
D21 proves.

The scenario checker counts those steps at named run-on times. Its sweep reads run-on time
and pump request at each step it takes. It starts a release from a full run-on time, and
each other phase from four run-on times. Direct checks read them at other named parameter
values. A change made to the body and its contract together passes those checks where it
differs only at other values.

## D12. Release budget (2026-10-19)

Each channel may release for `Release_Budget_us` within each fixed window of
`Release_Window_us`, and the budget refills at the window's end. Over any sliding interval
of one window's length, release time is therefore at most twice the budget. The bound caps
what a wrong release can take from the driver: a channel that releases on a bad signal
returns the pedal's pressure after the budget, and the window gives it back.

Amended 2026-12-13: a channel does not return the pedal's pressure after its budget while
slip reads past the release threshold. It stays in hold with its inlet closed until the
budget refills, then releases again. The washboard run of D17 has 1.9 s of released
brakes that way, and `ROADMAP.md` has the open question.

Amended 2026-12-14: with D19 a hold on a spent budget ends in under `Hold_Max_us` plus one
loop period unless its wheel re-accelerates. It ends in build, or in release where the
window has refilled.

D19 also states each step's window count, refill and draw as clauses of
`Antilock.Channel.Step`. The bound over a sliding interval follows from those clauses and
from `Init`'s full budget by a count of steps, which D21 proves. D21 also says for which
parameter sets that bound limits nothing.

## D13. Host plant model (2026-10-19)

`tests/` integrates a longitudinal vehicle:

- four wheels on the Burckhardt tire curve (dry asphalt, wet asphalt, snow, ice)
- caliper pressure as a first-order lag toward the master cylinder with its inlet open and
  toward zero with its outlet open
- tooth-edge sensors from wheel angle
- longitudinal acceleration of the body

The scenario checker brakes from 80 km/h on each surface and on a split surface, with the
map on and off. Its limits are on stopping distance ratio, longest wheel lock, valve
behaviour below the speed floor and with the map off, and fault state. These limits are a
regression gate for the cycle and the monitor, not a prediction for a vehicle: the model
has no load transfer, no lateral dynamics and no valve delay.

Amended 2026-12-13: D17 adds load transfer and road profiles to the model.

Amended 2026-12-14: D19 adds an accelerometer gain to the model. Its checker gains a
limit on time without caliper pressure at full pedal.

## D14. First target (2026-10-19)

The first board is the CLRacing F4S, an STM32F405RGT6 flight controller with an MPU-6000
on SPI. The pin plan in `docs/boards/clracing-f4s.md` reassigns its pads to four wheel
speed inputs, ten outputs for coils, pump and relay, two pressure inputs, the map ladder
and the pedal switch. Its target crate is roadmap Phase 1. The plan is taken from the
CLRACINGF4 target map and has to be confirmed against a resource dump of the board before
its first bench run.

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

Amended 2026-12-14: D19 bounds the hold that kept brakes released in this entry's
washboard run. That run now takes 34.7 m with the map on, with 0.17 s of every caliper
under 100 kPa at full pedal. The plant's acceleration sample is as it was.

Amended 2026-12-14: the checker also bounds recovery from below. Past the crest no
wheel's caliper is back at 0.9 of its earlier pressure sooner than 0.35 s after that wheel
turns again. Its shortest such time in this entry's crest run is 0.42 s, at the rear
wheels and within their pulsed build. Each front caliper is back as its build ends at
`Build_Max_us`. Like the limits above, 0.35 s is a regression gate, and no prediction for
a vehicle. `ROADMAP.md` asks whether a build should be faster after a wheel reloads, and
an answer there moves this limit.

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

Amended 2026-12-14: the washboard figures of this entry are from the core before D19.

## D19. Hold bound on a spent release budget (2026-12-14)

Before this entry the core ended a hold at `Hold_Max_us` only while slip read under the
release threshold. Past that threshold with a spent budget, a channel stayed in hold with
its inlet closed until its budget refilled, and then released again. D12 expected the
budget to return pedal pressure there. The washboard run of D17 showed that it did not.

A low accelerometer reading makes that case last for a whole stop. D8's reference ramp
then falls slower than the vehicle, so slip reads past the release threshold on wheels
that do not slip. `Plant.Vehicle` has an `Accel_Gain` that scales that reading. On dry
asphalt from 80 km/h, with 33.8 m for the map off:

| Map | Accelerometer reading | Core before this entry | Core with it |
|---|---|---|---|
| 6 | True | 29.9 m | 29.9 m |
| 6 | Half | 254.7 m in 20 s, and still at 10.5 m/s | 93.0 m |
| 6 | Zero | 316.3 m in 20 s, and still at 14.6 m/s | 104.5 m |
| 1 | Half | 299.6 m in 20 s, and still at 12.8 m/s | 117.3 m |
| 1 | Zero | 347.0 m in 20 s, and still at 16.1 m/s | 120.1 m |
| 11 | Half | 185.6 m in 20 s, and still at 7.6 m/s | 55.4 m |
| 11 | Zero | 258.9 m in 20 s, and still at 11.9 m/s | 85.2 m |

At map 6, before this entry, the two low readings gave 11.1 s and 12.8 s with every
caliper under 100 kPa at full pedal, in stretches of up to 1.5 s and 2.8 s. No fault
latched.

We changed `Antilock.Channel.Step` in two places:

- hold ends at `Hold_Max_us` unless its wheel re-accelerates past the map's threshold,
  whatever slip reads
- build enters hold for slip only while its budget has a release step left

Its postcondition states the second. For the first it gives an upper bound: a hold's
limit is checked once per step, so that hold lasts under `Hold_Max_us` plus one loop
period. More clauses support them. The phase timer counts loop periods since its phase
began. A hold of an enabled channel ends in release or in build.

Clauses for a build's exits are equalities. A build of an enabled channel enters hold when
its wheel decelerates past the threshold, or when slip reads past the release threshold
with a release step left in its budget, and for no other cause. A build that stays out of
hold goes passive at `Build_Max_us` and builds on until then. So a channel with a spent
budget builds until its wheel decelerates past the threshold or `Build_Max_us` ends.

A build that reaches `Build_Max_us` goes passive, and a passive channel enters hold on
slip with no test of its budget. With a spent budget and slip past the release threshold,
that channel is then in hold again, under the same bound.

The postcondition also states a channel's next phase as one function. `Next_Phase` in
`Antilock.Channel` gives that phase from its phase before, enable, acceleration, slip,
phase timer with that step counted, release budget before it, thresholds and parameter
set. `Step` is proved to end in that phase. It is also proved to store the acceleration
and slip that `Antilock.Wheel` gives for its new wheel speed.

So a channel's next phase follows from its phase, phase timer, release budget and stored
wheel speed, and from what `Step` is given. No other field of its state can change it.

`Next_Phase` has the order of a hold's exits at its limit. A hold with a release step
left releases a wheel that slips past the release threshold, where a spent budget would
send it to build. A re-accelerating wheel stays in hold past that limit until its slip
falls to the recover threshold. A hold also lasts while no exit applies, which its upper
bound does not say.

The postcondition states a channel's release window and release budget at every step as
well. Its window counts each step and starts again at `Release_Window_us` with a full
budget. Within a window a release step draws one loop period, and no other step changes
that budget. So within its window a spent budget stays spent whatever phase a step ends
in, and whether its channel is enabled or not. D12's bound over a sliding interval follows
from these clauses and from `Init`'s full budget by a count of steps, which D21 proves.

An earlier form had one clause for each exit of a hold. With them GNATprove reached its
step limit at level 2, on this postcondition and on an assertion of
`Antilock.Controller.Step`. One equality with an expression function proves at level 2.

`Saturating_Add` in `Antilock.Units` and `Max_Drop` in `Antilock.Reference` now state
their values in a postcondition, as D5 says of each result with a saturated case. No
parameter set reaches that case of `Max_Drop`. A ramp of at most 25 m/s² over a loop
period of at most 20 ms is a drop of at most 0.5 m/s, and `Speed` ends at 120 m/s. Before
this entry each was its own definition, and the timer clause above rests on the first.

The scenario checker also steps one channel from a set state. It takes each way out
of a hold of an enabled channel once: build at the recover threshold, release, and build
at the limit. It does the same for a build, and it checks that a hold on a spent budget
lasts until one step before its limit.

A re-accelerating wheel past that limit is stepped on a spent budget, with a release step
left, and with slip between the recover and release thresholds. A passive channel and a
release are each stepped on a spent budget as well. A hold on a spent budget is stepped to
its release window's end, where it has its budget again and a new window starts. One step
earlier that budget is still spent.

Steps within a window are read for their window count and budget. A hold leaves its
budget as it was, a release step draws one loop period, and a build that goes passive on
a spent budget keeps it spent. A release step at its window's end has a full budget. A
channel disabled on a spent budget keeps it spent, and has a full budget at its window's
end.

A sweep then steps a channel from each phase over values of slip, speed change and budget,
with its channel enabled and disabled. A disabled channel is expected to end each step
passive. Those values are each threshold with a value on each side, and both ends of each
range: a standing wheel, a full budget and the largest acceleration of either sign.

A standing wheel is stepped with speed changes of zero and below alone, since its speed
before a step cannot be below zero. A wheel that gains speed is stepped up to the highest
slip that its gain allows. At the example vehicle's loop period that is 998 permille at
the re-acceleration threshold and just under it, 997 just past it, and 900 at the largest
gain.

The sweep repeats those steps for each build state that a channel reaches: closed before a
first build, then open and closed with a first pulse's length and with a later one's. Each
start state has the valve command of its phase, and the pump request of its phase and
run-on time.

A start state's stored slip is that of its start speed, and its stored acceleration is
that of its own speed change. A step before it leaves both at the same reference and speed
change, where its start speed allows such a step. `Step` replaces both before an exit
reads them.

It starts a hold from each loop period up to `Hold_Max_us` and a build from each up to
`Build_Max_us`, and it steps a release on both sides of its pulse length. Each phase is
also stepped from the longest time its timer reads. The sweep compares each phase that
results with the order of exits that D7, D12 and this entry give. It also reads back each
phase timer: zero in a new phase, and one loop period later in a phase that lasts, up to
that timer's limit.

That sweep checks phase, slip, phase timer, budget and window count. It takes each step
at a release window's start, at its last step with one step on each side, and at the
longest window time. Within a window it expects the start budget, less one loop period
where a step ends in release. A step that ends a window has to leave a full budget and a
window count of zero.

It also checks pump run-on time and pump request at each step, against D11's rule. A
release starts from a full run-on time, and each other phase from four run-on times.

After each step that ends in build it checks inlet state, pulse length, pulse time and
valve command against D7's pulses. A build starts at each start run-on time from each whole
loop period before its pulse or pause ends: the pulse times a channel reaches. It also
starts from its length less one loop period, from one microsecond below that, and from the
longest pulse time.

At 5 ms every example length is whole. For a first pulse and a pause there, the length
less one loop period and one microsecond below that sit on each side of the step that ends
it. Each other phase starts from a pulse time equal to its phase time, the one pulse time
it reaches.

The sweep runs at the example vehicle's loop period, and again at 3 ms and 4.51 ms, where
no example pulse length is a whole number of loop periods.

At each of those loop periods it then compares one step from each of two million drawn
states. A fixed sequence, with a seed of its own at each loop period, draws phase, enable,
build state, slip, speed change, budget, window time, phase time, run-on time and pulse
time.

Phase, window and pulse times are whole loop periods. One phase time in four lies anywhere
under the longest time. Each other one is at most one loop period past the times that the
sweep starts its phase from. Run-on time and three budgets in four are full values less
whole loop periods, down to zero, and the other budgets lie from zero to two loop periods.

It also draws a stored slip and a stored acceleration for each start state, apart from
that step's wheel speeds. Half of them lie within two of a threshold or of zero, and half
anywhere in their ranges. The swept states take both from the step itself, so in the sweep
drawn states alone set them apart from it.

Values between thresholds then occur together in one start state, which one list of values
per input does not give. A change made to body and contract together can still pass where
it differs on only a few in a million of those states.

Each of these channel checks steps at a reference of 10 m/s, from wheel speeds up to
11 m/s, with the thresholds of map 6. Each has the example vehicle's hold limit, release
pulse, build limit, release budget, and its first pulse, pause and later pulse of a build.
Those are inputs of `Step` too, and so is the loop period. Sweep and drawn states run at
three loop periods, and at 1 ms whole builds alone run.

A change made to body and contract together passes every channel check where it differs
only at another reference, wheel speed, threshold, loop period or one of those lengths. At
1 ms it also passes them where it differs only on a wheel that changes speed, or on a
budget spent in part. The proof of D20 reads each of those inputs.

The sweep's expected phase is a second statement of the cycle, written in the test from
speed changes per step. So this sweep compares `Next_Phase` with D7, D12 and this entry at
each value it steps. A change made to body and contract together could pass it between two
of those values. A change to the body's next phase, budget or window count alone fails the
proof, for any field or value it reads.

The scenario checker now limits time with every caliper under 100 kPa at full pedal to
0.5 s in each run with the map on. Both low readings are scenarios at map 6, with 0.34 s
and 0.37 s. Each has to show at least `Hold_Max_us` of that time as well, so a run that
never releases every caliper does not meet the limit. Their distance limit of 3.25 times
the locked distance records what this core does, and it is not a target.

Two earlier runs change. Snow takes 140.4 m with a longest lock of 0.55 s, against 140.2 m
and 0.49 s, under its 0.6 s limit. Washboard takes 34.7 m against 36.5 m, and its 1.9 s
with released brakes is now 0.17 s. Each other run of D13 and D17 keeps its distance, lock
time and release steps.

Snow's longer lock comes from this bound. Late in that run both front wheels stand at
0 m/s while their channels build, twice for 0.2 s, and the second time is inside the
longest lock. The earlier core kept such a channel in hold until its budget refilled. D7
says that a build before recovery locks the wheel again. `docs/safety-case.md` lists it as
a hazard under a scenario limit.

The gate runs map 6. Rows for maps 1 and 11 are from the same checker with its map
changed, outside the gate. At those maps each run with a true reading keeps its distance
with this entry, and snow's longest lock rises by 0.05 s. Time with every caliper under
100 kPa stays under 0.45 s, and it is longest at map 11 with a zero reading. At map 1 both
low readings exceed the gate's ratio of 3.25: 117.3 m and 120.1 m are 3.47 and 3.55 times
33.8 m.

A low reading is not solved by this entry. It still gives a dry stop of 55 m to 120 m
against about 30 m, and no fault latches. The reference stays above every wheel, so each
channel spends its budget, builds, and releases again when the window refills.

`ROADMAP.md` has the open question, and these traces give its first candidate a measure.
With a low reading, every wheel reads past the release threshold with none re-accelerating
for 3.9 s to 5.9 s at a time across the three maps. With a true reading the longest such
time is 0.58 s, on washboard at map 6, and at most 0.22 s in any other run.

Amended 2026-12-14: direct checks also step a channel with a release window one
microsecond past a multiple of the loop period. `Parameters.Valid` allows such a window.
Both checks step from a hold on a spent budget. One step before its end a spent budget
stays spent, and its last step refills it. A refill one step early there, made to body and
contract together, would pass each other check at the example vehicle's loop period, whose
window is a whole number of those periods. The proof of D20 reads that window at every
length.

Amended 2026-12-15: `Next_Phase` is a ghost function, and Step's postcondition is its only
use. A call of it from code that is neither ghost nor a contract fails a gate. GNATprove
rejects one in a body under `core/`, which GNAT 14.2.0 of Alire's `gnat_native` 14.2.1
compiles with `-gnata` and rejects without. GNAT rejects one in a spec under `core/` and in
the tests crate. The core project builds with `-gnata`, so `Next_Phase` and the
postcondition that calls it run in every build with that project's switches.

## D20. Proved rules of a channel step (2026-12-22)

A change made to the body of `Antilock.Channel.Step` and to its contract together passes
the proof of that contract. Until this entry the scenario checker alone compared such a
change with this ledger, at the values that its sweep reads (D19). Five such changes that
differ at another reference, threshold or length passed every gate. One example reads
`Pulse_Timeout_us` as a build's limit: the example vehicle sets both to 500 ms.

`Antilock.Channel_Rules` in `core/` states one step a second time, as a rule for each part
of its result:

- wheel speed, slip and acceleration that it stores
- phase that it ends in
- phase timer, release window and release budget
- pump run-on time and pump request
- inlet state, pulse length and pulse time of a build
- both valves

Its rules follow D5, D7, D11, D12 and D19. They read the state before a step, what that
step is given and the state it leaves, and they call no function of the core. Where the
contract compares a quotient, such as slip, with a threshold, a rule compares products of
speeds.

`Check_Step` calls `Step` and is proved to follow each rule for every start state, wheel
speed, context and valid parameter set. The contract of `Step` is all that this proof
knows of it. So a change to body and contract together that breaks a rule at any of those
inputs fails the proof of `Check_Step`. Each step is also proved to return (D4), since
`Check_Step` reads only the state that a step leaves.

That proof also covers thresholds that no map gives. Where a recover slip is at or above
its release slip, a wheel can read both in one hold, and that hold ends in build. `Valid`
excludes such a map.

`Antilock.Channel_Rules.Uniqueness` proves that these rules leave one result for each
input. Two states that follow them from one start state and one input agree in every field
but three. A build's inlet state, pulse length and pulse time are left open after a step
that ends outside a build. `Step`'s contract leaves them open there too, and a build sets
all three at its start. A pause keeps the length of the pulse before it, which no valve
reads.

Both units are ghost code, and no program calls them. We placed them in `core/` because D4
asks that every unit there proves, and `prove.do` then counts them with the rest.

A rule that is wrong in the same way as contract and body still proves. These rules are a
statement of this ledger, and their agreement with its text is a matter of review. They
state one step: `Init`, how long a pulse or a pump request lasts, and D12's bound over a
sliding window are outside them. So is `Antilock.Controller`, which selects each channel's
thresholds and passes its valves on.

The scenario checker keeps its sweep. It runs what the compiler made of `Step`, which no
proof reads. Its third loop period is 4.51 ms, where a threshold is no whole number of
mm/s per loop period, as at most periods that `Valid` allows. The nearest whole speed
change can lie short of a threshold there, so the checker takes the next one up.

## D21. Proved durations of a channel (2026-12-22)

The contract of `Antilock.Channel.Step` states one step. Three durations of this ledger
follow from it by a count of steps:

- pump request after a release lasts `Pump_Run_On_us` less one loop period, rounded up to a
  whole loop period (D11)
- each pulse or pause of a build that goes on lasts its length, rounded up to a whole loop
  period (D7)
- release time is at most twice the budget over any interval of one window's length (D12)

`Antilock.Channel_Durations` in `core/` proves them on runs. A run is a list of states:
its first meets the postcondition of `Init`, and each later one meets that of `Step` from
the state before it. `Channel.Started` and `Channel.Stepped` name these two
postconditions. A run has one step or more, up to `Natural'Last`, which is over 24 days at
the shortest loop period. Each of its steps has its own wheel speed, reference, thresholds
and enable. One parameter set applies to a whole run. A run starts passive, with both
valves at rest and no pump request.

Each duration is a claim on a part of a run, from step `First` to step `Last`:

- pump request: `First` ends in release, and no later step up to `Last` does. Before its
  first release a channel requests no pump
- pulse or pause: `First` starts it, its build goes on up to `Last`, and `Last` is no later
  than the step that turns the inlet. That step starts the next pulse or pause. The inlet
  valve is open in a pulse and closed in a pause, and a build starts with a pulse. `Last`
  can be `First`: each build is one step where `Build_Max_us` is at most one loop period
- release time: `Last` starts less than one window's length after `First` ends. `First` is
  any step, or `Init`

A pulse or a pause has its length from the vehicle file: `Build_Pulse_First_us` for a
build's first pulse, `Build_Pulse_us` for a later one and `Build_Pause_us` for a pause. A
release step is one that ends in the release phase, and it counts as one whole loop period
of release. By the contract of `Step` an outlet is open in that phase alone, and the
contract of `Antilock.Controller.Step` says the same of each open outlet.

The bound on release time covers an interval that starts within a step too. Release time
changes linearly as an interval moves within a step, so it is largest where that interval
starts or ends with a step. One that ends with step `Last` and starts within step K has at
most the release time of steps K to `Last`, which is the claim from step K - 1.

That bound limits nothing where twice `Release_Budget_us` is no less than one window,
rounded up to a whole loop period. `Valid` allows such a parameter set.

A run is of one channel. No contract says that `Antilock.Controller` starts each channel
with `Init`, steps each one that a wheel's valves follow once in each of its own steps,
and runs the pump on such a channel's request while control is permitted. Review of its
body shows that, for a caller that passes one parameter set to `Init` and to each `Step`.

A procedure of this unit that states a duration has no output, so its body can change no
claim. `Make_Run` proves that each list of inputs has a run, made by calls of `Init` and
`Step`.

A claim with a weaker postcondition or a stronger precondition still proves, and no caller
needs more of it. Review compares each claim with D7, D11 and D12.

Three more durations of D7 follow by a count of steps: the longest hold, the longest build
and the longest release pulse. So does a bound of D12, one budget in each window that a
channel counts. This unit proves none of them.

This unit is ghost code that no program calls, as the units of D20 are.
