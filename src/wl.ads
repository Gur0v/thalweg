--  Runtime over libwayland-client, used by the code that wlgen generates.
with Interfaces; use Interfaces;
with Interfaces.C;
with Kinds;
with Interfaces.C.Strings;
with System;
package Wl is
   type Object is private;
   Null_Object : constant Object;
   function Id (O : Object) return Unsigned_32;  --  for logs only

   type Fixed is delta 2.0**(-8) range -(2.0**23) .. 2.0**23 - 2.0**(-8) with Size => 32, Small => 2.0**(-8);
   type File_Descriptor is new Interfaces.C.int;

   Connection_Error, Protocol_Error : exception;

   --  Display. $WAYLAND_DISPLAY only.
   function Connect return Object;
   --  Flush, wait up to Timeout milliseconds (-1: forever) and deliver events. Handler exceptions propagate.
   procedure Dispatch (Timeout : Integer := -1);

   use type Interfaces.C.int, Interfaces.C.short;
   --  struct pollfd
   type Poll_Entry is record
      Fd              : Interfaces.C.int := -1;
      Events, Revents : Interfaces.C.short := 0;
   end record with Convention => C;
   type Poll_Array is array (Positive range <>) of aliased Poll_Entry with Convention => C;
   Poll_In : constant := 1;
   --  Also stop waiting when something happens on one of these
   procedure Dispatch (Timeout : Integer; Extra : in out Poll_Array);

   procedure Disconnect;

   --  Everything below is for generated code
   type Message (<>) is limited private;
   function Start (Self : Object; Opcode : Natural) return Message;
   procedure Put (M : in out Message; V : Integer_32);
   procedure Put (M : in out Message; V : Unsigned_32);
   procedure Put (M : in out Message; V : Fixed);
   procedure Put (M : in out Message; V : String);
   procedure Put (M : in out Message; V : Object);
   procedure Put (M : in out Message; V : File_Descriptor);
   procedure Put_Array (M : in out Message; V : String);  --  V must live until Send
   procedure Put_New (M : in out Message; K : Kinds.Kind; Version : Unsigned_32 := 0);
   procedure Send (M : in out Message; Destroy : Boolean := False);
   function Send (M : in out Message) return Object;

   type Event (<>) is limited private;
   function Get (E : in out Event) return Integer_32;
   function Get (E : in out Event) return Unsigned_32;
   function Get (E : in out Event) return Fixed;
   function Get (E : in out Event) return String;
   function Get (E : in out Event) return Object;
   function Get (E : in out Event) return File_Descriptor;
   function Get_Array (E : in out Event) return String;
   function Get_New (E : in out Event; K : Kinds.Kind) return Object;

   type Decoder is access procedure (K : Kinds.Kind; Self : Object; Opcode : Natural; E : in out Event);
   procedure Set_Decoder (D : not null Decoder);

private
   type Object is new System.Address;
   Null_Object : constant Object := Object (System.Null_Address);

   --  union wl_argument: 8 bytes, 32-bit members in the low half (little endian only)
   type Argument is new Unsigned_64;
   type Argument_Array is array (Natural range <>) of aliased Argument with Convention => C;
   Max_Args : constant := 20;  --  WL_CLOSURE_MAX_ARGS
   type String_Array is array (0 .. Max_Args - 1) of Interfaces.C.Strings.chars_ptr;

   type Wl_Array is record
      Size, Alloc : Interfaces.C.size_t := 0;
      Data        : System.Address := System.Null_Address;
   end record with Convention => C;

   type Message is limited record
      Self        : Object;
      Opcode      : Unsigned_32;
      Count       : Natural := 0;
      Args        : Argument_Array (0 .. Max_Args - 1) := [others => 0];
      Strings     : String_Array := [others => Interfaces.C.Strings.Null_Ptr];
      Bytes       : aliased Wl_Array;  --  no request has more than one array
      New_Kind    : Kinds.Kind := Kinds.None;
      New_Version : Unsigned_32 := 0;
   end record;

   type Event is limited record
      Args  : System.Address;
      Index : Natural := 0;
   end record;
end Wl;
