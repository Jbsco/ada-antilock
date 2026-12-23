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
with Antilock.Reference;
with Antilock.Vehicle;
with Antilock.Wheel;
with Interfaces;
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

   --  The shortest time from a wheel's turning again to its restored pressure
   --  after a crest, s.
   Restore_Gap_Limit : constant Float := 0.35;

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
      Restore_Gap      : Float := 0.0;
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
      Turn_Time      : array (Wheel_Position) of Float := (others => 0.0);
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
                        Turn_Time (W) := V.Time;
                        Crest (W) := Building;
                     end if;
                  when Building =>
                     if Restored (W) then
                        R.Restore := Float'Max (R.Restore, V.Time - Reload_Time (W));
                        R.Restore_Gap :=
                          (if (for some X in Wheel_Position => Crest (X) = Recovered)
                           then Float'Min (R.Restore_Gap, V.Time - Turn_Time (W))
                           else V.Time - Turn_Time (W));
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
                      " s and pressure is back in " & Image (With_Abs.Restore, 2) & " s, no sooner than " &
                      Image (With_Abs.Restore_Gap, 2) & " s after a wheel turns; off," &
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
            Check (With_Abs.Restore_Gap >= Restore_Gap_Limit,
                   Name & ": pressure back " & Image (With_Abs.Restore_Gap, 2) &
                   " s after a wheel turns again with ABS");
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
      Check (Near (Plant.Load_Fraction (V, Front_Left), 0.1) and then Near (Plant.Load_Fraction (V, Front_Right), 0.1),
             "load: front axle short of a crest's end");
      V.Position := 13.05;
      Check (Near (Plant.Load_Fraction (V, Front_Left), 1.0) and then Near (Plant.Load_Fraction (V, Front_Right), 1.0),
             "load: front axle past a crest's end");
      V.Position := 12.95 + V.Wheelbase;
      Check (Near (Plant.Load_Fraction (V, Rear_Left), 0.1) and then Near (Plant.Load_Fraction (V, Rear_Right), 0.1),
             "load: rear axle short of a crest's end");
      V.Position := 13.05 + V.Wheelbase;
      Check (Near (Plant.Load_Fraction (V, Rear_Left), 1.0) and then Near (Plant.Load_Fraction (V, Rear_Right), 1.0),
             "load: rear axle past a crest's end");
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

   --  Checks one step of a channel from a set state: each way out of a hold
   --  and a build, and a spent budget in passive, in release and on a
   --  disabled channel. A sweep then steps each phase over threshold values.
   --  With Sweep_Only the sweep alone runs, at the loop period of P.
   procedure Channel_Check (P : Antilock.Parameters.Set; Sweep_Only : Boolean := False) is
      package Channel renames Antilock.Channel;
      use type Channel.Phase;

      T         : constant Antilock.Parameters.Thresholds := P.Maps (6);
      Dt        : constant Microseconds := P.Loop_Period_us;
      Reference : constant Speed := 10_000;
      High_Slip : constant Permille := 500;
      Mid_Slip  : constant Permille := (T.Slip_Recover + T.Slip_Release) / 2;

      --  Smallest speed change over one loop period that reads a threshold,
      --  in whole mm/s.
      function At_Threshold (Threshold : Acceleration) return Integer is
        (Integer ((Long_Long_Integer (Threshold) * Long_Long_Integer (Dt) + 999_999) / 1_000_000));

      Rising  : constant Integer := At_Threshold (T.Reaccel_Threshold);
      Falling : constant Integer := -At_Threshold (T.Decel_Threshold);

      --  Wheel speed that reads Slip against Reference, mm/s.
      function Wheel_At (Slip : Permille) return Integer is
        (Integer (Reference) - Integer (Slip) * Integer (Reference) / 1_000);

      --  Slip and acceleration that a state has stored from its step before.
      type Reading is record
         Slip  : Permille := 0;
         Accel : Acceleration := 0;
      end record;

      --  Reading of a step before one that reads Slip after a speed change of
      --  Change, with the same reference and the same speed change: the slip
      --  of this step's start speed and the acceleration of its own change.
      function Stored_Before (Slip : Permille; Change : Integer) return Reading is
        (Slip  => Antilock.Wheel.Slip_Of (Speed (Wheel_At (Slip) - Change), Reference),
         Accel => Antilock.Wheel.Acceleration_Of (Speed (Wheel_At (Slip) - Change), Speed (Wheel_At (Slip)), Dt));

      --  State one step after phase From. Its wheel changes speed by Change
      --  and then reads Slip. Window is the time since its budget was refilled.
      --  Open and Pulse are its build state, and Elapsed is the time since its
      --  inlet last opened or closed. Its valve command is that of its
      --  phase. A release starts with its pump run-on time set, and Run_On is
      --  that time for any other phase. Its pump request follows from its phase
      --  and run-on time. Enabled is the step's enable input. Stored is the
      --  slip and acceleration in its start state.
      function After
        (From    : Channel.Phase;
         Time    : Microseconds;
         Budget  : Microseconds;
         Change  : Integer := 0;
         Slip    : Permille := High_Slip;
         Window  : Microseconds := 0;
         Open    : Boolean := True;
         Pulse   : Microseconds := Dt;
         Enabled : Boolean := True;
         Run_On  : Microseconds := 0;
         Elapsed : Microseconds := 0;
         Stored  : Reading := (Slip => 0, Accel => 0)) return Channel.State
      is
         Wheel : constant Integer := Wheel_At (Slip);
         Start : constant Microseconds := (if From = Channel.Release then P.Pump_Run_On_us else Run_On);
         S     : Channel.State :=
           (Current => From, Time_In_Phase => Time, Wheel_Speed => Speed (Wheel - Change),
            Release_Budget => Budget, Window_Elapsed => Window, Build_Open => Open, Build_Pulse => Pulse,
            Pulse_Elapsed => Elapsed, Pump_Run_On => Start,
            Pump_Request => From = Channel.Release or else Start > 0,
            Slip => Stored.Slip, Accel => Stored.Accel, Command => <>);
      begin
         S.Command := Channel.Command_Of (S);
         Channel.Step (S, Speed (Wheel), (Enabled => Enabled, Reference => Reference, Thresholds => T), P);
         return S;
      end After;

      --  State one step after a hold on a spent budget, at window time Window
      --  of a release window that lasts Length.
      function After_Window (Window : Microseconds; Length : Microseconds) return Channel.State is
         Q : Antilock.Parameters.Set := P;
         S : Channel.State :=
           (Current => Channel.Hold, Wheel_Speed => Reference, Window_Elapsed => Window, others => <>);
      begin
         Q.Release_Window_us := Length;
         S.Command := Channel.Command_Of (S);
         Channel.Step (S, Reference, (Enabled => True, Reference => Reference, Thresholds => T), Q);
         return S;
      end After_Window;

      --  Release window one microsecond past a multiple of the loop period.
      Off_Grid : constant Microseconds := P.Release_Window_us / Dt * Dt + 1;

      --  Steps with a pump request after a release's last step, with a run-on
      --  time of Run_On, on a wheel that turns at Reference from then on.
      function Run_On_Steps (Run_On : Microseconds) return Natural is
         Q     : Antilock.Parameters.Set := P;
         S     : Channel.State :=
           (Current => Channel.Release, Wheel_Speed => Reference, Pump_Run_On => Run_On, Pump_Request => True,
            others => <>);
         Count : Natural := 0;
      begin
         Q.Pump_Run_On_us := Run_On;
         S.Command := Channel.Command_Of (S);
         Channel.Step (S, Reference, (Enabled => True, Reference => Reference, Thresholds => T), Q);
         while S.Pump_Request and then Count < 10_000 loop
            Count := Count + 1;
            Channel.Step (S, Reference, (Enabled => True, Reference => Reference, Thresholds => T), Q);
         end loop;
         return Count;
      end Run_On_Steps;

      --  State one step after Init, on a wheel that turns at Reference.
      function After_Init return Channel.State is
         S : Channel.State;
      begin
         Channel.Init (S, P);
         Channel.Step (S, Reference, (Enabled => True, Reference => Reference, Thresholds => T), P);
         return S;
      end After_Init;

      --  Run-on time after a release step with a run-on time of Run_On.
      function Release_Run_On (Run_On : Microseconds) return Microseconds is
         Q : Antilock.Parameters.Set := P;
         S : Channel.State :=
           (Current => Channel.Release, Wheel_Speed => Speed (Wheel_At (High_Slip)), Release_Budget => 2 * Dt,
            others => <>);
      begin
         Q.Pump_Run_On_us := Run_On;
         S.Command := Channel.Command_Of (S);
         Channel.Step (S, Speed (Wheel_At (High_Slip)), (Enabled => True, Reference => Reference, Thresholds => T), Q);
         return S.Pump_Run_On;
      end Release_Run_On;

      --  Run-on time one step after a hold with a run-on time of Run_On, at a
      --  loop period of Period.
      function Run_On_After (Run_On : Microseconds; Period : Microseconds) return Microseconds is
         Q : Antilock.Parameters.Set := P;
         S : Channel.State := (Current => Channel.Hold, Wheel_Speed => Reference, Pump_Run_On => Run_On, others => <>);
      begin
         Q.Loop_Period_us := Period;
         S.Command := Channel.Command_Of (S);
         Channel.Step (S, Reference, (Enabled => True, Reference => Reference, Thresholds => T), Q);
         return S.Pump_Run_On;
      end Run_On_After;

      --  First step at which a build's inlet differs from D7's pulses, at a
      --  loop period of Period, or zero. A build enters from a hold at step 0,
      --  on a wheel that reads Slip from then on, with a pump run-on time of
      --  Run_On and a release budget of Budget. Its inlet is open for
      --  a first pulse, then by turns closed for a pause and open for a later
      --  pulse, each rounded up to a whole loop period, until Build_Max_us.
      function Pulse_Fault
        (Period : Microseconds;
         Run_On : Microseconds := 0;
         Budget : Microseconds := 0;
         Slip   : Permille := 0) return Natural
      is
         Q : Antilock.Parameters.Set := P;
         W : constant Speed := Speed (Wheel_At (Slip));
         S : Channel.State :=
           (Current => Channel.Hold, Wheel_Speed => W, Pulse_Elapsed => 3 * Period,
            Pump_Run_On => Run_On, Release_Budget => Budget, others => <>);

         function Steps (Length : Microseconds) return Positive is
           (Positive ((Length + Period - 1) / Period));

         First : constant Positive := Steps (P.Build_Pulse_First_us);
         Pause : constant Positive := Steps (P.Build_Pause_us);
         Later : constant Positive := Steps (P.Build_Pulse_us);
         Last  : constant Positive := Steps (P.Build_Max_us) - 1;

         function Open_At (Step : Natural) return Boolean is
           (Step < First or else (Step - First) mod (Pause + Later) >= Pause);
      begin
         Q.Loop_Period_us := Period;
         for Step in 0 .. Last loop
            Channel.Step (S, W, (Enabled => True, Reference => Reference, Thresholds => T), Q);
            if S.Current /= Channel.Build or else S.Command.Inlet_Closed = Open_At (Step) then
               return Step + 1;
            end if;
         end loop;
         return 0;
      end Pulse_Fault;

      --  Phase that D7, D12 and D19 give an enabled channel one step after
      --  phase From. Time counts that step, and Budget is what the step before
      --  left.
      function Next_Phase
        (From   : Channel.Phase;
         Slip   : Permille;
         Change : Integer;
         Time   : Microseconds;
         Budget : Microseconds) return Channel.Phase
      is
         Recovered : constant Boolean := Slip <= T.Slip_Recover;
         Slipping  : constant Boolean := Slip >= T.Slip_Release;
         Speeds_Up : constant Boolean := Change >= Rising;
         Slows     : constant Boolean := Change <= Falling;
         Step_Left : constant Boolean := Budget >= Dt;
      begin
         case From is
            when Channel.Passive =>
               return (if Slows or else Slipping then Channel.Hold else Channel.Passive);
            when Channel.Hold =>
               return (if Recovered then Channel.Build
                       elsif Speeds_Up then Channel.Hold
                       elsif Slipping and then Step_Left then Channel.Release
                       elsif Time >= P.Hold_Max_us then Channel.Build
                       else Channel.Hold);
            when Channel.Release =>
               return (if Time >= P.Release_Pulse_us or else Speeds_Up or else not Slipping or else not Step_Left
                       then Channel.Hold
                       else Channel.Release);
            when Channel.Build =>
               return (if Slows or else (Slipping and then Step_Left) then Channel.Hold
                       elsif Time >= P.Build_Max_us then Channel.Passive
                       else Channel.Build);
         end case;
      end Next_Phase;

      --  Steps a channel, enabled and disabled, from each phase and build state
      --  over values of slip, speed change and budget: each threshold with a
      --  value on each side, and both ends of each range. Starts from each
      --  loop period up to a limit per phase, and from the longest time.
      --  Reports the first step whose slip differs from the value set, whose
      --  phase differs from Next_Phase or from passive for a disabled channel,
      --  or whose phase timer differs from the time that phase gives.
      --
      --  Each step is taken at a release window's start, at its last step
      --  with one step on each side, and at the longest window time. Within a
      --  window it reports a budget that is not its start value, less one loop
      --  period after a release step, and a window time that has not counted
      --  one loop period. At a window's end it reports a budget that is not
      --  full and a window time that is not zero.
      --
      --  A phase but release starts with no pump run-on time, one loop period,
      --  one loop period and a microsecond, and a full run-on time. It reports
      --  a run-on time or pump request that the run-on rule of D11 does not give.
      --
      --  A build starts at each start run-on time from each whole loop period
      --  before its pulse or pause ends, from its length less one loop period
      --  and one microsecond below that, and from the longest pulse time. Any
      --  other phase starts with a pulse time equal to its phase time, the one
      --  pulse time it reaches.
      --  After a step that ends in build it reports an inlet state, pulse
      --  length, pulse time or valve command that the pulses of D7 do not give.
      --
      --  Each start state has stored the slip of its start speed and the
      --  acceleration of its own speed change, as after a step before it with
      --  that speed change, where its start speed allows such a step.
      --
      --  It then compares one step from each of two million drawn states in
      --  the same way, so that values between thresholds occur together.
      procedure Sweep is
         type Slip_List is array (Positive range <>) of Permille;
         type Change_List is array (Positive range <>) of Integer;
         type Time_List is array (Positive range <>) of Microseconds;
         type Build_State is record
            Open  : Boolean;
            Pulse : Microseconds;
         end record;
         type Build_List is array (Positive range <>) of Build_State;

         --  Highest slip that a wheel reads after it gains Change, permille.
         function Top_Slip (Change : Integer) return Permille is
         begin
            for Slip in reverse Permille loop
               if Change <= Wheel_At (Slip) then
                  return Slip;
               end if;
            end loop;
            return Permille'First;
         end Top_Slip;

         --  Speed change that reads the largest acceleration, mm/s.
         Fastest : constant Integer := At_Threshold (Acceleration'Last);
         Slips   : constant Slip_List :=
           (0, T.Slip_Recover, T.Slip_Recover + 1, Mid_Slip, T.Slip_Release - 1, T.Slip_Release, High_Slip,
            Top_Slip (Fastest), Top_Slip (Rising + 1), Top_Slip (Rising), Permille'Last);
         Changes : constant Change_List :=
           (-Fastest, Falling - 1, Falling, Falling + 1, 0, Rising - 1, Rising, Rising + 1, Fastest);
         Budgets : constant Time_List :=
           (0, Dt - 1, Dt, 2 * Dt, P.Release_Budget_us / 2, P.Release_Budget_us);
         Windows : constant Time_List :=
           (0, P.Release_Window_us - 2 * Dt, P.Release_Window_us - Dt, P.Release_Window_us, Microseconds'Last);
         Limit   : constant array (Channel.Phase) of Microseconds :=
           (Channel.Passive => 2 * Dt, Channel.Hold => P.Hold_Max_us,
            Channel.Release => 2 * Dt, Channel.Build => P.Build_Max_us);
         --  Closed before a first build, then open and closed with a first and a later pulse length.
         Builds  : constant Build_List :=
           ((Open => False, Pulse => 0),
            (Open => True, Pulse => P.Build_Pulse_First_us), (Open => False, Pulse => P.Build_Pulse_First_us),
            (Open => True, Pulse => P.Build_Pulse_us), (Open => False, Pulse => P.Build_Pulse_us));
         Found   : Boolean := False;
         Drawn   : Natural := 0;

         function Signed (Value : Integer) return String is
           (if Value < 0 then " " & Value'Image else Value'Image);

         procedure Compare
           (From    : Channel.Phase;
            Build   : Build_State;
            Slip    : Permille;
            Change  : Integer;
            Budget  : Microseconds;
            Window  : Microseconds;
            Time    : Microseconds;
            Enabled : Boolean;
            Run_On  : Microseconds;
            Elapsed : Microseconds;
            Stored  : Reading)
         is
            Time_After   : constant Microseconds :=
              (if Time > Microseconds'Last - Dt then Microseconds'Last else Time + Dt);
            Window_After : constant Microseconds :=
              (if Window > Microseconds'Last - Dt then Microseconds'Last else Window + Dt);
            S            : constant Channel.State :=
              After (From, Time, Budget, Change, Slip, Window, Build.Open, Build.Pulse, Enabled, Run_On, Elapsed,
                     Stored);
            Want         : constant Channel.Phase :=
              (if Enabled then Next_Phase (From, Slip, Change, Time_After, Budget) else Channel.Passive);
            Want_Time    : constant Microseconds := (if Want = From then Time_After else 0);
            Refill       : constant Boolean := Window_After >= P.Release_Window_us;
            Spent        : constant Microseconds :=
              (if Want = Channel.Release then Microseconds'Min (Budget, Dt) else 0);
            Want_Budget  : constant Microseconds := (if Refill then P.Release_Budget_us else Budget - Spent);
            Want_Window  : constant Microseconds := (if Refill then 0 else Window_After);
            Start_Run_On : constant Microseconds := (if From = Channel.Release then P.Pump_Run_On_us else Run_On);
            Want_Run_On  : constant Microseconds :=
              (if Want = Channel.Release then P.Pump_Run_On_us
               elsif Start_Run_On > Dt then Start_Run_On - Dt
               else 0);
            Want_Pump    : constant Boolean := Want = Channel.Release or else Want_Run_On > 0;
            Pulse_After  : constant Microseconds :=
              (if Elapsed > Microseconds'Last - Dt then Microseconds'Last else Elapsed + Dt);
            Goes_On      : constant Boolean := From = Channel.Build;
            Over         : constant Boolean :=
              Pulse_After >= (if Build.Open then Build.Pulse else P.Build_Pause_us);
            Want_Open    : constant Boolean := (if Goes_On then Build.Open /= Over else True);
            Want_Pulse   : constant Microseconds :=
              (if not Goes_On then P.Build_Pulse_First_us
               elsif Want_Open and then not Build.Open then P.Build_Pulse_us
               else Build.Pulse);
            Want_Elapsed : constant Microseconds := (if Goes_On and then not Over then Pulse_After else 0);
            Pulses_Fail  : constant Boolean :=
              Want = Channel.Build
              and then (S.Build_Open /= Want_Open or else S.Build_Pulse /= Want_Pulse
                        or else S.Pulse_Elapsed /= Want_Elapsed
                        or else S.Command.Inlet_Closed = Want_Open or else S.Command.Outlet_Open);
         begin
            if (S.Slip /= Slip or else S.Current /= Want or else S.Time_In_Phase /= Want_Time
                or else S.Release_Budget /= Want_Budget or else S.Window_Elapsed /= Want_Window
                or else S.Pump_Run_On /= Want_Run_On or else S.Pump_Request /= Want_Pump or else Pulses_Fail)
              and then not Found
            then
               Found := True;
               Check (False,
                      "channel: " & From'Image & " at" & Dt'Image & " us, enabled " & Enabled'Image
                      & ", with slip" & Slip'Image & ", speed change" & Signed (Change)
                      & ", budget" & Budget'Image & ", window" & Window'Image & ", time" & Time'Image
                      & ", build " & Build.Open'Image & " and pulse" & Build.Pulse'Image
                      & ", stored slip" & Stored.Slip'Image & " and acceleration" & Signed (Integer (Stored.Accel))
                      & " gives slip" & S.Slip'Image & ", " & S.Current'Image
                      & ", time" & S.Time_In_Phase'Image & ", budget" & S.Release_Budget'Image & " and window"
                      & S.Window_Elapsed'Image & " against " & Want'Image & ", time" & Want_Time'Image
                      & ", budget" & Want_Budget'Image & " and window" & Want_Window'Image
                      & "; run-on" & Start_Run_On'Image & " gives" & S.Pump_Run_On'Image & " and request "
                      & S.Pump_Request'Image & " against" & Want_Run_On'Image & " and " & Want_Pump'Image
                      & (if Pulses_Fail
                         then "; pulse time" & Elapsed'Image & " gives inlet open " & S.Build_Open'Image & ", pulse"
                              & S.Build_Pulse'Image & " and pulse time" & S.Pulse_Elapsed'Image & " against "
                              & Want_Open'Image & "," & Want_Pulse'Image & " and" & Want_Elapsed'Image
                              & ", with inlet valve closed " & S.Command.Inlet_Closed'Image & " and outlet open "
                              & S.Command.Outlet_Open'Image
                         else "")
                      & (if Drawn > 0 then "; drawn state" & Drawn'Image else ""));
            end if;
         end Compare;

         --  Compare from each start run-on time, and a build from each start
         --  pulse time at each of them. A release starts full alone. Each
         --  start state has the reading that Stored_Before gives.
         procedure Compare_Each_Run_On
           (From    : Channel.Phase;
            Build   : Build_State;
            Slip    : Permille;
            Change  : Integer;
            Budget  : Microseconds;
            Window  : Microseconds;
            Time    : Microseconds;
            Enabled : Boolean)
         is
            Run_Ons  : constant Time_List := (0, Dt, Dt + 1, P.Pump_Run_On_us);
            Length   : constant Microseconds := (if Build.Open then Build.Pulse else P.Build_Pause_us);
            Last     : constant Microseconds := (if Length > Dt then Length - Dt else 0);
            Steps    : constant Microseconds := (Length + Dt - 1) / Dt;
            Extras   : constant Time_List := ((if Last > 0 then Last - 1 else 0), Last, Microseconds'Last);
            Stored   : constant Reading := Stored_Before (Slip, Change);
         begin
            for Run_On of Run_Ons loop
               if From /= Channel.Release or else Run_On = 0 then
                  if From = Channel.Build then
                     for Step in 0 .. Steps - 1 loop
                        Compare (From, Build, Slip, Change, Budget, Window, Time, Enabled, Run_On, Step * Dt,
                                 Stored);
                     end loop;
                     for Elapsed of Extras loop
                        Compare (From, Build, Slip, Change, Budget, Window, Time, Enabled, Run_On, Elapsed, Stored);
                     end loop;
                  else
                     Compare (From, Build, Slip, Change, Budget, Window, Time, Enabled, Run_On, Time, Stored);
                  end if;
               end if;
            end loop;
         end Compare_Each_Run_On;

         --  Compares one step from each of Count states that a fixed sequence
         --  draws. Its seed differs at each loop period. Phase time, window
         --  time and a build's pulse time are whole loop periods, and one phase
         --  time in four lies anywhere under the longest time. Run-on time and
         --  budget are full values less whole loop periods. Half of the speed
         --  changes lie around both acceleration thresholds, and a quarter of
         --  the budgets around one loop period.
         --
         --  Stored slip and acceleration are drawn apart from the step's wheel
         --  speeds: half within two of a threshold or of zero, and half over
         --  their whole ranges.
         procedure Compare_Drawn (Count : Positive) is
            use type Interfaces.Unsigned_64;

            Seed : Interfaces.Unsigned_64 := 16#9E37_79B9_7F4A_7C15# + Interfaces.Unsigned_64 (Dt);

            --  Next value of the sequence, from 0 to Bound.
            function Draw (Bound : Natural) return Natural is
            begin
               Seed := Seed * 6_364_136_223_846_793_005 + 1_442_695_040_888_963_407;
               return Natural (Interfaces.Shift_Right (Seed, 33) mod Interfaces.Unsigned_64 (Bound + 1));
            end Draw;

            --  Whole loop periods in Length, drawn from none to one past it.
            function Periods_In (Length : Microseconds) return Microseconds is
              (Microseconds (Draw (Natural (Length / Dt) + 1)) * Dt);

            --  Value within two of Middle, kept from First to Last.
            function Around (Middle : Integer; First : Integer; Last : Integer) return Integer is
              (Integer'Max (First, Integer'Min (Last, Middle - 2 + Draw (4))));

            Top  : constant Integer := Integer (Permille'Last);
            Peak : constant Integer := Integer (Acceleration'Last);
         begin
            for Sample in 1 .. Count loop
               declare
                  From    : constant Channel.Phase := Channel.Phase'Val (Draw (3));
                  Enabled : constant Boolean := Draw (7) > 0;
                  Build   : constant Build_State := Builds (Draw (Builds'Length - 1) + 1);
                  Slip    : constant Permille := Permille (Draw (1_000));
                  Near    : constant Boolean := Draw (1) = 0;
                  Low     : constant Integer := (if Near then Falling - 2 else -Fastest);
                  High    : constant Integer :=
                    Integer'Min (Wheel_At (Slip), (if Near then Rising + 2 else Fastest));
                  Change  : constant Integer := Low + Draw (High - Low);
                  Spent   : constant Microseconds := Periods_In (P.Release_Budget_us);
                  Budget  : constant Microseconds :=
                    (if Draw (3) = 0 then Microseconds (Draw (Natural (2 * Dt)))
                     elsif Spent >= P.Release_Budget_us then 0
                     else P.Release_Budget_us - Spent);
                  Window  : constant Microseconds := Periods_In (P.Release_Window_us);
                  Time    : constant Microseconds :=
                    (if Draw (3) = 0 then Periods_In (Microseconds'Last - 2 * Dt) else Periods_In (Limit (From)));
                  Ran     : constant Microseconds := Periods_In (P.Pump_Run_On_us);
                  Run_On  : constant Microseconds :=
                    (if From = Channel.Release or else Ran >= P.Pump_Run_On_us then 0
                     else P.Pump_Run_On_us - Ran);
                  Length  : constant Microseconds := (if Build.Open then Build.Pulse else P.Build_Pause_us);
                  Elapsed : constant Microseconds :=
                    (if From = Channel.Build then Microseconds (Draw (Natural ((Length + Dt - 1) / Dt) - 1)) * Dt
                     else Time);
                  Was_Slip : constant Permille :=
                    (case Draw (3) is
                        when 0 => Permille (Around (Integer (T.Slip_Recover), 0, Top)),
                        when 1 => Permille (Around (Integer (T.Slip_Release), 0, Top)),
                        when others => Permille (Draw (Top)));
                  Was_Accel : constant Acceleration :=
                    (case Draw (5) is
                        when 0 => Acceleration (Around (-Integer (T.Decel_Threshold), -Peak, Peak)),
                        when 1 => Acceleration (Around (Integer (T.Reaccel_Threshold), -Peak, Peak)),
                        when 2 => Acceleration (Around (0, -Peak, Peak)),
                        when others => Acceleration (Draw (2 * Peak) - Peak));
               begin
                  Drawn := Sample;
                  Compare (From, Build, Slip, Change, Budget, Window, Time, Enabled, Run_On, Elapsed,
                           (Slip => Was_Slip, Accel => Was_Accel));
               end;
            end loop;
            Drawn := 0;
         end Compare_Drawn;
      begin
         for Enabled in Boolean loop
            for From in Channel.Phase loop
               for Build of Builds loop
                  for Slip of Slips loop
                     for Change of Changes loop
                        --  A wheel has not gained more speed than it has.
                        if Change <= Wheel_At (Slip) then
                           for Budget of Budgets loop
                              for Window of Windows loop
                                 for Periods in 0 .. Limit (From) / Dt loop
                                    Compare_Each_Run_On
                                      (From, Build, Slip, Change, Budget, Window, Periods * Dt, Enabled);
                                 end loop;
                                 Compare_Each_Run_On
                                   (From, Build, Slip, Change, Budget, Window, Microseconds'Last, Enabled);
                              end loop;
                           end loop;
                        end if;
                     end loop;
                  end loop;
               end loop;
            end loop;
         end loop;
         Compare_Drawn (2_000_000);
      end Sweep;
   begin
      if not Sweep_Only then
         Check (After (Channel.Hold, 0, 0, Slip => T.Slip_Recover).Slip = T.Slip_Recover,
                "channel: a set wheel speed reads its slip");
         Check (After (Channel.Hold, 0, 0, Rising).Accel = T.Reaccel_Threshold,
                "channel: a set speed change reads the re-acceleration threshold");
         Check (After (Channel.Build, 0, 0, Falling).Accel = -T.Decel_Threshold,
                "channel: a set speed change reads the deceleration threshold");
         Check (After (Channel.Passive, 0, 0).Current = Channel.Hold,
                "channel: a passive channel enters hold for slip on a spent budget");
         Check (After (Channel.Hold, 0, 0, Rising, T.Slip_Recover).Current = Channel.Build,
                "channel: a hold builds at the recover threshold while its wheel re-accelerates");
         Check (After (Channel.Hold, 0, 0, Slip => T.Slip_Recover + 1).Current = Channel.Hold,
                "channel: a hold lasts above the recover threshold");
         Check (After (Channel.Hold, P.Hold_Max_us - 2 * Dt, 0).Current = Channel.Hold,
                "channel: a hold lasts to its limit on a spent budget");
         Check (After (Channel.Hold, P.Hold_Max_us - Dt, 0).Current = Channel.Build,
                "channel: a hold at its limit builds on a spent budget");
         Check (After (Channel.Hold, P.Hold_Max_us - Dt, Dt).Current = Channel.Release,
                "channel: a hold at its limit releases with one release step left");
         Check (After (Channel.Hold, P.Hold_Max_us, 0, Rising).Current = Channel.Hold,
                "channel: a hold lasts past its limit while its wheel re-accelerates");
         Check (After (Channel.Hold, P.Hold_Max_us, Dt, Rising).Current = Channel.Hold,
                "channel: a hold with a release step left lasts past its limit while its wheel re-accelerates");
         Check (After (Channel.Hold, P.Hold_Max_us, 0, Rising, Mid_Slip).Current = Channel.Hold,
                "channel: a hold between its slip thresholds lasts past its limit while its wheel re-accelerates");
         Check (After (Channel.Hold, 0, 0, Window => P.Release_Window_us - 2 * Dt).Release_Budget = 0,
                "channel: a hold on a spent budget has none of it one step before its window ends");
         Check (After (Channel.Hold, 0, 0, Window => P.Release_Window_us - Dt).Release_Budget = P.Release_Budget_us,
                "channel: a hold on a spent budget has its budget again when its window ends");
         Check (After (Channel.Hold, 0, 0, Window => P.Release_Window_us - Dt).Window_Elapsed = 0,
                "channel: a hold's release window starts again when its budget is refilled");
         Check (After (Channel.Hold, 0, 0, Window => P.Release_Window_us).Release_Budget = P.Release_Budget_us,
                "channel: a hold on a spent budget has its budget again past its window's end");
         Check (After (Channel.Hold, 0, 0).Window_Elapsed = Dt,
                "channel: a release window counts one loop period at each step");
         Check (After (Channel.Hold, 0, 3 * Dt, Slip => Mid_Slip).Release_Budget = 3 * Dt,
                "channel: a hold within its window leaves its budget as it was");
         Check (After (Channel.Release, 0, 3 * Dt).Release_Budget = 2 * Dt,
                "channel: a release step within its window draws one loop period from its budget");
         Check (After (Channel.Release, 0, 3 * Dt, Window => P.Release_Window_us - Dt).Release_Budget
                = P.Release_Budget_us,
                "channel: a release step at its window's end has its budget full");
         Check (After (Channel.Release, 0, 0).Current = Channel.Hold,
                "channel: a release on a spent budget ends in hold");
         Check (After (Channel.Release, 0, 2 * Dt).Pump_Run_On = P.Pump_Run_On_us,
                "channel: a release keeps its pump run-on time full");
         Check (After (Channel.Release, 0, 0).Pump_Run_On = P.Pump_Run_On_us - Dt,
                "channel: pump run-on time is one loop period less on the step after a release");
         Check (After (Channel.Release, 0, 0).Pump_Request,
                "channel: a hold after a release requests the pump");
         Check (not After (Channel.Hold, 0, 0).Pump_Request,
                "channel: a hold with no pump run-on time left requests no pump");
         Check (not After (Channel.Build, 0, 0).Pump_Request,
                "channel: a build with no pump run-on time left requests no pump");
         Check (not After (Channel.Passive, 0, 0, Slip => 0).Pump_Request,
                "channel: a passive step with no pump run-on time left requests no pump");
         Check (Run_On_Steps (P.Pump_Run_On_us) = Natural ((P.Pump_Run_On_us - 1) / Dt),
                "channel: a pump request lasts its run-on time less one loop period after a release");
         Check (Run_On_Steps (P.Pump_Run_On_us + 1) = Natural (P.Pump_Run_On_us / Dt),
                "channel: a run-on time one microsecond past whole loop periods adds one request step");
         Check (Run_On_Steps (Dt) = 0,
                "channel: a run-on time of one loop period ends its request with its release");
         Check (Run_On_Steps (0) = 0,
                "channel: no run-on time ends its request with its release");
         Check (Release_Run_On (P.Pump_Run_On_us + 1) = P.Pump_Run_On_us + 1,
                "channel: a release step sets its own run-on time");
         Check (Run_On_After (P.Pump_Run_On_us, 4_000) = P.Pump_Run_On_us - 4_000,
                "channel: run-on time falls by its own loop period");
         Check (not After_Init.Pump_Request,
                "channel: a passive step after Init requests no pump");
         declare
            S : Channel.State;
         begin
            Channel.Init (S, P);
            Check (S.Pump_Run_On = 0, "channel: Init leaves no pump run-on time");
         end;
         Check (After (Channel.Release, 0, 0, Enabled => False).Pump_Request,
                "channel: a disabled step requests the pump while run-on time is left");
         Check (After (Channel.Release, 0, 0, Enabled => False).Pump_Run_On = P.Pump_Run_On_us - Dt,
                "channel: a disabled step lowers pump run-on time by one loop period");
         Check (After (Channel.Release, 0, 0, Window => P.Release_Window_us - Dt).Pump_Run_On = P.Pump_Run_On_us - Dt,
                "channel: a step that ends its release window lowers pump run-on time by one loop period");
         Check (After (Channel.Build, P.Build_Max_us - 2 * Dt, 0).Current = Channel.Build,
                "channel: a build on a spent budget lasts to its limit through slip");
         Check (After (Channel.Build, 0, 0).Command.Inlet_Closed,
                "channel: a build on a spent budget closes its inlet after a pulse");
         Check (After (Channel.Build, 0, Dt).Current = Channel.Hold,
                "channel: a build ends for slip with one release step left");
         Check (After (Channel.Build, 0, 0, Falling).Current = Channel.Hold,
                "channel: a build on a spent budget ends when its wheel decelerates");
         Check (After (Channel.Build, P.Build_Max_us - Dt, 0).Current = Channel.Passive,
                "channel: a build on a spent budget goes passive at its limit");
         Check (After (Channel.Build, P.Build_Max_us - Dt, 0).Release_Budget = 0,
                "channel: a build on a spent budget that goes passive keeps it spent");
         Check (After (Channel.Hold, 0, 0, Enabled => False).Release_Budget = 0,
                "channel: a channel disabled on a spent budget keeps it spent");
         Check (After (Channel.Passive, 0, 0, Window => P.Release_Window_us - Dt, Enabled => False).Release_Budget
                = P.Release_Budget_us,
                "channel: a disabled channel has its budget again at its window's end");
         Check (After_Window (Off_Grid - 1 - Dt, Off_Grid).Release_Budget = 0
                and then After_Window (Off_Grid - 1 - Dt, Off_Grid).Window_Elapsed = Off_Grid - 1,
                "channel: a window that is no multiple of the loop period keeps a spent budget one step"
                & " before its end");
         Check (After_Window (Off_Grid - 1, Off_Grid).Release_Budget = P.Release_Budget_us
                and then After_Window (Off_Grid - 1, Off_Grid).Window_Elapsed = 0,
                "channel: a window that is no multiple of the loop period has its budget again at its end");
         --  Whole builds at each loop period, from no pump run-on and budget and
         --  from both left, on a wheel at the reference and at the recover slip.
         declare
            Periods : constant array (1 .. 4) of Microseconds := (Dt, 1_000, 3_000, 4_500);
         begin
            for Period of Periods loop
               for Loaded in Boolean loop
                  for Slipping in Boolean loop
                     declare
                        Fault : constant Natural :=
                          Pulse_Fault (Period, (if Loaded then P.Pump_Run_On_us else 0),
                                       (if Loaded then P.Release_Budget_us else 0),
                                       (if Slipping then T.Slip_Recover else 0));
                     begin
                        Check (Fault = 0,
                               "channel: a build" & (if Loaded then " with pump run-on and budget left" else "")
                               & (if Slipping then " at the recover slip" else "")
                               & " pulses its inlet open as D7 says at" & Period'Image & " us, step" & Fault'Image);
                     end;
                  end loop;
               end loop;
            end loop;
         end;
      end if;
      Sweep;
   end Channel_Check;

   --  The example vehicle at another loop period.
   function At_Period (Period : Microseconds) return Antilock.Parameters.Set is
      Q : Antilock.Parameters.Set := P;
   begin
      Q.Loop_Period_us := Period;
      return Q;
   end At_Period;

   --  Checks one update of the reference at named inputs of wheel speed,
   --  previous value and measured acceleration.
   procedure Reference_Check is
      package Reference renames Antilock.Reference;

      Braking   : constant Acceleration := -20_000;
      Under_Cap : constant Acceleration := -(P.Max_Vehicle_Decel / 2);
      Drop      : constant Speed := Reference.Max_Drop (Braking, P);
   begin
      Check (Reference.Update (10_000, 12_000, Braking, P) = 12_000,
             "reference: a faster wheel sets it");
      Check (Reference.Update (10_000, 0, Braking, P) = 10_000 - Drop,
             "reference: it falls by its largest drop with every wheel below it");
      Check (Drop > 1 and then Reference.Update (Drop - 1, 0, Braking, P) = 0,
             "reference: its ramp stops at zero");
      Check (Reference.Update (10_000, 10_000 - Drop + 1, Braking, P) = 10_000 - Drop + 1,
             "reference: a wheel above its ramp sets it");
      Check (Reference.Max_Drop (0, P) > 0
             and then Reference.Update (10_000, 0, 0, P) = 10_000 - Reference.Max_Drop (0, P),
             "reference: it falls by its margin with no measured deceleration");
      Check (Reference.Update (10_000, 0, 5_000, P) = 10_000 - Reference.Max_Drop (0, P),
             "reference: it falls by its margin while the vehicle speeds up");
      Check (Reference.Update (Drop - 1, 1, Braking, P) = 1,
             "reference: a wheel above a ramp that stopped at zero sets it");
      Check (Reference.Update (P.Speed_Floor + 1, 0, Braking, P) = P.Speed_Floor + 1 - Drop,
             "reference: it falls past the speed floor");
      Check (Reference.Update (10_000, 0, Under_Cap, P) = 10_000 - Reference.Max_Drop (Under_Cap, P),
             "reference: it falls by its drop under the deceleration cap");
      Check (Reference.Update (10_000, 0, Acceleration'Last, P) = 10_000 - Reference.Max_Drop (0, P),
             "reference: it falls by its margin at the largest forward reading");
      Check (Reference.Update (Speed'Last, 0, Braking, P) = Speed'Last - Drop,
             "reference: it falls by its largest drop from the largest speed");
      Check (Reference.Max_Drop (Under_Cap, P)
             = Speed ((Integer (-Under_Cap) + Integer (P.Decel_Margin)) * Integer (P.Loop_Period_us) / 1_000_000),
             "reference: its drop under the cap is the measured deceleration plus its margin");
      Check (Drop
             = Speed ((Integer (P.Max_Vehicle_Decel) + Integer (P.Decel_Margin))
                      * Integer (P.Loop_Period_us) / 1_000_000),
             "reference: its drop at the cap is the cap plus its margin");
   end Reference_Check;

   --  Center of gravity height in load scenarios, m.
   Raised_CG : constant Float := 0.65;

begin
   Ada.Directories.Create_Path ("out");
   Released_Check;
   Load_Check;
   Sensor_Check;
   Channel_Check (P);
   Channel_Check (At_Period (3_000), Sweep_Only => True);
   Channel_Check (At_Period (4_510), Sweep_Only => True);
   Reference_Check;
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
