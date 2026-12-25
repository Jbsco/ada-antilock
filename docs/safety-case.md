# Safety case

The controller sits between pedal and calipers of a hydraulic unit whose de-energized
state is the plain hydraulic path. A latched fault ends in that state: coils off, pedal
connected. This page lists the claims the core proves, evidence for each, the argument
that connects them, its assumptions, and hazards the proof does not reach. Not every
hazard below latches a fault.

## Claims proved in the core

Each claim is a postcondition in `core/src`, an aspect given in its row, or a proof that
no run-time check fails. GNATprove proves them at level 2 with no `pragma Assume` and no
justified suppression. `prove.do` re-proves them on every run.

The postcondition of `Antilock.Channel.Step` is the function `Stepped`, where `Was` is the
state before that step.

| Claim | Contract | Argument |
|---|---|---|
| A valve command follows its channel's phase, and a passive phase energizes nothing | `Antilock.Channel.Step`, `S.Command = Command_Of (S)` | Command is computed from the phase at the end of every step, by the one expression function the contract names |
| A disabled channel is passive | `Antilock.Channel.Step`, `(if not C.Enabled then S.Current = Passive)` | A step without `Enabled` enters the passive phase before computing its command |
| A release pulse is bounded in time | `Antilock.Channel.Step`, `(if S.Current = Release then S.Time_In_Phase < P.Release_Pulse_us)` | Phase timer advances before the transition check, and that check leaves the release phase at the pulse length |
| No outlet opens on an exhausted budget, and a release step spends one loop period of it unless its window starts again at that step | `Antilock.Channel.Step`, budget clause | Release is entered and kept only with at least one period of budget left, and that period is subtracted after the transition |
| The phase timer counts loop periods since its phase began | `Antilock.Channel.Step`, timer clause | Timer advances once at the start of every step, and each change of phase clears it |
| A build opens its inlet for a first pulse, then, while that build goes on, closes it for each pause and opens it for each later pulse | `Antilock.Channel.Step`, two build pulse clauses and `Pulse_Over` | Entry to build sets an open first pulse. Each later step of a build counts its pulse timer and turns the inlet once that timer reaches the length of its pulse or pause. Each pulse and pause then lasts its set length rounded up to a whole loop period (D21) |
| A hold is bounded in time unless its wheel re-accelerates | `Antilock.Channel.Step`, `(if S.Current = Hold then S.Time_In_Phase < P.Hold_Max_us or else S.Accel >= C.Thresholds.Reaccel_Threshold)` | Hold ends at `Hold_Max_us`, in release or in build, unless its wheel re-accelerates. That check runs once per step, after those for recovery, re-acceleration and release, so a hold lasts under `Hold_Max_us` plus one loop period |
| A hold of an enabled channel ends in release or in build | `Antilock.Channel.Step`, `(if C.Enabled and then Was.Current = Hold then S.Current /= Passive)` | Hold has no transition to passive while its channel is enabled. With the budget clause, a hold on a spent budget ends in build |
| A build of an enabled channel enters hold on wheel deceleration past the threshold, or on slip past the release threshold with a release step left in the budget, and for no other cause | `Antilock.Channel.Step`, build clause, an equality | Build tests those two conditions first in every step, on deceleration and slip computed in that step and on the budget left before it |
| A build that stays out of hold goes passive at `Build_Max_us` and builds on until then | `Antilock.Channel.Step`, build exit clause, an equality | Build has one transition to passive while its channel is enabled, at its time limit |
| A channel's next phase is one function of its phase, enable, acceleration, slip, phase timer, release budget, thresholds and parameters | `Antilock.Channel.Step`, `S.Current = Next_Phase (...)`, an equality | Body takes its exits in the order of `Next_Phase`, and the proof compares both for every input. No other field of a channel's state decides its next phase (D19) |
| A release window counts each step and starts again at `Release_Window_us` with a full budget, and within a window a release step alone draws on that budget | `Antilock.Channel.Step`, `S.Window_Elapsed = ...` and `S.Release_Budget = ...`, two equalities | Body counts its window before a phase's exits, draws after them and refills last. No exit of a phase writes either field |
| A channel stores the acceleration and slip of its new wheel speed | `Antilock.Channel.Step`, `S.Accel = Wheel.Acceleration_Of (...)` and `S.Slip = Wheel.Slip_Of (...)` | Both are computed first in every step, from stored speed, new speed and reference |
| One channel step follows each rule of `Antilock.Channel_Rules`: stored speed, slip and acceleration, phase, timers, budget, pump, build pulses and valves | `Antilock.Channel_Rules.Check_Step`, `Follows (...)`, and `Antilock.Channel_Rules.Uniqueness.Check_Unique` | Rules are written from the design ledger and call no function of the core. Proof takes the contract of `Step` and compares it with them for every input, and they leave one result for each (D20) |
| Every step returns | `Always_Terminates` on each package in `core/` that declares a procedure | Core has no recursion and no loop without a bound. The proof bounds no execution time (D4) |
| Pump request after a release, each build pulse and pause, and release time over a sliding window last what D11, D7 and D12 give | `Antilock.Channel_Durations`, postconditions of `Check_Start`, `Check_Request_Length`, `Check_No_Request`, `Check_Pulse_Length` and `Check_Release_Bound` | Each is a claim on a run of one channel: a list of states that starts from the contract of `Init`, where each later state is one step from the last by the contract of `Step`. It starts passive, with both valves at rest and no pump request. A loop invariant counts steps. `Make_Run` proves that each list of inputs has a run (D21) |
| Release starts only on a wheel slipping past the map's release threshold | `Antilock.Channel.Step`, slip clause | Release is entered only from hold, under the slip condition, on slip computed in that same step |
| Pump is requested whenever an outlet is open | `Antilock.Channel.Step`, `(if S.Current = Release then S.Pump_Request)` | Its request is the release phase or the run-on timer |
| Pump request after a release lasts until its run-on time has counted down to zero, and no longer | `Antilock.Channel.Step`, `S.Pump_Run_On = (...)` and `S.Pump_Request = (...)`, both equalities | Run-on time is set at each step of a release and lowered by one loop period at each later step, down to zero. The request is the release phase or a run-on time above zero. After a release's last step it lasts `Pump_Run_On_us` less one loop period, rounded up to a whole loop period, and for a run-on time of one loop period or less it ends with that release (D21) |
| A fault latches, drops the relay and lights the lamp | `Antilock.Controller.Step`, fault clauses | Fault field is written only while it is `None`, and relay and lamp are computed from it |
| Without the relay nothing is energized and the pump is off | `Antilock.Controller.Step`, `(if not O.Valve_Relay then All_Passive (O) and then not O.Pump)` | Every valve output and the pump are gated by the relay |
| No intervention without the pedal, below the speed floor, with the map off, outside the supply range, or with a sensor down | `Antilock.Controller.Step`, enable clause | Enable condition contains all five terms, and a channel stepped without it is passive |
| Pump runs whenever an outlet is open | `Antilock.Controller.Step`, `(for all W => (if O.Valves (W).Outlet_Open then O.Pump))` | An open outlet implies the relay, an enabled release phase, and that channel's pump request |
| An open outlet belongs to a channel in its release phase within the pulse bound | `Antilock.Controller.Step`, last clause | Every output is the command of its source channel, and that channel's own contract bounds the phase |
| Every arithmetic result is in range, with each saturation at a type's upper bound stated as a case of its postcondition | `Antilock.Wheel`, `Antilock.Reference.Max_Drop`, `Antilock.Units.Saturating_Add` | Silver proof of the core, with exact value and saturated case both in the contract (D5) |
| A reference update returns the fastest wheel's speed, unless its previous value less its largest drop is higher | `Antilock.Reference.Update`, postcondition, an equality in wide arithmetic | Body subtracts at most its previous value, then takes the fastest wheel's speed where that is higher. No wheel speed is below zero, so neither is the result |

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
- Board passes one parameter set to `Init` and to each `Step` of a controller. Proved durations
  are of steps with one set (D21).
