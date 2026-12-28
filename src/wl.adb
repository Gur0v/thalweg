with Ada.Exceptions;           use Ada.Exceptions;
with Ada.Unchecked_Conversion;
with Interfaces.C.Strings;     use Interfaces.C.Strings;
with Proto_Tables;             use Proto_Tables;
with System;                   use System;
with System.Storage_Elements;  use System.Storage_Elements;

package body Wl is
   use Interfaces.C;
   use Kinds;

   function wl_display_connect (Name : Address) return Address with Import, Convention => C;
   procedure wl_display_disconnect (D : Address) with Import, Convention => C;
   function wl_display_get_fd (D : Address) return int with Import, Convention => C;
   function wl_display_prepare_read (D : Address) return int with Import, Convention => C;
   procedure wl_display_cancel_read (D : Address) with Import, Convention => C;
   function wl_display_read_events (D : Address) return int with Import, Convention => C;
   function wl_display_dispatch_pending (D : Address) return int with Import, Convention => C;
   function wl_display_flush (D : Address) return int with Import, Convention => C;
   function wl_display_get_error (D : Address) return int with Import, Convention => C;
   function wl_display_get_protocol_error (D : Address; Iface, Id : Address) return Unsigned_32
     with Import, Convention => C;
   function wl_proxy_get_id (P : Address) return Unsigned_32 with Import, Convention => C;
   function wl_proxy_get_version (P : Address) return Unsigned_32 with Import, Convention => C;
   function wl_proxy_add_dispatcher (P : Address; Dispatcher, Implementation, Data : Address) return int
     with Import, Convention => C;
   function wl_proxy_marshal_array_flags
     (P : Address; Opcode : Unsigned_32; Iface : Address; Version, Flags : Unsigned_32; Args : Address)
      return Address with Import, Convention => C;

   Marshal_Flag_Destroy : constant := 1;

   Display : Address := Null_Address;
   Decode  : Decoder;
   Pending : Exception_Occurrence;  --  raised in a callback, re-raised by Dispatch

   function To_Unsigned is new Ada.Unchecked_Conversion (Integer_32, Unsigned_32);
   function To_Integer is new Ada.Unchecked_Conversion (Unsigned_32, Integer_32);
   function To_Unsigned is new Ada.Unchecked_Conversion (Fixed, Unsigned_32);
   function To_Fixed is new Ada.Unchecked_Conversion (Unsigned_32, Fixed);
   function To_Argument is new Ada.Unchecked_Conversion (chars_ptr, Argument);
   function To_Chars_Ptr is new Ada.Unchecked_Conversion (Argument, chars_ptr);

   --  Called by libwayland. An exception must not unwind through its frames.
   function Dispatcher (Impl, Target : Address; Opcode : Unsigned_32; Msg, Args : Address) return int
     with Convention => C;

   function Dispatcher (Impl, Target : Address; Opcode : Unsigned_32; Msg, Args : Address) return int is
      pragma Unreferenced (Msg);
      E : Event := (Args => Args, Index => 0);
   begin
      Decode (Kind'Val (To_Integer (Impl)), Object (Target), Natural (Opcode), E);
      return 0;
   exception
      when X : others =>
         if Exception_Identity (Pending) = Null_Id then  --  report the first of a batch
            Save_Occurrence (Pending, X);
         end if;
         return 0;
   end Dispatcher;

   procedure Attach (P : Address; K : Kind) is
   begin
      if P = Null_Address
        or else wl_proxy_add_dispatcher
          (P, Dispatcher'Address, To_Address (Integer_Address (Kind'Pos (K))), Null_Address) /= 0
      then
         raise Connection_Error with "cannot create proxy";
      end if;
   end Attach;

   function Id (O : Object) return Unsigned_32 is
     (if O = Null_Object then 0 else wl_proxy_get_id (Address (O)));

   function Connect return Object is
   begin
      Display := wl_display_connect (Null_Address);
      if Display = Null_Address then
         raise Connection_Error with "cannot connect to the compositor";
      end if;
      return Object (Display);
   end Connect;

   procedure Check (Result : int) is
   begin
      if Result < 0 then
         raise Connection_Error with "errno" & wl_display_get_error (Display)'Image & ", protocol error"
           & wl_display_get_protocol_error (Display, Null_Address, Null_Address)'Image;
      end if;
   end Check;

   procedure Deliver is
   begin
      Check (wl_display_dispatch_pending (Display));
      if Exception_Identity (Pending) /= Null_Id then
         declare
            X : Exception_Occurrence;
         begin
            Save_Occurrence (X, Pending);
            Save_Occurrence (Pending, Null_Occurrence);
            Reraise_Occurrence (X);
         end;
      end if;
   end Deliver;

   procedure Dispatch (Timeout : Integer := -1) is
      Nothing : Poll_Array (1 .. 0);
   begin
      Dispatch (Timeout, Nothing);
   end Dispatch;

   procedure Dispatch (Timeout : Integer; Extra : in out Poll_Array) is
      Poll_Out : constant := 4;
      function poll (Entries : access Poll_Entry; Count : unsigned_long; Timeout : int) return int
        with Import, Convention => C;
      --  River waits forever for a stuck window manager, and input stops until it
      --  answers. The alarm kills thalweg so that it gets started again.
      function alarm (Seconds : unsigned) return unsigned with Import, Convention => C;
      Patience : constant := 5;
      Left     : unsigned with Unreferenced;
      Sent     : int with Unreferenced;

      Woken : Boolean;
      P     : Poll_Array (1 .. 1 + Extra'Length);
   begin
      P (1).Fd := wl_display_get_fd (Display);
      P (2 .. P'Last) := Extra;
      for Item of P loop
         Item.Revents := 0;
      end loop;
      while wl_display_prepare_read (Display) /= 0 loop
         Deliver;
      end loop;
      P (1).Events := (if wl_display_flush (Display) < 0 then Poll_In + Poll_Out else Poll_In);
      Left := alarm (0);
      Woken := poll (P (1)'Access, P'Length, int (Timeout)) > 0;
      Left := alarm (Patience);
      Extra := P (2 .. P'Last);
      if Woken and then P (1).Revents /= 0 then
         Check (wl_display_read_events (Display));
      else
         wl_display_cancel_read (Display);
      end if;
      Deliver;
      Sent := wl_display_flush (Display);  --  answer before the caller goes on
   end Dispatch;

   procedure Disconnect is
   begin
      wl_display_disconnect (Display);
   end Disconnect;

   procedure Set_Decoder (D : not null Decoder) is
   begin
      Decode := D;
   end Set_Decoder;

   function Start (Self : Object; Opcode : Natural) return Message is
   begin
      if Self = Null_Object then
         raise Protocol_Error with "request on null object";
      end if;
      return (Self => Self, Opcode => Unsigned_32 (Opcode), others => <>);
   end Start;

   procedure Add (M : in out Message; V : Argument) is
   begin
      M.Args (M.Count) := V;
      M.Count := M.Count + 1;
   end Add;

   procedure Put (M : in out Message; V : Integer_32) is
   begin
      Add (M, Argument (To_Unsigned (V)));
   end Put;

   procedure Put (M : in out Message; V : Unsigned_32) is
   begin
      Add (M, Argument (V));
   end Put;

   procedure Put (M : in out Message; V : Fixed) is
   begin
      Add (M, Argument (To_Unsigned (V)));
   end Put;

   procedure Put (M : in out Message; V : String) is
   begin
      M.Strings (M.Count) := New_String (V);
      Add (M, To_Argument (M.Strings (M.Count)));
   end Put;

   procedure Put (M : in out Message; V : Object) is
   begin
      Add (M, Argument (To_Integer (Address (V))));
   end Put;

   procedure Put (M : in out Message; V : File_Descriptor) is
   begin
      Put (M, Integer_32 (V));
   end Put;

   procedure Put_Array (M : in out Message; V : String) is
   begin
      M.Bytes := (Size | Alloc => V'Length, Data => V'Address);
      Add (M, Argument (To_Integer (M.Bytes'Address)));
   end Put_Array;

   procedure Put_New (M : in out Message; K : Kinds.Kind; Version : Unsigned_32 := 0) is
   begin
      M.New_Kind := K;
      M.New_Version := Version;
      Add (M, 0);
   end Put_New;

   function Send (M : in out Message; Flags : Unsigned_32) return Object is
      Result : constant Address := wl_proxy_marshal_array_flags
        (Address (M.Self), M.Opcode,
         (if M.New_Kind = None then Null_Address else Table (M.New_Kind)'Address),
         (if M.New_Version = 0 then wl_proxy_get_version (Address (M.Self)) else M.New_Version),
         Flags, M.Args'Address);
   begin
      for S of M.Strings loop
         Free (S);
      end loop;
      if M.New_Kind /= None then
         Attach (Result, M.New_Kind);
      end if;
      return Object (Result);
   end Send;

   function Send (M : in out Message) return Object is (Send (M, Flags => 0));

   procedure Send (M : in out Message; Destroy : Boolean := False) is
      Ignore : constant Object := Send (M, (if Destroy then Marshal_Flag_Destroy else 0));
   begin
      null;
   end Send;

   function Next (E : in out Event) return Argument is
      A : Argument_Array (0 .. Max_Args - 1) with Import, Address => E.Args;
   begin
      return V : constant Argument := A (E.Index) do
         E.Index := E.Index + 1;
      end return;
   end Next;

   function Get (E : in out Event) return Unsigned_32 is (Unsigned_32 (Next (E) and 16#FFFF_FFFF#));
   function Get (E : in out Event) return Integer_32 is (To_Integer (Unsigned_32'(Get (E))));
   function Get (E : in out Event) return Fixed is (To_Fixed (Get (E)));
   function Get (E : in out Event) return File_Descriptor is (File_Descriptor (Integer_32'(Get (E))));
   function Get (E : in out Event) return Object is (Object (To_Address (Integer_Address (Next (E)))));

   function Get (E : in out Event) return String is
      P : constant chars_ptr := To_Chars_Ptr (Next (E));
   begin
      return (if P = Null_Ptr then "" else Value (P));
   end Get;

   function Get_Array (E : in out Event) return String is
      A : Wl_Array with Import, Address => To_Address (Integer_Address (Next (E)));
      S : String (1 .. Natural (A.Size)) with Import, Address => A.Data;
   begin
      return S;
   end Get_Array;

   function Get_New (E : in out Event; K : Kinds.Kind) return Object is
   begin
      return O : constant Object := Get (E) do
         Attach (Address (O), K);
      end return;
   end Get_New;
end Wl;
