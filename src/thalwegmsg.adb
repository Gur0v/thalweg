--  Tell thalweg what to do, or list the windows
with Ada.Command_Line;      use Ada.Command_Line;
with Ada.Streams;           use Ada.Streams;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;           use Ada.Text_IO;
with GNAT.Sockets;          use GNAT.Sockets;
with Messages;

procedure Thalwegmsg is

   procedure List is
      F : File_Type;
   begin
      Open (F, In_File, Messages.State_File);
      Skip_Line (F);
      while not End_Of_File (F) loop
         Put_Line (Get_Line (F));
      end loop;
      Close (F);
   end List;

   procedure Send (Text : String) is
      Checked : constant Messages.Message := Messages.Parse (Text) with Unreferenced;
      Data    : Stream_Element_Array (1 .. Text'Length);
      Last    : Stream_Element_Offset;
      Socket  : Socket_Type;
      To      : aliased Sock_Addr_Type := Unix_Socket_Address (Messages.Socket_File);
   begin
      for I in Data'Range loop
         Data (I) := Character'Pos (Text (Text'First + Integer (I) - 1));
      end loop;
      Create_Socket (Socket, Family_Unix, Socket_Datagram);
      Send_Socket (Socket, Data, Last, To'Access);
   end Send;

   Text : Unbounded_String;
begin
   if Argument_Count = 0 then
      List;
      return;
   end if;
   for I in 1 .. Argument_Count loop
      Append (Text, (if I = 1 then "" else " ") & Argument (I));
   end loop;
   Send (To_String (Text));
exception
   when Constraint_Error =>
      Put_Line (Standard_Error, "usage: thalwegmsg [COMMAND]");
      Put_Line (Standard_Error, "Without a command: list windows as ID WORKSPACE KIND APP. KIND is");
      Put_Line (Standard_Error, "t(iled), f(loating) or s(cratchpad), WORKSPACE is 0 for a hidden one.");
      Put_Line (Standard_Error, "Commands: go-to N, send N, send ID N, focus SIDE, move SIDE, focus-parent,");
      Put_Line (Standard_Error, "focus-layer, focus-next, split horizontal|vertical, toggle-split,");
      Put_Line (Standard_Error, "toggle-floating, fullscreen, close, stash, show-stashed, restart");
      Set_Exit_Status (2);
   when Name_Error | Socket_Error =>
      Put_Line (Standard_Error, "thalwegmsg: thalweg is not running");
      Set_Exit_Status (1);
end Thalwegmsg;
