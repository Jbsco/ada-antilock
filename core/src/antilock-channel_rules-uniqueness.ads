--  Rules of the parent unit leave one result for each input. Two states that
--  follow them from the same start state, wheel speed, context and parameter
--  set agree in every field, but for a build's inlet, pulse length and pulse
--  time after a step that ends outside a build. No rule reads those there.
package Antilock.Channel_Rules.Uniqueness with Pure, SPARK_Mode, Ghost, Always_Terminates is
   use type Channel.Valve_Command;

   procedure Check_Unique
     (A         : Channel.State;
      B         : Channel.State;
      Before    : Channel.State;
      New_Speed : Speed;
      C         : Channel.Context;
      P         : Parameters.Set)
     with Pre  => Follows (A, Before, New_Speed, C, P) and then Follows (B, Before, New_Speed, C, P),
          Post =>
            A.Current = B.Current
            and then A.Time_In_Phase = B.Time_In_Phase
            and then A.Wheel_Speed = B.Wheel_Speed
            and then A.Accel = B.Accel
            and then A.Slip = B.Slip
            and then A.Release_Budget = B.Release_Budget
            and then A.Window_Elapsed = B.Window_Elapsed
            and then A.Pump_Run_On = B.Pump_Run_On
            and then A.Pump_Request = B.Pump_Request
            and then A.Command = B.Command
            and then (if A.Current = Channel.Build
                      then A.Build_Open = B.Build_Open
                           and then A.Build_Pulse = B.Build_Pulse
                           and then A.Pulse_Elapsed = B.Pulse_Elapsed);

end Antilock.Channel_Rules.Uniqueness;
