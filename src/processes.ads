--  The few things thalweg needs from the operating system
package Processes is

   type Id is range -1 .. 2 ** 31 - 1;
   None : constant Id := -1;

   function Start (Command : String) return Id;  --  through /bin/sh

   --  Collect finished children. Done is None if there are no more, Good is whether it exited with 0.
   procedure Collect (Done : out Id; Good : out Boolean);

   function Parent return Id;

end Processes;
