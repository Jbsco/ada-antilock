--  Each record type of the core with the values that its components take where
--  nothing sets them. GNATprove checks a default only where code evaluates it.
with Antilock.Channel;
with Antilock.Controller;
with Antilock.Parameters;
with Antilock.Wheel;

package Antilock.Defaults with Pure, SPARK_Mode, Ghost is

   Sample     : constant Antilock.Wheel.Sample := Antilock.Wheel.Sample'(others => <>);
   Command    : constant Antilock.Channel.Valve_Command := Antilock.Channel.Valve_Command'(others => <>);
   Context    : constant Antilock.Channel.Context := Antilock.Channel.Context'(others => <>);
   Of_Channel : constant Antilock.Channel.State := Antilock.Channel.State'(others => <>);
   Inputs     : constant Antilock.Controller.Inputs := Antilock.Controller.Inputs'(others => <>);
   Outputs    : constant Antilock.Controller.Outputs := Antilock.Controller.Outputs'(others => <>);
   State      : constant Antilock.Controller.State := Antilock.Controller.State'(others => <>);
   Thresholds : constant Antilock.Parameters.Thresholds := Antilock.Parameters.Thresholds'(others => <>);
   Set        : constant Antilock.Parameters.Set := Antilock.Parameters.Set'(others => <>);

end Antilock.Defaults;
