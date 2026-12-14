--  Runs braking scenarios through the controller on the plant model and
--  checks stopping distances, wheel lock times, valve behaviour, time
--  without caliper pressure and recovery after a crest against limits.
--  Every run writes its trace to out/<name>.csv.
with Ada.Directories;
with Ada.Numerics;
with Ada.Text_IO;
with Antilock.Units; use Antilock.Units;
with Antilock.Channel;
with Antilock.Controller; use Antilock.Controller;
with Antilock.Parameters;
with Antilock.Vehicle;
with Plant;

procedure Scenario_Check is
   use Ada.Text_IO;
   use type Plant.Profile_Kind;

   P : constant Antilock.Parameters.Set := Antilock.Vehicle.Params;

   Initial_Speed  : constant Float := 22.2;
   Brake_Start    : constant Float := 0.5;
   Pedal_Ramp     : constant Float := 0.15;
   Master_Max     : constant Float := 8_000.0;
   Switch_On      : constant Float := 50.0;
   Plant_Dt       : constant Float := 0.000_5;
   Stop_Speed     : constant Float := 1.0;
   Lock_Fraction  : constant Float := 0.2;
   Lock_Min_Speed : constant Float := 2.0;
   Supply         : constant Millivolts := 13_800;

   --  A wheel has recovered from a crest once it turns at Turning_Fraction
   --  of vehicle speed and its caliper is back at Restored_Fraction of its
   --  earlier pressure, averaged over Pressure_Window.
   Turning_Fraction  : constant Float := 0.8;
   Restored_Fraction : constant Float := 0.9;
   Pressure_Window   : constant Float := 0.1;

   --  The longest time a wheel may take to turn again after a crest, s.
   Spin_Up_Limit : constant Float := 0.1;

   --  A caliper under Released_Pressure gives no braking, kPa. Released_Limit
   --  is the longest time that every caliper may stay there at full pedal, s.
   Released_Pressure : constant Float := 100.0;
   Released_Limit    : constant Float := 0.5;

   --  Whether no caliper has pressure: each is under Released_Pressure.
   function All_Released (V : Plant.Vehicle) return Boolean is
     (for all W in Wheel_Position => V.Wheels (W).Pressure < Released_Pressure);

   --  What a scenario adds to a level road: pitch load transfer through
   --  center of gravity height, and a road profile.
   type Load_Case is record
      CG_Height : Float := 0.0;
      Terrain   : Plant.Profile;
   end record;

   Level_Road : constant Load_Case := (CG_Height => 0.0, Terrain => <>);

   type Result is record
      Distance         : Float := 0.0;
      Max_Lock         : Float := 0.0;
      Release_Steps    : Natural := 0;
      Floor_Violations : Natural := 0;
      Fault            : Fault_Kind := None;
      Spin_Up          : Float := 0.0;
      Restore          : Float := 0.0;
      Unrestored       : Natural := 0;
      Lost_Pressure    : Natural := 0;
      Low_Fraction     : Float := 1.0;
      High_Fraction    : Float := 1.0;
      Longest_Released : Float := 0.0;
      Peak_Decel       : Float := 0.0;
      Peak_Reading     : Float := 0.0;
   end record;

   function Image (F : Float; Decimals : Natural) return String is
      Scale : Float := 1.0;
   begin
      for I in 1 .. Decimals loop
         Scale := Scale * 10.0;
      end loop;
      declare
         Whole : constant Integer := Integer (Float'Floor (F * Scale));
         Text  : constant String := Integer'Image (Whole);
         Digits_Text : constant String := Text (Text'First + 1 .. Text'Last);
      begin
         if Decimals = 0 then
            return Digits_Text;
         elsif Digits_Text'Length <= Decimals then
            return "0." & (1 .. Decimals - Digits_Text'Length => '0') & Digits_Text;
         else
            return Digits_Text (Digits_Text'First .. Digits_Text'Last - Decimals) & "." &
                   Digits_Text (Digits_Text'Last - Decimals + 1 .. Digits_Text'Last);
         end if;
      end;
   end Image;

   function Run
     (Name       : String;
      Roads      : Plant.Surfaces;
      Map        : Map_Index;
      Load       : Load_Case;
      Accel_Gain : Float := 1.0) return Result
   is
      type Crest_Phase is (Before, Over, Spinning, Building, Recovered);
      Steps_Per_Loop : constant Positive := Positive (Float (P.Loop_Period_us) / (Plant_Dt * 1.0E6));
      V              : Plant.Vehicle;
      S              : State;
      O              : Outputs;
      I              : Inputs;
      R              : Result;
      Master         : Float := 0.0;
      Start_Position : Float := -1.0;
      Lock_Start     : array (Wheel_Position) of Float := (others => -1.0);
      Crest          : array (Wheel_Position) of Crest_Phase := (others => Before);
      Pressure_Before : array (Wheel_Position) of Float := (others => 0.0);
      Reload_Time    : array (Wheel_Position) of Float := (others => 0.0);
      Released_Start : Float := -1.0;
      Trace          : File_Type;
      Step_Count     : Natural := 0;

      function Restored (W : Wheel_Position) return Boolean is
        (V.Wheels (W).Pressure >= Restored_Fraction * Pressure_Before (W));
   begin
      V.Radius := Float (P.Circumference_mm) / 1_000.0 / (2.0 * Ada.Numerics.Pi);
      V.Teeth := Float (P.Teeth);
      V.CG_Height := Load.CG_Height;
      V.Terrain := Load.Terrain;
      V.Accel_Gain := Accel_Gain;
      Plant.Init (V, Initial_Speed, Roads);
      Init (S, P);
      Create (Trace, Out_File, "out/" & Name & ".csv");
      Put_Line (Trace, "t,v,ref,fl,fr,rl,rr,p_fl,p_fr,p_rl,p_rr,master,fl_phase,fr_phase,rl_phase,rr_phase," &
                       "fl_slip,fr_slip,rl_slip,rr_slip,fl_acc,fr_acc,rl_acc,rr_acc,n_fl,n_fr,n_rl,n_rr");
      while V.Speed > Stop_Speed and then V.Time < 20.0 loop
         if V.Time >= Brake_Start then
            Master := Float'Min (Master_Max, Master_Max * (V.Time - Brake_Start) / Pedal_Ramp);
            if Start_Position < 0.0 then
               Start_Position := V.Position;
            end if;
         end if;
         if Step_Count mod Steps_Per_Loop = 0 then
            for W in Wheel_Position loop
               I.Wheels (W) := Plant.Sample_Of (V, W);
            end loop;
            I.Longitudinal_Accel := Plant.Longitudinal_Accel (V);
            R.Peak_Decel := Float'Max (R.Peak_Decel, -V.Accel);
            R.Peak_Reading := Float'Max (R.Peak_Reading, -Float (I.Longitudinal_Accel) / 1_000.0);
            I.Pedal_Pressure := Pressure (Float'Min (Master, Float (Pressure'Last)));
            I.Pedal_Switch := Master > Switch_On;
            I.Map := Map;
            I.Supply_mV := Supply;
            I.Sensors_OK := True;
            Step (S, I, P, O);
            if S.Reference < P.Speed_Floor and then not All_Passive (O) then
               R.Floor_Violations := R.Floor_Violations + 1;
            end if;
            for W in Wheel_Position loop
               if O.Valves (W).Outlet_Open then
                  R.Release_Steps := R.Release_Steps + 1;
               end if;
            end loop;
            Put (Trace, Image (V.Time, 4) & "," & Image (V.Speed, 3) & "," & Image (Float (S.Reference) / 1_000.0, 3));
            for W in Wheel_Position loop
               Put (Trace, "," & Image (Plant.Wheel_Speed (V, W), 3));
            end loop;
            for W in Wheel_Position loop
               Put (Trace, "," & Image (V.Wheels (W).Pressure, 0));
            end loop;
            Put (Trace, "," & Image (Master, 0));
            for W in Wheel_Position loop
               Put (Trace, "," & Antilock.Channel.Phase'Image (S.Channels (W).Current));
            end loop;
            for W in Wheel_Position loop
               Put (Trace, "," & Permille'Image (S.Channels (W).Slip));
            end loop;
            for W in Wheel_Position loop
               Put (Trace, "," & Acceleration'Image (S.Channels (W).Accel));
            end loop;
            for W in Wheel_Position loop
               Put (Trace, "," & Image (Plant.Normal_Load (V, W), 0));
            end loop;
            New_Line (Trace);
         end if;
         Plant.Integrate (V, Master, O.Valves, Plant_Dt);
         R.Low_Fraction := Float'Min (R.Low_Fraction, Plant.Load_Fraction (V, Front_Left));
         R.High_Fraction := Float'Max (R.High_Fraction, Plant.Load_Fraction (V, Front_Left));
         --  Recovery of each wheel after a crest.
         if Load.Terrain.Kind = Plant.Crest then
            for W in Wheel_Position loop
               case Crest (W) is
                  when Before =>
                     if Plant.Load_Fraction (V, W) < 1.0 then
                        Crest (W) := Over;
                     else
                        Pressure_Before (W) := Pressure_Before (W) +
                          (V.Wheels (W).Pressure - Pressure_Before (W)) * Plant_Dt / Pressure_Window;
                     end if;
                  when Over =>
                     if Plant.Load_Fraction (V, W) >= 1.0 then
                        Crest (W) := Spinning;
                        Reload_Time (W) := V.Time;
                        if not Restored (W) then
                           R.Lost_Pressure := R.Lost_Pressure + 1;
                        end if;
                     end if;
                  when Spinning =>
                     if Plant.Wheel_Speed (V, W) >= Turning_Fraction * V.Speed then
                        R.Spin_Up := Float'Max (R.Spin_Up, V.Time - Reload_Time (W));
                        Crest (W) := Building;
                     end if;
                  when Building =>
                     if Restored (W) then
                        R.Restore := Float'Max (R.Restore, V.Time - Reload_Time (W));
                        Crest (W) := Recovered;
                     end if;
                  when Recovered =>
                     null;
               end case;
            end loop;
         end if;
         if Master >= Master_Max and then All_Released (V) then
            if Released_Start < 0.0 then
               Released_Start := V.Time;
            end if;
            R.Longest_Released := Float'Max (R.Longest_Released, V.Time - Released_Start);
         else
            Released_Start := -1.0;
         end if;
         for W in Wheel_Position loop
            if V.Speed > Lock_Min_Speed and then Plant.Wheel_Speed (V, W) < Lock_Fraction * V.Speed then
               if Lock_Start (W) < 0.0 then
                  Lock_Start (W) := V.Time;
               end if;
               R.Max_Lock := Float'Max (R.Max_Lock, V.Time - Lock_Start (W));
            else
               Lock_Start (W) := -1.0;
            end if;
         end loop;
         Step_Count := Step_Count + 1;
      end loop;
      Close (Trace);
      if Load.Terrain.Kind = Plant.Crest then
         for W in Wheel_Position loop
            if Crest (W) /= Recovered then
               R.Unrestored := R.Unrestored + 1;
            end if;
         end loop;
      end if;
      R.Distance := V.Position - Float'Max (Start_Position, 0.0);
      R.Fault := S.Fault;
      return R;
   end Run;

   Failures : Natural := 0;

   procedure Check (Condition : Boolean; Text : String) is
   begin
      if not Condition then
         Failures := Failures + 1;
         Put_Line ("  FAIL: " & Text);
      end if;
   end Check;

   function Near (Value, Expected : Float) return Boolean is (abs (Value - Expected) <= 0.01 * Expected);

   --  The road profiles that a scenario has run.
   Has_Run : array (Plant.Profile_Kind) of Boolean := (others => False);

   procedure Surface_Pair
     (Name           : String;
      Roads          : Plant.Surfaces;
      Distance_Ratio : Float;
      Lock_Limit     : Float;
      Load           : Load_Case := Level_Road;
      Restore_Limit  : Float := 0.0;
      Accel_Gain     : Float := 1.0)
   is
      With_Abs : constant Result := Run (Name & "-abs", Roads, 6, Load, Accel_Gain);
      Without  : constant Result := Run (Name & "-off", Roads, Off_Position, Load, Accel_Gain);
   begin
      Put_Line (Name & ": abs " & Image (With_Abs.Distance, 1) & " m, lock " & Image (With_Abs.Max_Lock, 2) &
                " s, " & Natural'Image (With_Abs.Release_Steps) & " release steps, " &
                Image (With_Abs.Longest_Released, 2) & " s without pressure; off " &
                Image (Without.Distance, 1) & " m, lock " & Image (Without.Max_Lock, 2) & " s");
      Check (With_Abs.Fault = None, Name & ": fault " & Fault_Kind'Image (With_Abs.Fault) & " with ABS");
      Check (Without.Fault = None, Name & ": fault " & Fault_Kind'Image (Without.Fault) & " without ABS");
      Check (With_Abs.Floor_Violations = 0, Name & ": valve energized below the speed floor");
      Check (Without.Release_Steps = 0, Name & ": outlet opened with the map off");
      Check (With_Abs.Max_Lock <= Lock_Limit,
             Name & ": a wheel locked for " & Image (With_Abs.Max_Lock, 2) & " s with ABS");
      Check (With_Abs.Distance <= Distance_Ratio * Without.Distance,
             Name & ": ABS stopping distance exceeds " & Image (Distance_Ratio, 2) & " times the locked distance");
      Check (With_Abs.Longest_Released <= Released_Limit,
             Name & ": no caliper pressure for " & Image (With_Abs.Longest_Released, 2) & " s at full pedal with ABS");
      Check (Without.Longest_Released = 0.0, Name & ": no caliper pressure at full pedal with the map off");
      Check (Near (With_Abs.Peak_Reading, Accel_Gain * With_Abs.Peak_Decel),
             Name & ": accelerometer reading does not follow its gain");
      if Accel_Gain < 1.0 then
         Check (With_Abs.Longest_Released >= Float (P.Hold_Max_us) / 1.0E6,
                Name & ": a low accelerometer reading did not release each caliper");
      end if;
      Has_Run (Load.Terrain.Kind) := True;
      case Load.Terrain.Kind is
         when Plant.Level =>
            null;
         when Plant.Crest =>
            Put_Line (Name & ": after the crest, abs wheels turn in " & Image (With_Abs.Spin_Up, 2) &
                      " s and pressure is back in " & Image (With_Abs.Restore, 2) & " s; off," &
                      Natural'Image (Without.Unrestored) & " wheels do not recover");
            Check (Near (With_Abs.Low_Fraction, Load.Terrain.Depth)
                   and then Near (Without.Low_Fraction, Load.Terrain.Depth),
                   Name & ": a run did not reach its crest");
            Check (With_Abs.Lost_Pressure = 4,
                   Name & ": a wheel kept its pressure over the crest with ABS");
            Check (With_Abs.Unrestored = 0, Name & ": a wheel did not recover from the crest with ABS");
            Check (Without.Unrestored = 4,
                   Name & ": a locked wheel counted as recovered with the map off");
            Check (With_Abs.Spin_Up <= Spin_Up_Limit,
                   Name & ": a wheel turned " & Image (With_Abs.Spin_Up, 2) & " s after the crest with ABS");
            Check (With_Abs.Restore <= Restore_Limit,
                   Name & ": pressure back " & Image (With_Abs.Restore, 2) & " s after the crest with ABS");
         when Plant.Washboard =>
            Check (Near (With_Abs.Low_Fraction, 1.0 - Load.Terrain.Depth)
                   and then Near (With_Abs.High_Fraction, 1.0 + Load.Terrain.Depth)
                   and then Near (Without.Low_Fraction, 1.0 - Load.Terrain.Depth)
                   and then Near (Without.High_Fraction, 1.0 + Load.Terrain.Depth),
                   Name & ": a run did not reach its washboard peak and trough");
      end case;
   end Surface_Pair;

   --  Checks which caliper pressures count as time without pressure.
   procedure Released_Check is
      V : Plant.Vehicle;
   begin
      for W in Wheel_Position loop
         V.Wheels (W).Pressure := 0.5 * Released_Pressure;
      end loop;
      Check (All_Released (V), "released: every caliper under the released pressure counts");
      V.Wheels (Rear_Right).Pressure := 2.0 * Released_Pressure;
      Check (not All_Released (V), "released: one caliper with pressure does not count");
   end Released_Check;

   --  Checks wheel load of the plant model against values worked from its
   --  fields: level load, transfer, a crest under each axle, and washboard at
   --  its peak and trough. Checks transfer after one second of steady
   --  braking, its lag, and deceleration with locked wheels on each profile.
   procedure Load_Check is
      --  The share of a step that a first-order lag reaches in one time constant.
      One_Time_Constant : constant Float := 0.632;

      Passive : constant Commands := (others => (Inlet_Closed => False, Outlet_Open => False));
      V       : Plant.Vehicle;
      Front   : Float;
      Rear    : Float;
      Level   : Float;

      --  Deceleration over one plant step with each wheel locked.
      function Locked_Decel return Float is
      begin
         for W in Wheel_Position loop
            V.Wheels (W).Omega := 0.0;
         end loop;
         Plant.Integrate (V, 8_000.0, Passive, Plant_Dt);
         return -V.Accel;
      end Locked_Decel;
   begin
      Plant.Init (V, Initial_Speed, (others => Plant.Dry_Asphalt));
      Front := V.Mass * 9.81 * V.Front_Share / 2.0;
      Rear := V.Mass * 9.81 * (1.0 - V.Front_Share) / 2.0;
      Check (Near (Plant.Normal_Load (V, Front_Left), Front) and then Near (Plant.Normal_Load (V, Rear_Right), Rear),
             "load: level load of a wheel");
      V.Transfer := 1_000.0;
      Check (Near (Plant.Normal_Load (V, Front_Left), Front + 500.0)
             and then Near (Plant.Normal_Load (V, Rear_Right), Rear - 500.0),
             "load: transfer moves load from rear axle to front axle");
      V.Transfer := 1.0E6;
      Check (Plant.Normal_Load (V, Rear_Left) = 0.0, "load: a wheel's load is never negative");
      V.Transfer := 1_000.0;
      V.Terrain := (Kind => Plant.Crest, Start => 10.0, Length => 3.0, Depth => 0.1, Wavelength => 1.0);
      V.Position := 11.0;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 0.1) and then Near (Plant.Load_Fraction (V, Rear_Left), 1.0),
             "load: front axle on a crest");
      V.Position := 13.5;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 1.0) and then Near (Plant.Load_Fraction (V, Rear_Left), 0.1),
             "load: rear axle on a crest");
      Check (Near (Plant.Normal_Load (V, Rear_Left), 0.1 * (Rear - 500.0)),
             "load: crest scales wheel load with its transfer");
      V.Position := 10.0 + V.Wheelbase - 0.05;
      Check (Near (Plant.Load_Fraction (V, Rear_Left), 1.0), "load: rear axle short of a crest");
      V.Position := 10.0 + V.Wheelbase + 0.05;
      Check (Near (Plant.Load_Fraction (V, Rear_Left), 0.1), "load: rear axle one wheelbase behind the front");
      V.Position := 12.95;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 0.1), "load: front axle short of a crest's end");
      V.Position := 13.05;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 1.0), "load: front axle past a crest's end");
      V.Transfer := 0.0;
      V.Terrain := (Kind => Plant.Washboard, Start => 10.0, Length => 30.0, Depth => 0.6, Wavelength => 0.8);
      V.Position := 10.2;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 1.6), "load: washboard peak");
      V.Position := 10.6;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 0.4), "load: washboard trough");
      V.Position := 10.6 + V.Wheelbase;
      Check (Near (Plant.Load_Fraction (V, Rear_Left), 0.4), "load: rear axle in a washboard trough");
      V.Terrain.Depth := 1.5;
      Check (Plant.Load_Fraction (V, Rear_Left) = 0.0, "load: washboard swing larger than wheel load");
      V.Terrain := (Kind => Plant.Level, others => <>);
      V.CG_Height := 0.65;
      for Step in 1 .. 2_000 loop
         Plant.Integrate (V, 3_000.0, Passive, Plant_Dt);
      end loop;
      Check (Near (V.Transfer, -V.Accel * V.Mass * V.CG_Height / V.Wheelbase),
             "load: transfer follows braking force");
      Check (Near (Plant.Normal_Load (V, Front_Left) + Plant.Normal_Load (V, Rear_Left), Front + Rear),
             "load: transfer keeps total load");
      V.Transfer := 0.0;
      for Step in 1 .. Positive (V.Tau_Pitch / Plant_Dt) loop
         Plant.Integrate (V, 3_000.0, Passive, Plant_Dt);
      end loop;
      Check (Near (V.Transfer, One_Time_Constant * (-V.Accel * V.Mass * V.CG_Height / V.Wheelbase)),
             "load: transfer lags by Tau_Pitch");
      Plant.Init (V, Initial_Speed, (others => Plant.Dry_Asphalt));
      Check (V.Transfer = 0.0, "load: a new run starts with no transfer");
      V.CG_Height := 0.0;
      Level := Locked_Decel;
      V.Terrain := (Kind => Plant.Crest, Start => -10.0, Length => 1_000.0, Depth => 0.1, Wavelength => 1.0);
      Check (Near (Locked_Decel, 0.1 * Level), "load: tire force follows a crest");
      V.Terrain := (Kind => Plant.Crest, Start => 10.0, Length => 1.0, Depth => 0.1, Wavelength => 1.0);
      V.Position := 10.5;
      Check (Near (Locked_Decel, (0.1 * V.Front_Share + 1.0 - V.Front_Share) * Level),
             "load: tire force with the front axle alone on a crest");
      V.Position := 10.5 + V.Wheelbase;
      Check (Near (Locked_Decel, (V.Front_Share + 0.1 * (1.0 - V.Front_Share)) * Level),
             "load: tire force with the rear axle alone on a crest");
      V.Terrain := (Kind => Plant.Washboard, Start => 0.0, Length => 1_000.0, Depth => 0.6,
                    Wavelength => V.Wheelbase);
      V.Position := 10.25 * V.Wheelbase;
      Check (Near (Locked_Decel, 1.6 * Level), "load: tire force follows a washboard peak");
      V.Position := 10.75 * V.Wheelbase;
      Check (Near (Locked_Decel, 0.4 * Level), "load: tire force follows a washboard trough");
   end Load_Check;

   --  Checks the accelerometer reading of the plant model against its gain.
   procedure Sensor_Check is
      V : Plant.Vehicle;
   begin
      V.Accel := -6.0;
      Check (Plant.Longitudinal_Accel (V) = -6_000, "sensor: accelerometer reads vehicle acceleration");
      V.Accel_Gain := 0.5;
      Check (Plant.Longitudinal_Accel (V) = -3_000, "sensor: accelerometer gain scales its reading");
      V.Accel_Gain := 0.0;
      Check (Plant.Longitudinal_Accel (V) = 0, "sensor: accelerometer with no gain reads zero");
   end Sensor_Check;

   --  Center of gravity height in load scenarios, m.
   Raised_CG : constant Float := 0.65;

