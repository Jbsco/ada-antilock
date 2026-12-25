--  Anti-lock cycle of one wheel. Passive leaves pedal and caliper
--  connected. Hold closes the inlet when a wheel decelerates past its
--  threshold or slips past the release threshold, and keeps it closed
--  while that wheel re-accelerates. Release opens the outlet in bounded
--  pulses while a wheel slips past the release threshold without
--  re-accelerating and its release budget lasts.
--
--  Build pulses the inlet open again once slip falls to the recover
--  threshold or a hold reaches its limit, a first pulse and then later
--  ones with pauses. A build ends in a hold when that wheel decelerates
--  past its threshold again, or slips past the release threshold with a
--  release step left. Otherwise a build that reaches its own limit ends
--  passive.
with Antilock.Units; use Antilock.Units;
with Antilock.Parameters;
with Antilock.Wheel;

package Antilock.Channel with Pure, SPARK_Mode, Always_Terminates is

   type Phase is (Passive, Hold, Release, Build);

   --  Commands to one wheel's two valves. Both False is the de-energized
   --  state: inlet open, outlet closed, pedal connected to its caliper.
   type Valve_Command is record
      Inlet_Closed : Boolean := False;
      Outlet_Open  : Boolean := False;
   end record;

   Passive_Command : constant Valve_Command := (Inlet_Closed => False, Outlet_Open => False);

   --  What a channel gets from its controller at each step: whether
   --  control is permitted at all, vehicle reference, and the selected
   --  map's thresholds.
   type Context is record
      Enabled    : Boolean := False;
      Reference  : Speed := 0;
      Thresholds : Parameters.Thresholds;
   end record;

   type State is record
      Current        : Phase := Passive;
      Time_In_Phase  : Microseconds := 0;
      Pulse_Elapsed  : Microseconds := 0;
      Wheel_Speed    : Speed := 0;
      Accel          : Acceleration := 0;
      Slip           : Permille := 0;
      Release_Budget : Microseconds := 0;
      Window_Elapsed : Microseconds := 0;
      Build_Open     : Boolean := False;
      Build_Pulse    : Microseconds := 0;
      Pump_Run_On    : Microseconds := 0;
      Command        : Valve_Command := Passive_Command;
      Pump_Request   : Boolean := False;
   end record;

   --  Whether an open pulse of a build, or a pause between two, has ended.
   --  Time counts this step, and Pulse is that open pulse's length.
   function Pulse_Over
     (Open : Boolean; Time : Microseconds; Pulse : Microseconds; P : Parameters.Set) return Boolean
   is (Time >= (if Open then Pulse else P.Build_Pause_us));

   --  Valve command that a phase implies.
   function Command_Of (S : State) return Valve_Command is
     (Inlet_Closed => S.Current in Hold | Release or else (S.Current = Build and then not S.Build_Open),
      Outlet_Open  => S.Current = Release);

   --  Phase after one step from phase From. Time is its phase timer with that
   --  step counted, and Budget its release budget before it.
   function Next_Phase
     (From    : Phase;
      Enabled : Boolean;
      Accel   : Acceleration;
      Slip    : Permille;
      Time    : Microseconds;
      Budget  : Microseconds;
      T       : Parameters.Thresholds;
      P       : Parameters.Set) return Phase
   is (if not Enabled then Passive
       else (case From is
                when Passive =>
                   (if Accel <= -T.Decel_Threshold or else Slip >= T.Slip_Release then Hold else Passive),
                when Hold    =>
                   (if Slip <= T.Slip_Recover then Build
                    elsif Accel >= T.Reaccel_Threshold then Hold
                    elsif Slip >= T.Slip_Release and then Budget >= P.Loop_Period_us then Release
                    elsif Time >= P.Hold_Max_us then Build
                    else Hold),
                when Release =>
                   (if Time >= P.Release_Pulse_us
                      or else Accel >= T.Reaccel_Threshold
                      or else Slip < T.Slip_Release
                      or else Budget < P.Loop_Period_us
                    then Hold
                    else Release),
                when Build   =>
                   (if Accel <= -T.Decel_Threshold
                      or else (Slip >= T.Slip_Release and then Budget >= P.Loop_Period_us)
                    then Hold
                    elsif Time >= P.Build_Max_us then Passive
                    else Build)))
   with Ghost;

   --  Whether S is a state that Init may leave. Init's postcondition is this
   --  function, so that a proof on a channel's steps can start from it.
   function Started (S : State; P : Parameters.Set) return Boolean is
     (S.Current = Passive and then S.Command = Passive_Command
      and then not S.Pump_Request and then S.Pump_Run_On = 0
      and then S.Release_Budget = P.Release_Budget_us)
   with Ghost;

   procedure Init (S : out State; P : Parameters.Set)
     with Post => Started (S, P);

   --  Whether S is a state that one step of Step may leave from Was. Step's
   --  postcondition is this function, so that another unit can name it.
   function Stepped
     (Was : State; S : State; New_Speed : Speed; C : Context; P : Parameters.Set) return Boolean
   is (
            --  Command follows phase, and a passive phase energizes nothing.
            S.Command = Command_Of (S)
            and then (if S.Current = Passive then S.Command = Passive_Command)
            --  A disabled channel is passive.
            and then (if not C.Enabled then S.Current = Passive)
            --  A release pulse is bounded in time.
            and then (if S.Current = Release then S.Time_In_Phase < P.Release_Pulse_us)
            --  A release step draws one loop period from its budget, so no
            --  outlet opens on an exhausted budget.
            and then (if S.Current = Release
                      then Was.Release_Budget >= P.Loop_Period_us
                           and then (S.Release_Budget = Was.Release_Budget - P.Loop_Period_us
                                     or else S.Window_Elapsed = 0))
            --  Release starts only on a wheel slipping past the release threshold.
            and then (if S.Current = Release and then Was.Current /= Release
                      then S.Slip >= C.Thresholds.Slip_Release)
            --  An open outlet requests the pump.
            and then (if S.Current = Release then S.Pump_Request)
            --  Phase timer counts loop periods since its phase began.
            and then S.Time_In_Phase = (if S.Current = Was.Current
                                        then Saturating_Add (Was.Time_In_Phase, P.Loop_Period_us)
                                        else 0)
            --  A hold lasts under Hold_Max_us plus one loop period unless its
            --  wheel re-accelerates.
            and then (if S.Current = Hold
                      then S.Time_In_Phase < P.Hold_Max_us or else S.Accel >= C.Thresholds.Reaccel_Threshold)
            --  A hold of an enabled channel ends in release or in build.
            and then (if C.Enabled and then Was.Current = Hold then S.Current /= Passive)
            --  A build of an enabled channel enters hold when its wheel decelerates
            --  past the threshold, or slips past the release threshold with a release
            --  step left in its budget, and for no other cause.
            and then (if C.Enabled and then Was.Current = Build
                      then (S.Current = Hold)
                           = (S.Accel <= -C.Thresholds.Decel_Threshold
                              or else (S.Slip >= C.Thresholds.Slip_Release
                                       and then Was.Release_Budget >= P.Loop_Period_us)))
            --  A build that stays out of hold goes passive at Build_Max_us and builds
            --  on until then.
            and then (if C.Enabled and then Was.Current = Build and then S.Current /= Hold
                      then S.Current = (if Saturating_Add (Was.Time_In_Phase, P.Loop_Period_us)
                                           >= P.Build_Max_us
                                        then Passive else Build))
            --  Stored speed, acceleration and slip are those of the new wheel speed.
            and then S.Wheel_Speed = New_Speed
            and then S.Accel = Wheel.Acceleration_Of (Was.Wheel_Speed, New_Speed, P.Loop_Period_us)
            and then S.Slip = Wheel.Slip_Of (New_Speed, C.Reference)
            --  Its next phase is Next_Phase of those values, so no other field
            --  decides it.
            and then S.Current = Next_Phase (Was.Current, C.Enabled, S.Accel, S.Slip,
                                             Saturating_Add (Was.Time_In_Phase, P.Loop_Period_us),
                                             Was.Release_Budget, C.Thresholds, P)
            --  Its release window counts each step and starts again at
            --  Release_Window_us with a full budget. Within a window a release
            --  step alone draws on that budget.
            and then S.Window_Elapsed
                     = (if Saturating_Add (Was.Window_Elapsed, P.Loop_Period_us) >= P.Release_Window_us
                        then 0
                        else Saturating_Add (Was.Window_Elapsed, P.Loop_Period_us))
            and then S.Release_Budget
                     = (if Saturating_Add (Was.Window_Elapsed, P.Loop_Period_us) >= P.Release_Window_us
                        then P.Release_Budget_us
                        elsif S.Current = Release then Was.Release_Budget - P.Loop_Period_us
                        else Was.Release_Budget)
            --  Pump run-on is full at each step of a release and falls by one loop
            --  period at each later step, down to zero. A channel's pump is requested
            --  while it releases, and after that until that time is zero.
            and then S.Pump_Run_On = (if S.Current = Release then P.Pump_Run_On_us
                                      elsif Was.Pump_Run_On > P.Loop_Period_us
                                      then Was.Pump_Run_On - P.Loop_Period_us
                                      else 0)
            and then S.Pump_Request = (S.Current = Release or else S.Pump_Run_On > 0)
            --  A build starts with its inlet open for a first pulse.
            and then (if S.Current = Build and then Was.Current /= Build
                      then S.Build_Open
                           and then S.Build_Pulse = P.Build_Pulse_First_us
                           and then S.Pulse_Elapsed = 0)
            --  A build that goes on opens and closes its inlet by turns. A pulse
            --  lasts its own length, a pause lasts Build_Pause_us, each rounded up
            --  to a whole loop period, and each pulse after a pause has
            --  Build_Pulse_us.
            and then (if S.Current = Build and then Was.Current = Build
                      then S.Build_Open
                           = (Was.Build_Open
                              /= Pulse_Over (Was.Build_Open, Saturating_Add (Was.Pulse_Elapsed, P.Loop_Period_us),
                                             Was.Build_Pulse, P))
                           and then S.Build_Pulse
                                    = (if S.Build_Open and then not Was.Build_Open then P.Build_Pulse_us
                                       else Was.Build_Pulse)
                           and then S.Pulse_Elapsed
                                    = (if S.Build_Open /= Was.Build_Open then 0
                                       else Saturating_Add (Was.Pulse_Elapsed, P.Loop_Period_us))))
     with Ghost, Pre => Parameters.Valid (P);

   --  One control step of one wheel at its new speed.
   procedure Step (S : in out State; New_Speed : Speed; C : Context; P : Parameters.Set)
     with Pre  => Parameters.Valid (P),
          Post => Stepped (S'Old, S, New_Speed, C, P);

end Antilock.Channel;