- Caller of `core/` is outside SPARK. It gives each input a value of its type, with every
  component set. GNATprove assumes that of a caller that it does not analyze.
- Target has enough stack for each call into `core/`. The proof bounds no stack use (D4).
- Target is `arm-eabi` with the runtime `light-cortex-m4f` of `gnat_arm_elf` 16.1.0, as
  `prove.do` selects them. GNATprove takes type sizes from that compiler (D4), and another
  target or runtime needs a proof of its own.
- GNATprove proves nothing false, and GNAT compiles the core to what its source says. Neither
  tool is qualified for this project.

## Hazards and their mitigations

| Hazard | Mitigation | Where |
|---|---|---|
| Unintended release: an outlet opens on a wheel that is not slipping | Slip clause of the channel contract, with the selected map's release threshold | Proved |
| Runaway release: an outlet stays open | Pulse bound and budget: at most twice the budget of release in any window (D12) | Proved: pulse bound, window count, refill and a release step's draw for each step of a channel, and the bound over a sliding window for a channel's run from `Init` on (D21). It limits nothing where twice the budget reaches one window, rounded up to a whole loop period. Review shows that the controller's channels are such runs |
| A caliper stays empty after its budget is spent | Hold bound: a hold ends in under `Hold_Max_us` plus one loop period unless its wheel re-accelerates, and it ends in build while the budget is spent (D19). One budget can empty a caliper, and the scenario gate limits time with every caliper under 100 kPa at full pedal to 0.5 s | Proved for the hold and its exit, with pressure a scenario limit. No fault latches |
| Pressure builds on a wheel that is still locked, after its budget is spent | None in the cycle. The hold bound ends that hold in build (D19), and a build before recovery can lock the wheel again (D7). The scenario gate limits one wheel lock to 0.6 s on snow, where its longest is 0.55 s | Scenario limit, not proved. No fault latches |
| Release after a fault or a sensor loss | Fault latch, relay and enable clause | Proved |
| Intervention at standstill or without the pedal | Speed floor and pedal clause of the enable condition | Proved |
| A locked part-time four-wheel-drive train brings every wheel down together | Reference ramp from the accelerometer (D8) | Proved for the ramp, whose margins are a calibration |
| Software stops running with coils energized | Heartbeat supervisor drops the relay, and the de-energized unit is the plain path | Roadmap Phase 2, outside the core |
| A coil driver fails on | Relay opens the common supply, and a stuck outlet then closes | Hardware, outside the core |
| An outlet valve sticks open mechanically | None in software: the unit's own health, bench-tested before installation | Roadmap Phase 2 |
| Accelerometer reads too low while the vehicle decelerates hard | The reference ramp slows, and slip reads high on wheels that do not slip. D19's hold bound returns pressure between budgets, and a dry stop on the plant still takes 55 m to 120 m against about 30 m. No fault latches. A check of the reference against wheel speeds is open | Open, `ROADMAP.md` open questions |
| Pedal switch fails on | No release without pressure past the threshold as well | Proved (pedal clause) |
| Pressure sensor fails high | A pressure without the switch latches `Pedal_Mismatch` after the grace period | Proved |
| Pump does not run while releasing | Pump clause. A pump failure is a bench and monitoring matter | Proved for the command, with the motor outside the core |
| Traction, pedal-sourced: a closed inlet keeps pedal pressure from a wheel with grip while the driver brakes to stop | A bound on that hold in speed, pedal pressure and time, with every inlet open past it | Open, roadmap Phase 7 |
| Traction, pump-sourced: pressure builds on a wheel without the pedal | A build bounded in speed, time, pressure and duty, and no release without the pedal (D2) | Open, roadmap Phase 7 |
| One wheel spins with the pedal applied, or spun in the seconds before, and an outlet opens on a wheel with grip | None today. The reference follows the fastest wheel and falls at its ramp's rate, so wheels with grip read slip and release within their budget. The hold bound returns pressure in build pulses (D19). A vehicle speed that a spinning wheel does not raise is open | Open, roadmap Phase 7 and `ROADMAP.md` open questions |
| A wheel at rest beside a wheel spinning at twice the speed floor or more, off the pedal, latches `Sensor_Dropout` on a vehicle that does not move | None today. The unit goes to its plain hydraulic path with the lamp on, and anti-lock is off until `Init`. A dropout rule that tells a wheel at rest from a failed sensor is open | Open, `ROADMAP.md` open questions |

## What the proof does not reach

- Board drivers, timer capture, ADC scaling and coil drive are Ada or hardware, tested on
  the bench.
- Scenario gate is a regression check of the cycle on a simple plant, not a prediction of
  a vehicle's stopping distance.
- Thresholds and timings of a vehicle file are a calibration, obtained on the vehicle with
  the map switch off position in reach.
- `Next_Phase` and the rules of `Antilock.Channel_Rules` are two statements of the cycle,
  and the proof compares the body of `Antilock.Channel.Step` with both. Whether they say
  what D7, D12 and D19 say is a matter of review. The scenario checker's sweep compares
  compiled steps with a third statement of those entries, over slip, speed change, budget
  and window time values at their thresholds and range ends, enabled and disabled, and from
  drawn states (D19).
- Durations that the core proves count steps of `Loop_Period_us` each (D21). Whether the
  board calls `Step` that often is an assumption above.
- Those durations are proved for a run of `Antilock.Channel`. No contract says that
  `Antilock.Controller` starts each channel with `Init`, steps each one that a wheel's valves
  follow once in each of its own steps, and runs the pump on such a channel's request while
  control is permitted. Review of its body shows that.
