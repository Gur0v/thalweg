--  C layout of struct wl_interface / struct wl_message; the body is generated
with Interfaces.C; use Interfaces.C;
with Kinds;
with System;
package Proto_Tables is
   pragma Elaborate_Body;

   type C_Message is record
      Name, Signature, Types : System.Address := System.Null_Address;
   end record with Convention => C;
   type Message_Array is array (Positive range <>) of aliased C_Message with Convention => C;

   type C_Interface is record
      Name         : System.Address := System.Null_Address;
      Version      : int := 0;
      Method_Count : int := 0;
      Methods      : System.Address := System.Null_Address;
      Event_Count  : int := 0;
      Events       : System.Address := System.Null_Address;
   end record with Convention => C;

   Table : array (Kinds.Kind) of aliased C_Interface;
end Proto_Tables;
