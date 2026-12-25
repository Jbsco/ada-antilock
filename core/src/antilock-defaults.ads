--  A constant of each type that a specification of the core declares. Its proof
--  shows that the type has a value, which GNATprove assumes of an input. A constant
--  of a record type takes the values that its components have where nothing sets
--  them: GNATprove checks a default only where code evaluates it.
with Antilock.Channel;
with Antilock.Channel_Durations;
with Antilock.Channel_Rules;
with Antilock.Controller;
with Antilock.Parameters;
with Antilock.Reference;
with Antilock.Units;
with Antilock.Wheel;

package Antilock.Defaults with Pure, SPARK_Mode, Ghost is

   Sample     : constant Antilock.Wheel.Sample := Antilock.Wheel.Sample'(others => <>);
   Command    : constant Antilock.Channel.Valve_Command := Antilock.Channel.Valve_Command'(others => <>);
   Context    : constant Antilock.Channel.Context := Antilock.Channel.Context'(others => <>);
   Of_Channel : constant Antilock.Channel.State := Antilock.Channel.State'(others => <>);
   Step_Input : constant Antilock.Channel_Durations.Step_Input := Antilock.Channel_Durations.Step_Input'(others => <>);
   Inputs     : constant Antilock.Controller.Inputs := Antilock.Controller.Inputs'(others => <>);
   Outputs    : constant Antilock.Controller.Outputs := Antilock.Controller.Outputs'(others => <>);
   State      : constant Antilock.Controller.State := Antilock.Controller.State'(others => <>);
   Thresholds : constant Antilock.Parameters.Thresholds := Antilock.Parameters.Thresholds'(others => <>);
   Set        : constant Antilock.Parameters.Set := Antilock.Parameters.Set'(others => <>);

   Speed          : constant Antilock.Units.Speed := Antilock.Units.Speed'First;
   Acceleration   : constant Antilock.Units.Acceleration := Antilock.Units.Acceleration'First;
   Permille       : constant Antilock.Units.Permille := Antilock.Units.Permille'First;
   Pressure       : constant Antilock.Units.Pressure := Antilock.Units.Pressure'First;
   Microseconds   : constant Antilock.Units.Microseconds := Antilock.Units.Microseconds'First;
   Millivolts     : constant Antilock.Units.Millivolts := Antilock.Units.Millivolts'First;
   Tooth_Count    : constant Antilock.Units.Tooth_Count := Antilock.Units.Tooth_Count'First;
   Circumference  : constant Antilock.Units.Circumference := Antilock.Units.Circumference'First;
   Map_Index      : constant Antilock.Units.Map_Index := Antilock.Units.Map_Index'First;
   Active_Map     : constant Antilock.Units.Active_Map := Antilock.Units.Active_Map'First;
   Wheel_Wide     : constant Antilock.Wheel.Wide := 0;
   Reference_Wide : constant Antilock.Reference.Wide := 0;
   Ramp_Rate      : constant Antilock.Reference.Ramp_Rate := Antilock.Reference.Ramp_Rate'First;
   Map_Table      : constant Antilock.Parameters.Map_Table := (others => (others => <>));
   Phase          : constant Antilock.Channel.Phase := Antilock.Channel.Phase'First;
   Rules_Wide     : constant Antilock.Channel_Rules.Wide := 0;
   Durations_Wide : constant Antilock.Channel_Durations.Wide := 0;
   Total          : constant Antilock.Channel_Durations.Total := Antilock.Channel_Durations.Total'First;
   Input_List     : constant Antilock.Channel_Durations.Input_List := (1 => (others => <>));
   State_List     : constant Antilock.Channel_Durations.State_List := (0 => (others => <>));
   Total_List     : constant Antilock.Channel_Durations.Total_List := (0 => 0);
   Wheel_Position : constant Antilock.Controller.Wheel_Position := Antilock.Controller.Wheel_Position'First;
   Fault_Kind     : constant Antilock.Controller.Fault_Kind := Antilock.Controller.Fault_Kind'First;
   Samples        : constant Antilock.Controller.Samples := (others => (others => <>));
   Speeds         : constant Antilock.Controller.Speeds := (others => Antilock.Units.Speed'First);
   Commands       : constant Antilock.Controller.Commands := (others => (others => <>));
   Channel_States : constant Antilock.Controller.Channel_States := (others => (others => <>));

end Antilock.Defaults;
