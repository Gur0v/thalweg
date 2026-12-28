with Ada.Command_Line;
with Ada.Exceptions; use Ada.Exceptions;
with Ada.Text_IO;    use Ada.Text_IO;
with Wm;

procedure Thalweg is
begin
   Wm.Run;
exception
   --  Quit on any error. River keeps the windows open, and the loop around
   --  thalweg starts it again.
   when X : others =>
      Put_Line (Standard_Error, "thalweg: " & Exception_Information (X));
      Ada.Command_Line.Set_Exit_Status (1);
end Thalweg;
