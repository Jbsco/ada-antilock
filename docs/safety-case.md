# Safety case

The controller sits between pedal and calipers of a hydraulic unit whose de-energized
state is the plain hydraulic path. Every hazard below ends in the same place: coils off,
pedal connected. This page lists the claims the core proves, evidence for each, the
argument that connects them, its assumptions, and hazards the proof does not reach.

## Claims proved in the core

Every claim is a postcondition in `core/src`, proved by GNATprove at level 2 with no
`pragma Assume` and no justified suppression. `prove.do` re-proves them on every run.

| Claim | Contract | Argument |
|---|---|---|
| A valve command follows its channel's phase, and a passive phase energizes nothing | `Antilock.Channel.Step`, `S.Command = Command_Of (S)` | Command is computed from the phase at the end of every step, by the one expression function the contract names |
| A disabled channel is passive | `Antilock.Channel.Step`, `(if not C.Enabled then S.Current = Passive)` | A step without `Enabled` enters the passive phase before computing its command |
| A release pulse is bounded in time | `Antilock.Channel.Step`, `(if S.Current = Release then S.Time_In_Phase < P.Release_Pulse_us)` | Phase timer advances before the transition check, and that check leaves the release phase at the pulse length |
| No outlet opens on an exhausted budget, and every release step spends one loop period of it | `Antilock.Channel.Step`, budget clause | Release is entered and kept only with at least one period of budget left, and that period is subtracted after the transition |
| Release starts only on a wheel slipping past the map's release threshold | `Antilock.Channel.Step`, slip clause | Release is entered only from hold, under the slip condition, on slip computed in that same step |
| Pump is requested whenever an outlet is open | `Antilock.Channel.Step`, `(if S.Current = Release then S.Pump_Request)` | Its request is the release phase or the run-on timer |
| A fault latches, drops the relay and lights the lamp | `Antilock.Controller.Step`, fault clauses | Fault field is written only while it is `None`, and relay and lamp are computed from it |
| Without the relay nothing is energized and the pump is off | `Antilock.Controller.Step`, `(if not O.Valve_Relay then All_Passive (O) and then not O.Pump)` | Every valve output and the pump are gated by the relay |
| No intervention without the pedal, below the speed floor, with the map off, outside the supply range, or with a sensor down | `Antilock.Controller.Step`, enable clause | Enable condition contains all five terms, and a channel stepped without it is passive |
| Pump runs whenever an outlet is open | `Antilock.Controller.Step`, `(for all W => (if O.Valves (W).Outlet_Open then O.Pump))` | An open outlet implies the relay, an enabled release phase, and that channel's pump request |
| An open outlet belongs to a channel in its release phase within the pulse bound | `Antilock.Controller.Step`, last clause | Every output is the command of its source channel, and that channel's own contract bounds the phase |
| Every arithmetic result is in range, with each saturation stated as a case of its postcondition | `Antilock.Wheel`, `Antilock.Reference`, `Antilock.Units.Saturating_Add` | Silver proof of the core, with exact value and saturated case both in the contract (D5) |

## Assumptions

The argument is valid under these conditions, which the target crate and installation have
to provide:

- Hydraulic unit has two on/off valves per wheel, inlet normally open and outlet normally
  closed, and a return pump. A de-energized unit passes pedal pressure to every caliper
  and lets it back out.
- Valve relay feeds every coil, and the board drops it on any fault the core reports and
  on loss of the core's heartbeat (the supervisor of roadmap Phase 2).
- Board calls `Step` once per `Loop_Period_us`, with samples whose period and age are
  measured in microseconds by a timer capture, and reports `Sensors_OK` false when the
  accelerometer or any sensor supply fails.
- Accelerometer measures the vehicle's longitudinal deceleration, which the reference ramp
  follows (D8).
- Pedal switch and pressure sensor are independent, so one failure cannot both report a
  pedal and a pressure.
- Vehicle file passed `tools/gen-vehicle.py`, so its parameter set is `Valid`.

## Hazards and their mitigations

| Hazard | Mitigation | Where |
|---|---|---|
| Unintended release: an outlet opens on a wheel that is not slipping | Slip clause of the channel contract, with the selected map's release threshold | Proved |
| Runaway release: an outlet stays open and the caliper empties | Pulse bound and budget: at most twice the budget of release in any window (D12) | Proved |
| Release after a fault or a sensor loss | Fault latch, relay and enable clause | Proved |
| Intervention at standstill or without the pedal | Speed floor and pedal clause of the enable condition | Proved |
| A locked part-time four-wheel-drive train brings every wheel down together | Reference ramp from the accelerometer (D8) | Proved for the ramp, whose margins are a calibration |
| Software stops running with coils energized | Heartbeat supervisor drops the relay, and the de-energized unit is the plain path | Roadmap Phase 2, outside the core |
| A coil driver fails on | Relay opens the common supply, and a stuck outlet then closes | Hardware, outside the core |
| An outlet valve sticks open mechanically | None in software: the unit's own health, bench-tested before installation | Roadmap Phase 2 |
| Accelerometer reads too low while the vehicle decelerates hard | The reference ramp slows and slip reads high. The budget bounds outlet-open time alone: each channel stays in hold between pulses, and pressure stays low until the reference comes down at the ramp's margin (D17). A plausibility check against the wheels is open | Open, roadmap Phase 2 |
| Pedal switch fails on | No release without pressure past the threshold as well | Proved (pedal clause) |
| Pressure sensor fails high | A pressure without the switch latches `Pedal_Mismatch` after the grace period | Proved |
| Pump does not run while releasing | Pump clause. A pump failure is a bench and monitoring matter | Proved for the command, with the motor outside the core |
| Traction, pedal-sourced: a closed inlet keeps pedal pressure from a wheel with grip while the driver brakes to stop | A bound on that hold in speed, pedal pressure and time, with every inlet open past it | Open, roadmap Phase 7 |
| Traction, pump-sourced: pressure builds on a wheel without the pedal | A build bounded in speed, time, pressure and duty, and no release without the pedal (D2) | Open, roadmap Phase 7 |
| Traction: one wheel spins while the driver brakes, the reference follows it, and an outlet opens on a wheel with grip | A vehicle speed that a spinning wheel does not raise | Open, roadmap Phase 7 |

## What the proof does not reach

- Board drivers, timer capture, ADC scaling and coil drive are Ada or hardware, tested on
  the bench.
- Scenario gate is a regression check of the cycle on a simple plant, not a prediction of
  a vehicle's stopping distance.
- Thresholds and timings of a vehicle file are a calibration, obtained on the vehicle with
  the map switch off position in reach.
