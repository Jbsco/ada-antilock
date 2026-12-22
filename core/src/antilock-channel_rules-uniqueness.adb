package body Antilock.Channel_Rules.Uniqueness with SPARK_Mode is

   ------------------
   -- One_Quotient --
   ------------------

   --  One whole number of divisors D alone fits in N with less than D left.
   procedure One_Quotient (N, D, Q, R : Wide)
     with Pre  => N in 0 .. 2**40 and then D in 1 .. 2**20
                  and then Q in -2**20 .. 2**20 and then R in -2**20 .. 2**20
                  and then Q * D <= N and then N < (Q + 1) * D
                  and then R * D <= N and then N < (R + 1) * D,
          Post => Q = R;

   procedure One_Quotient (N, D, Q, R : Wide) is
   begin
      if Q < R then
         pragma Assert ((Q + 1) * D <= R * D and then R * D <= N);
      elsif R < Q then
         pragma Assert ((R + 1) * D <= Q * D and then Q * D <= N);
      end if;
   end One_Quotient;

   ------------------
   -- Check_Unique --
   ------------------

   procedure Check_Unique
     (A         : Channel.State;
      B         : Channel.State;
      Before    : Channel.State;
      New_Speed : Speed;
      C         : Channel.Context;
      P         : Parameters.Set)
   is
      Dt      : constant Wide := Wide (P.Loop_Period_us);
      Gain    : constant Wide := (Wide (New_Speed) - Wide (Before.Wheel_Speed)) * 1_000_000;
      Deficit : constant Wide := (Wide (C.Reference) - Wide (New_Speed)) * 1_000;
   begin
      if New_Speed < C.Reference then
         One_Quotient (Deficit, Wide (C.Reference), Wide (A.Slip), Wide (B.Slip));
      end if;
      if Gain >= 0 and then Gain < 200_000 * Dt then
         One_Quotient (Gain, Dt, Wide (A.Accel), Wide (B.Accel));
      elsif Gain < 0 and then -Gain < 200_000 * Dt then
         One_Quotient (-Gain, Dt, -Wide (A.Accel), -Wide (B.Accel));
      end if;
   end Check_Unique;

end Antilock.Channel_Rules.Uniqueness;
