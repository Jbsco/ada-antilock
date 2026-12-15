# Roadmap

Mission: an anti-lock brake controller in SPARK and Ada that any vehicle configures from a
vehicle file and runs on a flight controller board. It is proved where proof buys
assurance that tests cannot: no release without a slipping wheel, no release past its
budget, no coil energized when the controller has no business touching the brakes.

A phase is complete when its units prove with no assume, the scenario gate passes, and the
gates on `main` are green.

## Phases

- Phase 0, complete 2026-10-19. Foundation. Core crate proved, plant model and scenario
  gate, vehicle generator, gates, CI, design ledger, safety case and hardware notes.
- Phase 1, open. Target crate for the CLRacing F4S, with the Cortex-M4 runtime and
  `flash.do` over DFU. Inputs: timer capture for four wheel sensors, ADC for pressure
  sensors, map ladder and supply, and the MPU-6000 longitudinal axis over SPI. Outputs:
  coils, pump and relay, UART telemetry, and trace logging to board flash.
- Phase 2, open. Bench and hardware in the loop: a hydraulic unit on a rig with a master
  cylinder, pressure sensors and calipers, which measures the valve and pump response the
  plant model assumes. Also the plant model driving the board over UART, the coil driver
  board, and the supervisor microcontroller that keeps the valve relay on while it gets a
  heartbeat.
- Phase 3, open. Vehicle commissioning. Rear-axle-only mode first, which contains any
  failure to the rear axle, then the fronts; a gravel-lot protocol with the map switch
  off position in reach; every stop logged.
- Phase 4, open. Brake force distribution. Rear-axle pressure hold on rear over-slip, so
  the proportioning valve can go, and a servo on a bias adjuster from one output.
- Phase 5, open. Telemetry. Wheel speeds, pressures, phases and faults as CAN frames for
  a dash, and a trace tool that plots the CSV traces of the checker and the board alike.
- Phase 6, open. Calibration. Maps per surface from logged stops, and a map editor that
  writes the vehicle file.
- Phase 7, open. Brake traction at crawl speed, in scope since D2's amendment of
  2026-12-13. Brake pressure on one spinning driven wheel lets the differential hand that
  wheel's brake torque to the wheel with grip: an electronic differential lock for a
  locked part-time four-wheel-drive train. Both forms need a speed ceiling and a spin
  threshold against the slowest wheel, and each form's claims and hazards come before its
  code. Engine torque stays with the engine controller, which takes the wheel speeds from
  the Phase 5 frames.
  - Pedal-sourced form, on the eight-valve unit of D2. The driver presses the pedal, and
    inlets close on wheels with grip, so pedal pressure reaches a spinning wheel alone.
    Needs no new output and no pump draw. It closes an inlet on a wheel that is not
    slipping, with the vehicle below the speed floor, so it needs a bound on that hold in
    speed, pedal pressure and time.
  - Pump-sourced form, on a stability unit with a changeover valve and an intake valve per
    circuit beside the per-wheel valves (twelve in the MK60, `docs/hardware.md`). The pump
    builds pressure with the pedal untouched. Needs four more coil outputs, a
    circuit-level valve state beside the per-wheel channel, pump and brake duty budgets,
    pedal priority, and a master cylinder the pump can draw through, which the Phase 2 rig
    measures.
  - Launch is the pump-sourced function with the reference taken from the accelerometer,
    since every wheel can spin at once.
  - Vehicle speed. Both forms need one that a spinning wheel does not raise, since the
    reference of D8 follows the fastest wheel.
- Phase 8, candidate. Yaw control on loose surfaces. It takes a target yaw rate from a
  steering angle sensor and vehicle speed, and a measured rate from the board's gyro. It
  builds pressure on a single wheel against the error, with thresholds wide enough for the
  driver's own slides and an off position on the switch. Opening this phase amends D2.
  - Claims bound the build in time, pressure, speed window and yaw error before any
    vehicle test, since a wrong build at speed in a corner is a worse failure than a wrong
    release.
  - Needs the pump-sourced circuit state of Phase 7, a steering angle sensor and a rigid
    mount for the board.