begin
   Ada.Directories.Create_Path ("out");
   Released_Check;
   Load_Check;
   Sensor_Check;
   Surface_Pair ("dry", (others => Plant.Dry_Asphalt), 1.15, 0.3);
   Surface_Pair ("wet", (others => Plant.Wet_Asphalt), 1.15, 0.3);
   Surface_Pair ("snow", (others => Plant.Snow), 1.30, 0.6);
   Surface_Pair ("ice", (others => Plant.Ice), 1.30, 1.0);
   Surface_Pair ("split", (Front_Left => Plant.Wet_Asphalt, Rear_Left => Plant.Wet_Asphalt,
                           Front_Right => Plant.Dry_Asphalt, Rear_Right => Plant.Dry_Asphalt), 1.15, 0.3);
   Surface_Pair ("pitch-dry", (others => Plant.Dry_Asphalt), 1.10, 0.3,
                 Load => (CG_Height => Raised_CG, Terrain => <>));
   Surface_Pair ("pitch-wet", (others => Plant.Wet_Asphalt), 0.85, 0.3,
                 Load => (CG_Height => Raised_CG, Terrain => <>));
   Surface_Pair ("crest", (others => Plant.Dry_Asphalt), 1.10, 0.3,
                 Load => (CG_Height => Raised_CG,
                          Terrain   => (Kind => Plant.Crest, Start => 25.0, Length => 3.0, Depth => 0.1,
                                        Wavelength => 1.0)),
                 Restore_Limit => 0.6);
   Surface_Pair ("washboard", (others => Plant.Dry_Asphalt), 1.25, 0.3,
                 Load => (CG_Height => Raised_CG,
                          Terrain   => (Kind => Plant.Washboard, Start => 20.0, Length => 30.0, Depth => 0.6,
                                        Wavelength => 0.75)));
   Surface_Pair ("accel-half", (others => Plant.Dry_Asphalt), 3.25, 0.3, Accel_Gain => 0.5);
   Surface_Pair ("accel-zero", (others => Plant.Dry_Asphalt), 3.25, 0.3, Accel_Gain => 0.0);
   Check ((for all Kind in Plant.Profile_Kind => Has_Run (Kind)), "load: a road profile has no scenario");
   if Failures = 0 then
      Put_Line ("scenario check: all scenarios within limits");
   else
      Put_Line ("scenario check: FAILED (" & Natural'Image (Failures) & " checks)");
      Ada.Text_IO.Put_Line (Ada.Text_IO.Standard_Error, "scenario check failed");
      raise Program_Error;
   end if;
end Scenario_Check;
