with GNAT.OS_Lib;  use GNAT.OS_Lib;
with Interfaces.C; use Interfaces.C;

package body Processes is

   function Start (Command : String) return Id is
      Dash_C : aliased String := "-c";
      Text   : aliased String := Command;
   begin
      return Id (Pid_To_Integer (Non_Blocking_Spawn
        ("/bin/sh", [Dash_C'Unchecked_Access, Text'Unchecked_Access])));
   end Start;

   procedure Collect (Done : out Id; Good : out Boolean) is
      function waitpid (Pid : int; Status : access int; Options : int) return int with Import, Convention => C;
      No_Hang : constant := 1;
      Status  : aliased int := 0;
   begin
      Done := Id (int'Max (-1, waitpid (-1, Status'Access, No_Hang)));
      if Done = 0 then
         Done := None;
      end if;
      Good := Status = 0;
   end Collect;

   function Parent return Id is
      function getppid return int with Import, Convention => C;
   begin
      return Id (getppid);
   end Parent;

end Processes;