## Open questions

- Whether the F4S pads have enough outputs for a four-channel unit with a pump and a
  relay without giving up the SWD pins (`docs/boards/clracing-f4s.md`).
- Whether the loop period should follow the wheel edges at low speed instead of the
  fixed 5 ms, where a 48-tooth ring on a large tire gives an edge every 9 ms at 20 km/h.
- How the controller should behave in a locked part-time four-wheel-drive train beyond
  the reference ramp of D8; no published motorsport calibration covers it. A drive-train
  state input is a candidate (D18), after a plant scenario with a coupled train.
- Whether a handbrake switch input should set the rear channels passive, so a deliberate
  rear lock with the pedal applied does not spend the release budget on a caliper the
  handbrake clamps.
- Whether `teeth` should be per axle, since a ring inside a live axle tube is far smaller
  than one on a front hub and the sensor's pitch guideline caps the count by diameter.
- Whether a build should be faster after a wheel reloads. Past the crest of D17 the build
  returns pressure to 6011 kPa in 0.5 s, and the stop is about 1.2 m longer than with the
  map off. Wheel re-acceleration marks a reload, so a rule from wheel speed alone comes
  first.
- Whether the deceleration trigger of D7 should act where the brakes cannot lock a wheel,
  or where load swings. With pitch transfer on dry asphalt it puts a front channel in hold
  at 1.9 % slip (D17), and on washboard the stop is about 3.4 m longer with the map on.
  D18 has the runs without that trigger.
- What should find a reference that no wheel supports. D19 bounds a hold whose wheel does
  not re-accelerate, and an accelerometer that reads low still gives a dry stop of 55 m to
  120 m against about 30 m, with no fault. One candidate is a fault when every wheel reads
  past the release threshold for a set time with none re-accelerating. Another is a check
  of the accelerometer against wheel deceleration while the cycle is passive, which needs
  bench tolerances.
- What the cycle should do with the pedal applied while a wheel spins. D8's reference
  follows the fastest wheel, so wheels with grip read slip against it. A probe outside the
  gate ran the controller with fixed wheel speeds, one at 4.0 m/s beside three at 0.5 m/s.
  A wheel with grip cycled through hold, release and D19's build pulses for as long as
  that spin lasted. Phase 7's vehicle speed would remove this if the cycle takes it.
- How long that cycle should last after a spin ends. In that probe the reference took
  12.5 s to fall under the speed floor at its ramp's 0.2 m/s², and a wheel with grip kept
  cycling for that time.
- Whether a wheel at rest beside a spinning one should latch `Sensor_Dropout`. D10 counts
  a wheel without edges off the pedal while the reference is at twice the speed floor or
  more. In that probe one wheel at 3.1 m/s beside a wheel at rest latched the fault after
  its grace time of 1.0 s, and anti-lock is then off until `Init`. At 2.9 m/s no fault
  latched.
- How the plant model should give the controller its acceleration below about 2 m/s.
  Vehicle deceleration alternates from one integration step to the next there, and the one
  sample that the checker takes reads low (D17). A mean over the control period removes
  that in a probe, and a stable wheel step would remove its cause.
- Whether a load estimate per wheel should be an optional core input (D18). It waits for
  a source that sees one wheel's load, which a body accelerometer does not. A hold in
  place of a deep release on an unloaded wheel waits for it too.
- What bounds a pump-sourced build of Phase 7. A coil-on budget for changeover and intake
  coils joins its duty budgets as a claim (D18). In pressure, a bound by measurement needs
  an input per wheel circuit, where the first board plans two. A bound by time needs the
  valve response that the Phase 2 rig measures.
- What bounds the pedal-sourced hold of Phase 7 in speed, pedal pressure and time, and
  which vehicle speed both forms use while a wheel spins.
- Which board drives the pump-sourced form of Phase 7. Its four more coil outputs do not
  fit the first board, whose pads leave no spare output (`docs/boards/clracing-f4s.md`). A
  second board or an output expander would take them.
- Whether a low-speed turn assist joins the Phase 8 family: one inside rear build under a
  speed ceiling, with steering angle past a threshold. It is last in order.
