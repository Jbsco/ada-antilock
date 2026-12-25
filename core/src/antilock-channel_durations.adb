package body Antilock.Channel_Durations with SPARK_Mode is

   --  One step more takes one loop period more.
   procedure Add_Step (First, I : Natural; P : Parameters.Set)
     with Pre  => First < I,
          Post => Time (First, I, P) = Time (First, I - 1, P) + Wide (P.Loop_Period_us)
                  and then Time (First, I - 1, P) >= 0;

   --  Fewer steps take no longer.
   procedure Order (First, I, Last : Natural; P : Parameters.Set)
     with Pre  => First <= I and then I <= Last,
          Post => Time (First, I, P) <= Time (First, Last, P);

   --  What one step does to a run-on time, where it does not end in release.
   procedure Step_Request (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set)
     with Pre  => Parameters.Valid (P) and then Channel.Stepped (Was, S, Input.New_Speed, Input.C, P)
                  and then S.Current /= Channel.Release,
          Post => Wide (S.Pump_Run_On) = Wide'Max (0, Wide (Was.Pump_Run_On) - Wide (P.Loop_Period_us))
                  and then S.Pump_Request = (S.Pump_Run_On > 0);

   --  What a step that starts a pulse or a pause leaves.
   procedure Start_Pulse (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set)
     with Pre  => Parameters.Valid (P) and then Channel.Stepped (Was, S, Input.New_Speed, Input.C, P)
                  and then S.Current = Channel.Build
                  and then (Was.Current /= Channel.Build or else S.Build_Open /= Was.Build_Open),
          Post => S.Pulse_Elapsed = 0
                  and then S.Command.Inlet_Closed = not S.Build_Open
                  and then (if Was.Current /= Channel.Build
                            then S.Build_Open and then S.Build_Pulse = P.Build_Pulse_First_us
                            elsif S.Build_Open then S.Build_Pulse = P.Build_Pulse_us);

   --  What one step does to the pulse or the pause of a build that goes on.
   procedure Step_Pulse (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set)
     with Pre  => Parameters.Valid (P) and then Channel.Stepped (Was, S, Input.New_Speed, Input.C, P)
                  and then Was.Current = Channel.Build and then S.Current = Channel.Build,
          Post => S.Command.Inlet_Closed = not S.Build_Open
                  and then (if Wide (Was.Pulse_Elapsed) + Wide (P.Loop_Period_us)
                               < Wide (if Was.Build_Open then Was.Build_Pulse else P.Build_Pause_us)
                            then S.Build_Open = Was.Build_Open and then S.Build_Pulse = Was.Build_Pulse
                                 and then Wide (S.Pulse_Elapsed)
                                          = Wide (Was.Pulse_Elapsed) + Wide (P.Loop_Period_us)
                            else S.Build_Open = not Was.Build_Open);

   --  What one step does to a release budget and to its window.
   procedure Step_Budget (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set)
     with Pre  => Parameters.Valid (P) and then Channel.Stepped (Was, S, Input.New_Speed, Input.C, P)
                  and then Was.Release_Budget <= P.Release_Budget_us,
          Post => S.Release_Budget <= P.Release_Budget_us
                  and then Release_Time (S, P) <= Wide (Was.Release_Budget)
                  and then (if Wide (Was.Window_Elapsed) + Wide (P.Loop_Period_us) >= Wide (P.Release_Window_us)
                            then S.Window_Elapsed = 0
                            else Wide (S.Window_Elapsed) = Wide (Was.Window_Elapsed) + Wide (P.Loop_Period_us)
                                 and then Wide (S.Release_Budget) = Wide (Was.Release_Budget) - Release_Time (S, P));

   --------------
   -- Add_Step --
   --------------

   procedure Add_Step (First, I : Natural; P : Parameters.Set) is
      Dt    : constant Wide := Wide (P.Loop_Period_us);
      Count : constant Wide := Wide (I - 1 - First);
   begin
      pragma Assert (Count * Dt >= 0);
      pragma Assert ((Count + 1) * Dt = Count * Dt + Dt);
   end Add_Step;

   -----------
   -- Order --
   -----------

   procedure Order (First, I, Last : Natural; P : Parameters.Set) is
      Dt   : constant Wide := Wide (P.Loop_Period_us);
      Left : constant Wide := Wide (Last - I);
   begin
      pragma Assert (Left * Dt >= 0);
      pragma Assert (Wide (Last - First) * Dt = Wide (I - First) * Dt + Left * Dt);
   end Order;

   ------------------
   -- Step_Request --
   ------------------

   procedure Step_Request (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set) is
   begin
      pragma Assert (Channel.Stepped (Was, S, Input.New_Speed, Input.C, P));
   end Step_Request;

   -----------------
   -- Start_Pulse --
   -----------------

   procedure Start_Pulse (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set) is
   begin
      pragma Assert (Channel.Stepped (Was, S, Input.New_Speed, Input.C, P));
   end Start_Pulse;

   ----------------
   -- Step_Pulse --
   ----------------

   procedure Step_Pulse (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set) is
   begin
      pragma Assert (Channel.Stepped (Was, S, Input.New_Speed, Input.C, P));
   end Step_Pulse;

   -----------------
   -- Step_Budget --
   -----------------

   procedure Step_Budget (Was, S : Channel.State; Input : Step_Input; P : Parameters.Set) is
   begin
      pragma Assert (Channel.Stepped (Was, S, Input.New_Speed, Input.C, P));
   end Step_Budget;

   --------------
   -- Make_Run --
   --------------

   procedure Make_Run
     (S : in out State_List; Released : in out Total_List; Inputs : Input_List; P : Parameters.Set)
   is
      use type Channel.State;
      Now : Channel.State;
   begin
      Channel.Init (Now, P);
      S (0) := Now;
      Released (0) := 0;
      for I in Inputs'Range loop
         Channel.Step (Now, Inputs (I).New_Speed, Inputs (I).C, P);
         S (I) := Now;
         Released (I) := Released (I - 1) + Release_Time (Now, P);
         pragma Loop_Invariant (Now = S (I));
         pragma Loop_Invariant (Channel.Started (S (0), P) and then Released (0) = 0);
         pragma Loop_Invariant (Released (I) <= Wide (I) * 20_000);
         pragma Loop_Invariant
           (for all J in 1 .. I => Channel.Stepped (S (J - 1), S (J), Inputs (J).New_Speed, Inputs (J).C, P));
         pragma Loop_Invariant
           (for all J in 1 .. I => Released (J) = Released (J - 1) + Release_Time (S (J), P));
      end loop;
   end Make_Run;

   -----------------
   -- Check_Start --
   -----------------

   procedure Check_Start (S : State_List; Inputs : Input_List; P : Parameters.Set) is
   begin
      null;
   end Check_Start;

   --------------------------
   -- Check_Request_Length --
   --------------------------

   procedure Check_Request_Length
     (S : State_List; Inputs : Input_List; P : Parameters.Set; First, Last : Positive)
   is
      Full : constant Wide := Wide (P.Pump_Run_On_us);
   begin
      pragma Assert (Channel.Stepped (S (First - 1), S (First), Inputs (First).New_Speed, Inputs (First).C, P));
      pragma Assert (Wide (S (First).Pump_Run_On) = Full);
      for I in First + 1 .. Last loop
         Step_Request (S (I - 1), S (I), Inputs (I), P);
         Add_Step (First, I, P);
         pragma Loop_Invariant (Wide (S (I).Pump_Run_On) = Wide'Max (0, Full - Time (First, I, P)));
         pragma Loop_Invariant (S (I).Pump_Request = (Time (First, I, P) < Full));
      end loop;
   end Check_Request_Length;

   ----------------------
   -- Check_No_Request --
   ----------------------

   procedure Check_No_Request (S : State_List; Inputs : Input_List; P : Parameters.Set; Last : Positive) is
   begin
      pragma Assert (S (0).Pump_Run_On = 0);
      for I in 1 .. Last loop
         Step_Request (S (I - 1), S (I), Inputs (I), P);
         pragma Loop_Invariant (S (I).Pump_Run_On = 0 and then not S (I).Pump_Request);
      end loop;
   end Check_No_Request;

   ------------------------
   -- Check_Pulse_Length --
   ------------------------

   procedure Check_Pulse_Length
     (S : State_List; Inputs : Input_List; P : Parameters.Set; First, Last : Positive)
   is
      Whole : constant Wide := Length (S, First, P);
   begin
      Start_Pulse (S (First - 1), S (First), Inputs (First), P);
      pragma Assert (Whole = Wide (if S (First).Build_Open then S (First).Build_Pulse else P.Build_Pause_us));
      if First = Last then
         return;
      end if;
      for I in First + 1 .. Last loop
         Step_Pulse (S (I - 1), S (I), Inputs (I), P);
         Add_Step (First, I, P);
         if I < Last then
            Order (First, I, Last - 1, P);
         end if;
         pragma Loop_Invariant (if I < Last then Time (First, I, P) < Whole);
         pragma Loop_Invariant (S (I).Command.Inlet_Closed = not S (I).Build_Open);
         pragma Loop_Invariant
           (if Time (First, I, P) < Whole
            then S (I).Build_Open = S (First).Build_Open
                 and then S (I).Build_Pulse = S (First).Build_Pulse
                 and then Wide (S (I).Pulse_Elapsed) = Time (First, I, P)
            else S (I).Build_Open = not S (First).Build_Open);
      end loop;
   end Check_Pulse_Length;

   -------------------------
   -- Check_Release_Bound --
   -------------------------

   procedure Check_Release_Bound
     (S : State_List; Released : Total_List; Inputs : Input_List; P : Parameters.Set;
      First : Natural; Last : Positive)
   is
      Full     : constant Wide := Wide (P.Release_Budget_us);
      Dt       : constant Wide := Wide (P.Loop_Period_us);
      Refilled : Boolean := False;
   begin
      for I in 1 .. First loop
         Step_Budget (S (I - 1), S (I), Inputs (I), P);
         pragma Loop_Invariant (Wide (S (I).Release_Budget) <= Full);
      end loop;
      pragma Assert (Wide (S (First).Release_Budget) <= Full);
      for I in First + 1 .. Last loop
         Step_Budget (S (I - 1), S (I), Inputs (I), P);
         Add_Step (First, I, P);
         Order (First, I - 1, Last - 1, P);
         Refilled := Refilled or else S (I).Window_Elapsed = 0;
         pragma Loop_Invariant (Wide (S (I).Release_Budget) <= Full);
         pragma Loop_Invariant
           (if not Refilled
            then Released (I) - Released (First) + Wide (S (I).Release_Budget) <= Full);
         pragma Loop_Invariant
           (if Refilled
            then Released (I) - Released (First) + Wide (S (I).Release_Budget) <= 2 * Full
                 and then Wide (S (I).Window_Elapsed) <= Time (First, I, P) - Dt);
      end loop;
   end Check_Release_Bound;

end Antilock.Channel_Durations;
