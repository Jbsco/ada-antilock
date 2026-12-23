package body Antilock.Channel_Rules with SPARK_Mode is

   --------------------
   -- Bound_Quotient --
   --------------------

   procedure Bound_Quotient (N, D : Wide) is
   begin
      pragma Assert (N = (N / D) * D + N rem D);
      pragma Assert (abs (N rem D) < D);
      pragma Assert (if N >= 0 then N rem D >= 0 else N rem D <= 0);
   end Bound_Quotient;

   ----------------------
   -- Compare_Quotient --
   ----------------------

   procedure Compare_Quotient (N, D, K : Wide) is
      Q : constant Wide := N / D;
   begin
      Bound_Quotient (N, D);
      if Q >= K then
         pragma Assert (Q * D >= K * D);
      else
         pragma Assert ((Q + 1) * D <= K * D);
      end if;
      if Q <= -K then
         pragma Assert (Q * D <= -(K * D));
      else
         pragma Assert ((Q - 1) * D >= -(K * D));
      end if;
   end Compare_Quotient;

   ---------------------
   -- Read_Thresholds --
   ---------------------

   procedure Read_Thresholds (Before : Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set) is
      Gain    : constant Wide := (Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000;
      Deficit : constant Wide := (Wide (C.Reference) - Wide (New_Speed)) * 1_000;
   begin
      if New_Speed < C.Reference then
         Compare_Quotient (Deficit, Wide (C.Reference), Wide (C.Thresholds.Slip_Release));
         Compare_Quotient (Deficit, Wide (C.Reference), Wide (C.Thresholds.Slip_Recover) + 1);
      end if;
      Compare_Quotient (Gain, Wide (P.Loop_Period_us), Wide (C.Thresholds.Decel_Threshold));
      Compare_Quotient (Gain, Wide (P.Loop_Period_us), Wide (C.Thresholds.Reaccel_Threshold));
   end Read_Thresholds;

   -----------------------
   -- Read_Acceleration --
   -----------------------

   procedure Read_Acceleration
     (After : Channel.State; Before : Channel.State; New_Speed : Speed; P : Parameters.Set)
   is
      Gain : constant Wide := (Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000;
   begin
      Bound_Quotient (Gain, Wide (P.Loop_Period_us));
      Compare_Quotient (Gain, Wide (P.Loop_Period_us), 200_000);
   end Read_Acceleration;

   ----------------
   -- Check_Step --
   ----------------

   procedure Check_Step (S : in out Channel.State; New_Speed : Speed; C : Channel.Context; P : Parameters.Set) is
      Before : constant Channel.State := S;
   begin
      Channel.Step (S, New_Speed, C, P);
      Read_Thresholds (Before, New_Speed, C, P);
      Read_Acceleration (S, Before, New_Speed, P);
      --  One check for each rule, so a rule that fails has its own line.
      pragma Assert (Speed_Kept (S, New_Speed));
      pragma Assert (Slip_Read (S, New_Speed, C));
      pragma Assert (Accel_Read (S, Before, New_Speed, P));
      pragma Assert (S.Current = Phase_After (Before, New_Speed, C, P));
      pragma Assert (Time_Right (S, Before, New_Speed, C, P));
      pragma Assert (Window_Right (S, Before, P));
      pragma Assert (Budget_Right (S, Before, New_Speed, C, P));
      pragma Assert (Run_On_Right (S, Before, New_Speed, C, P));
      pragma Assert (Request_Right (S, Before, New_Speed, C, P));
      pragma Assert (Pulses_Right (S, Before, New_Speed, C, P));
      pragma Assert (Valves_Right (S, Before, New_Speed, C, P));
   end Check_Step;

end Antilock.Channel_Rules;
