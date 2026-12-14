--  A longitudinal vehicle for the host checks: four wheels on a Burckhardt
--  tire curve, calipers behind two-valve channels with first-order pressure
--  dynamics, tooth-edge sensors, and the longitudinal accelerometer. Wheel
--  load follows pitch transfer and a road profile where a scenario sets them.
with Antilock.Units;
with Antilock.Wheel;
with Antilock.Controller;

package Plant is

   use Antilock.Controller;

   type Surface is (Dry_Asphalt, Wet_Asphalt, Snow, Ice);
   type Surfaces is array (Wheel_Position) of Surface;

   type Wheel_Model is record
      Omega     : Float := 0.0;
      Angle     : Float := 0.0;
      Pressure  : Float := 0.0;
      Last_Edge : Float := 0.0;
      Period    : Float := 0.0;
      Road      : Surface := Dry_Asphalt;
   end record;

   type Wheel_Models is array (Wheel_Position) of Wheel_Model;

   --  A stretch of road that changes wheel load. Over a crest each wheel
   --  has Depth times its load, pitch transfer included. Over washboard
   --  that fraction swings by Depth about one, once per Wavelength. Start
   --  is the position of the front axle where the stretch begins, and an
   --  axle is over it for Length.
   type Profile_Kind is (Level, Crest, Washboard);

   type Profile is record
      Kind       : Profile_Kind := Level;
      Start      : Float := 0.0;
      Length     : Float := 0.0;
      Depth      : Float := 1.0;
      Wavelength : Float := 1.0;
   end record;

   --  SI units: kg, m, kg m2, N m per kPa, s, N. The brake gains are those of
   --  a two-piston front caliper and a single-piston rear caliper on
   --  280 mm rotors with a pad friction of 0.4. A CG_Height of zero gives no
   --  pitch load transfer. Transfer is load moved from rear axle to front.
   --  Accel_Gain scales the accelerometer's reading, and one is a true sensor.
   type Vehicle is record
      Mass        : Float := 1_800.0;
      Radius      : Float := 0.393;
      Inertia     : Float := 2.0;
      Front_Gain  : Float := 0.25;
      Rear_Gain   : Float := 0.125;
      Front_Share : Float := 0.55;
      Tau_Build   : Float := 0.08;
      Tau_Release : Float := 0.05;
      Teeth       : Float := 48.0;
      CG_Height   : Float := 0.0;
      Wheelbase   : Float := 2.65;
      Tau_Pitch   : Float := 0.1;
      Accel_Gain  : Float := 1.0;
      Terrain     : Profile;
      Transfer    : Float := 0.0;
      Speed       : Float := 0.0;
      Position    : Float := 0.0;
      Accel       : Float := 0.0;
      Time        : Float := 0.0;
      Wheels      : Wheel_Models;
   end record;

   --  The tire friction coefficient of a surface at a longitudinal slip.
   function Mu (Road : Surface; Slip : Float) return Float;

   --  The vehicle rolling at Speed with every wheel turning freely and the
   --  sensors warm.
   procedure Init (V : in out Vehicle; Speed : Float; Roads : Surfaces);

   --  One integration step under the master cylinder pressure and the
   --  valve commands.
   procedure Integrate (V : in out Vehicle; Master_kPa : Float; Valves : Commands; Dt : Float);

   function Sample_Of (V : Vehicle; W : Wheel_Position) return Antilock.Wheel.Sample;

   function Longitudinal_Accel (V : Vehicle) return Antilock.Units.Acceleration;

   --  The speed of a wheel's contact patch, m/s.
   function Wheel_Speed (V : Vehicle; W : Wheel_Position) return Float;

   --  The fraction of its load that the road profile leaves a wheel.
   function Load_Fraction (V : Vehicle; W : Wheel_Position) return Float;

   --  The normal load of a wheel, N.
   function Normal_Load (V : Vehicle; W : Wheel_Position) return Float;

end Plant;
