--  What thalweg and thalwegmsg tell each other
with Ada.Environment_Variables;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Binds;

package Messages is

   --  One line per window, the one with focus first: identifier, workspace, kind and app.
   --  The first line of the file is the workspace in view and the process that started
   --  thalweg, which stays the same through restarts but not from one session to the next.
   State_File : constant String :=
     Ada.Environment_Variables.Value ("XDG_RUNTIME_DIR", "/tmp") & "/thalweg-"
     & Ada.Environment_Variables.Value ("WAYLAND_DISPLAY", "none");
   Socket_File : constant String := State_File & ".sock";

   Longest : constant := 64;  --  a window identifier has at most 32 characters

   type Message is record
      Bind   : Binds.Key_Bind;
      Window : Unbounded_String;  --  for Send_To: which one, or empty for what has focus
   end record;

   --  "fullscreen", "focus left", "send 3", "send IDENTIFIER 3", or just "3" to go there.
   --  Raises Constraint_Error for anything else.
   function Parse (Text : String) return Message;

end Messages;
