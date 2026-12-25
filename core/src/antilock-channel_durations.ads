--  Durations of D7, D11 and D12 of DESIGN.md, proved from the contracts of
--  Antilock.Channel by a count of steps (D21). Each one is a claim on a run: a
--  list of states whose first meets the postcondition of Init, where each later
--  one meets that of Step from the state before it.
with Antilock.Units; use Antilock.Units;
with Antilock.Parameters;
with Antilock.Channel;

package Antilock.Channel_Durations with Pure, SPARK_Mode, Ghost, Always_Terminates is
   use type Channel.Phase;

   subtype Wide is Long_Long_Integer;

   --  Time that any count of steps takes, at the longest loop period too.
   subtype Total is Wide range 0 .. 2**46;

   --  What a step is given.
   type Step_Input is record
      New_Speed : Speed := 0;
      C         : Channel.Context;
   end record;

   type Input_List is array (Natural range <>) of Step_Input;
   type State_List is array (Natural range <>) of Channel.State;
   type Total_List is array (Natural range <>) of Total;

   --  Whether S is a run on Inputs. State I is one that step I may leave, and
   --  state 0 one that Init may leave.
   function Is_Run (S : State_List; Inputs : Input_List; P : Parameters.Set) return Boolean is
     (S'First = 0 and then Inputs'First = 1 and then Inputs'Last >= 1 and then S'Last = Inputs'Last
      and then Channel.Started (S (0), P)
      and then (for all I in Inputs'Range =>
                  Channel.Stepped (S (I - 1), S (I), Inputs (I).New_Speed, Inputs (I).C, P)))
   with Pre => Parameters.Valid (P);

   --  Release time of one step that leaves S: a release step counts as one whole
   --  loop period.
   function Release_Time (S : Channel.State; P : Parameters.Set) return Total is
     (if S.Current = Channel.Release then Wide (P.Loop_Period_us) else 0);

   --  Whether Released (I) is the release time of a run's first I steps.
   function Is_Release_Time (Released : Total_List; S : State_List; P : Parameters.Set) return Boolean is
     (Released (0) = 0
      and then (for all I in 1 .. S'Last => Released (I) = Released (I - 1) + Release_Time (S (I), P)))
   with Pre => S'First = 0 and then S'Last >= 1
               and then Released'First = 0 and then Released'Last = S'Last;

   --  Time that the steps after step First take, up to step Last.
   function Time (First, Last : Natural; P : Parameters.Set) return Wide is
     (Wide (Last - First) * Wide (P.Loop_Period_us))
   with Pre => First <= Last;

   --  Whether step I starts a pulse or a pause: it starts a build, or it opens
   --  or closes the inlet of one that goes on.
   function Turns (S : State_List; I : Positive) return Boolean is
     (S (I).Current = Channel.Build
      and then (S (I - 1).Current /= Channel.Build or else S (I).Build_Open /= S (I - 1).Build_Open))
   with Pre => S'First = 0 and then I <= S'Last;

   --  Length of the pulse or the pause that step I starts.
   function Length (S : State_List; I : Positive; P : Parameters.Set) return Wide is
     (Wide (if S (I - 1).Current /= Channel.Build then P.Build_Pulse_First_us
            elsif S (I).Build_Open then P.Build_Pulse_us
            else P.Build_Pause_us))
   with Pre => S'First = 0 and then I <= S'Last;

   --  Each list of inputs has a run, made by Channel.Init and Channel.Step, so
   --  the claims below cover each list.
   procedure Make_Run
     (S : in out State_List; Released : in out Total_List; Inputs : Input_List; P : Parameters.Set)
     with Pre  => Parameters.Valid (P) and then Inputs'First = 1 and then Inputs'Last >= 1
                  and then S'First = 0 and then S'Last = Inputs'Last
                  and then Released'First = 0 and then Released'Last = Inputs'Last,
          Post => Is_Run (S, Inputs, P) and then Is_Release_Time (Released, S, P);

   --  A run starts passive, with both valves at rest and no pump request.
   procedure Check_Start (S : State_List; Inputs : Input_List; P : Parameters.Set)
     with Pre  => Parameters.Valid (P) and then Is_Run (S, Inputs, P),
          Post => S (0).Current = Channel.Passive
                  and then not S (0).Command.Inlet_Closed and then not S (0).Command.Outlet_Open
                  and then not S (0).Pump_Request;

   --  D11: after a release's last step, First, its pump request lasts
   --  Pump_Run_On_us less one loop period, rounded up to a whole loop period.
   --  Until the next release, a channel requests the pump while its steps after
   --  First take less than Pump_Run_On_us, and at no later step.
   procedure Check_Request_Length
     (S : State_List; Inputs : Input_List; P : Parameters.Set; First, Last : Positive)
     with Pre  => Parameters.Valid (P) and then Is_Run (S, Inputs, P)
                  and then First < Last and then Last <= S'Last
                  and then S (First).Current = Channel.Release
                  and then (for all I in First + 1 .. Last => S (I).Current /= Channel.Release),
          Post => S (Last).Pump_Request = (Time (First, Last, P) < Wide (P.Pump_Run_On_us));

   --  D11: a channel requests no pump before its first release.
   procedure Check_No_Request (S : State_List; Inputs : Input_List; P : Parameters.Set; Last : Positive)
     with Pre  => Parameters.Valid (P) and then Is_Run (S, Inputs, P) and then Last <= S'Last
                  and then (for all I in 1 .. Last => S (I).Current /= Channel.Release),
          Post => not S (Last).Pump_Request;

   --  D7: a pulse or a pause of a build that goes on lasts its length, rounded
   --  up to a whole loop period. Step First starts it. The inlet then stays as
   --  it is while steps after First take less than that length, and turns at
   --  the next step, which is the last one that this claim is on. Its valve is
   --  open in a pulse and closed in a pause, and a build starts with a pulse.
   --  Last can be First, so a build of one step has this claim too.
   procedure Check_Pulse_Length
     (S : State_List; Inputs : Input_List; P : Parameters.Set; First, Last : Positive)
     with Pre  => Parameters.Valid (P) and then Is_Run (S, Inputs, P)
                  and then First <= Last and then Last <= S'Last
                  and then Turns (S, First)
                  and then (for all I in First .. Last => S (I).Current = Channel.Build)
                  and then (if First < Last then Time (First, Last - 1, P) < Length (S, First, P)),
          Post => S (Last).Build_Open = (if Time (First, Last, P) < Length (S, First, P)
                                         then S (First).Build_Open else not S (First).Build_Open)
                  and then (if S (First - 1).Current /= Channel.Build then S (First).Build_Open)
                  and then S (First).Command.Inlet_Closed = not S (First).Build_Open
                  and then S (Last).Command.Inlet_Closed = not S (Last).Build_Open;

   --  D12: over any interval of one window's length, release time is at most
   --  twice the budget. That interval has each step after First that starts
   --  within it, and Last is one of them.
   procedure Check_Release_Bound
     (S : State_List; Released : Total_List; Inputs : Input_List; P : Parameters.Set;
      First : Natural; Last : Positive)
     with Pre  => Parameters.Valid (P) and then Is_Run (S, Inputs, P)
                  and then Released'First = 0 and then Released'Last = S'Last
                  and then Is_Release_Time (Released, S, P)
                  and then First < Last and then Last <= S'Last
                  and then Time (First, Last - 1, P) < Wide (P.Release_Window_us),
          Post => Released (Last) - Released (First) <= 2 * Wide (P.Release_Budget_us);

end Antilock.Channel_Durations;
