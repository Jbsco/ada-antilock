--  Second statement of one channel step, written from D5, D7, D11, D12 and
--  D19 of DESIGN.md, and a proof that Antilock.Channel.Step follows it for
--  every start state, wheel speed, context and valid parameter set (D20).
--
--  A rule reads the state before a step (Before), what that step is given and
--  the state it leaves (After). It calls no function of the core. Slip and
--  acceleration are compared with their thresholds as products of speeds,
--  with no quotient.
with Antilock.Units; use Antilock.Units;
with Antilock.Parameters;
with Antilock.Channel;
private with Antilock.Wheel;

package Antilock.Channel_Rules with Pure, SPARK_Mode, Ghost, Always_Terminates is
   use type Channel.Phase;

   subtype Wide is Long_Long_Integer;

   -----------------------
   -- What a wheel does --
   -----------------------

   --  D7: it slips past the release threshold. D5: slip is a share of the
   --  reference in permille.
   function Slipping (New_Speed : Speed; C : Channel.Context) return Boolean is
     (New_Speed < C.Reference
      and then (Wide (C.Reference) - Wide (New_Speed)) * 1_000
               >= Wide (C.Thresholds.Slip_Release) * Wide (C.Reference));

   --  D7: its slip, in whole permille, has fallen to the recover threshold.
   function Recovered (New_Speed : Speed; C : Channel.Context) return Boolean is
     (New_Speed >= C.Reference
      or else (Wide (C.Reference) - Wide (New_Speed)) * 1_000
              < (Wide (C.Thresholds.Slip_Recover) + 1) * Wide (C.Reference));

   --  D7: it decelerates past the map's threshold over this loop period.
   function Slowing
     (Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set) return Boolean
   is ((Wide (Before.Wheel_Speed) - Wide (New_Speed)) * 1_000_000
       >= Wide (C.Thresholds.Decel_Threshold) * Wide (P.Loop_Period_us));

   --  D7: it re-accelerates past the map's threshold over this loop period.
   function Regaining
     (Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set) return Boolean
   is ((Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000
       >= Wide (C.Thresholds.Reaccel_Threshold) * Wide (P.Loop_Period_us));

   ----------------------
   -- Times and budget --
   ----------------------

   --  D19: a time with this step counted, up to its timer's limit.
   function Counted (Time : Microseconds; P : Parameters.Set) return Wide is
     (Wide'Min (Wide (Time) + Wide (P.Loop_Period_us), 2_000_000_000));

   --  D12: a release step is left in the budget.
   function Step_Left (Before : Channel.State; P : Parameters.Set) return Boolean is
     (Before.Release_Budget >= P.Loop_Period_us);

   --  D12: the release window ends at this step.
   function Window_Ends (Before : Channel.State; P : Parameters.Set) return Boolean is
     (Counted (Before.Window_Elapsed, P) >= Wide (P.Release_Window_us));

   ---------------------
   -- Phase and pulse --
   ---------------------

   --  D7, D12 and D19: phase that a step ends in.
   function Phase_After
     (Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set) return Channel.Phase
   is (if not C.Enabled then Channel.Passive
       else (case Before.Current is
                when Channel.Passive =>
                   (if Slowing (Before, New_Speed, C, P) or else Slipping (New_Speed, C)
                    then Channel.Hold else Channel.Passive),
                when Channel.Hold    =>
                   (if Recovered (New_Speed, C) then Channel.Build
                    elsif Regaining (Before, New_Speed, C, P) then Channel.Hold
                    elsif Slipping (New_Speed, C) and then Step_Left (Before, P) then Channel.Release
                    elsif Counted (Before.Time_In_Phase, P) >= Wide (P.Hold_Max_us) then Channel.Build
                    else Channel.Hold),
                when Channel.Release =>
                   (if Slipping (New_Speed, C)
                      and then not Regaining (Before, New_Speed, C, P)
                      and then Step_Left (Before, P)
                      and then Counted (Before.Time_In_Phase, P) < Wide (P.Release_Pulse_us)
                    then Channel.Release else Channel.Hold),
                when Channel.Build   =>
                   (if Slowing (Before, New_Speed, C, P)
                      or else (Slipping (New_Speed, C) and then Step_Left (Before, P))
                    then Channel.Hold
                    elsif Counted (Before.Time_In_Phase, P) >= Wide (P.Build_Max_us) then Channel.Passive
                    else Channel.Build)));

   --  D7: a build that goes on turns its inlet at this step, since its pulse
   --  has lasted its own length or its pause Build_Pause_us.
   function Turns (Before : Channel.State; P : Parameters.Set) return Boolean is
     (Counted (Before.Pulse_Elapsed, P)
      >= (if Before.Build_Open then Wide (Before.Build_Pulse) else Wide (P.Build_Pause_us)));

   --  D7: inlet of a build after this step. A build starts with it open.
   function Open_After (Before : Channel.State; P : Parameters.Set) return Boolean is
     (if Before.Current /= Channel.Build then True
      elsif Turns (Before, P) then not Before.Build_Open
      else Before.Build_Open);

   ---------------------------------
   -- Rules for a state it leaves --
   ---------------------------------

   --  Speed that the next step starts from.
   function Speed_Kept (After : Channel.State; New_Speed : Speed) return Boolean is
     (After.Wheel_Speed = New_Speed);

   --  D5: slip is the share of the reference that a wheel lacks, in whole
   --  permille rounded toward zero.
   function Slip_Read (After : Channel.State; New_Speed : Speed; C : Channel.Context) return Boolean is
     (if New_Speed >= C.Reference then After.Slip = 0
      else Wide (After.Slip) * Wide (C.Reference) <= (Wide (C.Reference) - Wide (New_Speed)) * 1_000
           and then (Wide (C.Reference) - Wide (New_Speed)) * 1_000
                    < (Wide (After.Slip) + 1) * Wide (C.Reference));

   --  D5: acceleration is the speed change per second in whole mm/s2, rounded
   --  toward zero, up to 200 m/s2 of either sign.
   function Accel_Read
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; P : Parameters.Set) return Boolean
   is (if (Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000 >= 200_000 * Wide (P.Loop_Period_us)
       then After.Accel = 200_000
       elsif (Wide (Before.Wheel_Speed) - Wide (New_Speed)) * 1_000_000 >= 200_000 * Wide (P.Loop_Period_us)
       then After.Accel = -200_000
       elsif New_Speed >= Before.Wheel_Speed
       then Wide (After.Accel) * Wide (P.Loop_Period_us)
            <= (Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000
            and then (Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000
                     < (Wide (After.Accel) + 1) * Wide (P.Loop_Period_us)
       else -(Wide (After.Accel) * Wide (P.Loop_Period_us))
            <= (Wide (Before.Wheel_Speed) - Wide (New_Speed)) * 1_000_000
            and then (Wide (Before.Wheel_Speed) - Wide (New_Speed)) * 1_000_000
                     < (1 - Wide (After.Accel)) * Wide (P.Loop_Period_us));

   --  D19: phase timer is zero in a new phase, and counts a step in one that
   --  lasts.
   function Time_Right
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (Wide (After.Time_In_Phase)
       = (if Phase_After (Before, New_Speed, C, P) = Before.Current then Counted (Before.Time_In_Phase, P) else 0));

   --  D12, D19: window counts each step and starts again at its end.
   function Window_Right (After : Channel.State; Before : Channel.State; P : Parameters.Set) return Boolean is
     (Wide (After.Window_Elapsed) = (if Window_Ends (Before, P) then 0 else Counted (Before.Window_Elapsed, P)));

   --  D12, D19: budget is full at a window's end. Within a window a release
   --  step draws one loop period and no other step changes it.
   function Budget_Right
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (Wide (After.Release_Budget)
       = (if Window_Ends (Before, P) then Wide (P.Release_Budget_us)
          elsif Phase_After (Before, New_Speed, C, P) = Channel.Release
          then Wide (Before.Release_Budget) - Wide (P.Loop_Period_us)
          else Wide (Before.Release_Budget)));

   --  D11: run-on time is full at each step of a release, and falls by one loop
   --  period at each later step, down to zero.
   function Run_On_Right
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (Wide (After.Pump_Run_On)
       = (if Phase_After (Before, New_Speed, C, P) = Channel.Release then Wide (P.Pump_Run_On_us)
          else Wide'Max (0, Wide (Before.Pump_Run_On) - Wide (P.Loop_Period_us))));

   --  D11: pump is requested by a release, and after it while run-on time is
   --  left.
   function Request_Right
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (After.Pump_Request
       = (Phase_After (Before, New_Speed, C, P) = Channel.Release or else Before.Pump_Run_On > P.Loop_Period_us));

   --  D7: a build starts with its inlet open for a first pulse. While it goes
   --  on, its inlet closes after a pulse and opens after a pause, and each pulse
   --  after a pause has the later length.
   function Pulses_Right
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (if Phase_After (Before, New_Speed, C, P) = Channel.Build
       then After.Build_Open = Open_After (Before, P)
            and then After.Build_Pulse
                     = (if Before.Current /= Channel.Build then P.Build_Pulse_First_us
                        elsif Turns (Before, P) and then not Before.Build_Open then P.Build_Pulse_us
                        else Before.Build_Pulse)
            and then Wide (After.Pulse_Elapsed)
                     = (if Before.Current /= Channel.Build or else Turns (Before, P) then 0
                        else Counted (Before.Pulse_Elapsed, P)));

   --  D7: valves of each phase. Neither is energized in a passive phase. A hold
   --  closes its inlet, a release closes its inlet and opens its outlet, and a
   --  build closes its inlet in a pause alone.
   function Valves_Right
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (After.Command.Inlet_Closed
       = (case Phase_After (Before, New_Speed, C, P) is
             when Channel.Passive                => False,
             when Channel.Hold | Channel.Release => True,
             when Channel.Build                  => not Open_After (Before, P))
       and then After.Command.Outlet_Open = (Phase_After (Before, New_Speed, C, P) = Channel.Release));

   -----------------------
   -- One step's result --
   -----------------------

   --  Whether After follows each rule from Before.
   function Follows
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
      return Boolean
   is (Speed_Kept (After, New_Speed)
       and then Slip_Read (After, New_Speed, C)
       and then Accel_Read (After, Before, New_Speed, P)
       and then After.Current = Phase_After (Before, New_Speed, C, P)
       and then Time_Right (After, Before, New_Speed, C, P)
       and then Window_Right (After, Before, P)
       and then Budget_Right (After, Before, New_Speed, C, P)
       and then Run_On_Right (After, Before, New_Speed, C, P)
       and then Request_Right (After, Before, New_Speed, C, P)
       and then Pulses_Right (After, Before, New_Speed, C, P)
       and then Valves_Right (After, Before, New_Speed, C, P));

   --  One call of Channel.Step, proved to follow each rule.
   procedure Check_Step (S : in out Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
     with Pre  => Parameters.Valid (P),
          Post => Follows (S, S'Old, New_Speed, C, P);

private

   -------------------------
   -- Lemmas on quotients --
   -------------------------

   --  Step's contract states slip and acceleration as quotients rounded toward
   --  zero. These lemmas turn them into the products that each rule compares.

   --  N lies less than one D past its quotient.
   procedure Bound_Quotient (N, D : Wide)
     with Pre  => N in -2**40 .. 2**40 and then D in 1 .. 2**20,
          Post => (if N >= 0
                   then N / D >= 0 and then (N / D) * D <= N and then N < (N / D + 1) * D
                   else N / D <= 0 and then (N / D) * D >= N and then N > (N / D - 1) * D);

   --  A quotient reaches K exactly when N reaches K * D, and so for -K.
   procedure Compare_Quotient (N, D, K : Wide)
     with Pre  => N in -2**40 .. 2**40 and then D in 1 .. 2**20 and then K in 1 .. 2**20,
          Post => (N / D >= K) = (N >= K * D) and then (N / D <= -K) = (N <= -(K * D));

   --  Slip and acceleration of Antilock.Wheel pass each threshold exactly when
   --  the rules say so.
   procedure Read_Thresholds (Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set)
     with Post =>
       Slipping (New_Speed, C) = (Wheel.Slip_Of (New_Speed, C.Reference) >= C.Thresholds.Slip_Release)
       and then Recovered (New_Speed, C) = (Wheel.Slip_Of (New_Speed, C.Reference) <= C.Thresholds.Slip_Recover)
       and then Slowing (Before, New_Speed, C, P)
                = (Wheel.Acceleration_Of (Before.Wheel_Speed, New_Speed, P.Loop_Period_us)
                   <= -C.Thresholds.Decel_Threshold)
       and then Regaining (Before, New_Speed, C, P)
                = (Wheel.Acceleration_Of (Before.Wheel_Speed, New_Speed, P.Loop_Period_us)
                   >= C.Thresholds.Reaccel_Threshold);

   --  Acceleration of Antilock.Wheel is the one that Accel_Read states.
   procedure Read_Acceleration (After : Channel.State; Before : Channel.State; New_Speed : Speed; P : Parameters.Set)
     with Pre  => After.Accel = Wheel.Acceleration_Of (Before.Wheel_Speed, New_Speed, P.Loop_Period_us),
          Post => Accel_Read (After, Before, New_Speed, P);

end Antilock.Channel_Rules;
