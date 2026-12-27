--  Wayland protocol XML -> Ada.  usage: wlgen OUTDIR FILE.xml...
--  Emits kinds.ads, proto.ads, proto.adb (used by both runtimes) and
--  proto_tables.adb (wl_interface tables, only the libwayland runtime needs them).
with Ada.Characters.Handling; use Ada.Characters.Handling;
with Ada.Command_Line;        use Ada.Command_Line;
with Ada.Containers.Vectors;
with Ada.Direct_IO;
with Ada.Directories;
with Ada.Strings.Fixed;       use Ada.Strings.Fixed;
with Ada.Strings.Unbounded;   use Ada.Strings.Unbounded;
with Ada.Text_IO;             use Ada.Text_IO;

procedure Wlgen is
   type Arg is record
      Name, Typ, Iface : Unbounded_String;
      Nullable         : Boolean := False;
   end record;
   package Arg_Vectors is new Ada.Containers.Vectors (Positive, Arg);
   type Msg is record
      Name       : Unbounded_String;
      Since      : Unbounded_String;
      Destructor : Boolean := False;
      Args       : Arg_Vectors.Vector;
   end record;
   package Msg_Vectors is new Ada.Containers.Vectors (Positive, Msg);
   type Constant_Def is record
      Name, Value : Unbounded_String;
   end record;
   package Constant_Vectors is new Ada.Containers.Vectors (Positive, Constant_Def);
   type Iface is record
      Name, Version    : Unbounded_String;
      Requests, Events : Msg_Vectors.Vector;
      Constants        : Constant_Vectors.Vector;
   end record;
   package Iface_Vectors is new Ada.Containers.Vectors (Positive, Iface);

   Ifaces : Iface_Vectors.Vector;
   Bad_Xml : exception;

   function "+" (S : String) return Unbounded_String renames To_Unbounded_String;
   function "+" (S : Unbounded_String) return String renames To_String;

   ---------------------------------------------------------------- XML

   function Read_File (Path : String) return String is
      subtype Content is String (1 .. Natural (Ada.Directories.Size (Path)));
      package IO is new Ada.Direct_IO (Content);
      F : IO.File_Type;
      C : Content;
   begin
      IO.Open (F, IO.In_File, Path);
      IO.Read (F, C);
      IO.Close (F);
      return C;
   end Read_File;

   --  Tag is the text between '<' and '>'
   function Attr (Tag, Name : String) return String is
      P : constant Natural := Index (Tag, " " & Name & "=");
   begin
      if P = 0 then
         return "";
      end if;
      declare
         Q     : constant Positive := P + Name'Length + 2;
         Close : constant Natural  := Index (Tag, Tag (Q .. Q), Q + 1);
      begin
         return Tag (Q + 1 .. Close - 1);
      end;
   end Attr;

   --  shortcut: tag scanner for wayland protocol files, not a general XML parser
   procedure Parse (Raw_Text : String) is
      --  attributes may be separated by newlines
      Text      : constant String := [for C of Raw_Text => (if C in ASCII.LF | ASCII.CR | ASCII.HT then ' ' else C)];
      P         : Natural := Text'First;
      In_Event  : Boolean := False;
      Enum_Name : Unbounded_String;

      procedure Handle (Tag : String) is
         Sep  : constant Natural := Index (Tag & " ", " ");
         Kind : constant String  := Tag (Tag'First .. Sep - 1);
         I    : constant Natural := Ifaces.Last_Index;
      begin
         if Kind = "interface" then
            Ifaces.Append (Iface'(Name => +Attr (Tag, "name"), Version => +Attr (Tag, "version"), others => <>));
         elsif Kind in "request" | "event" then
            In_Event := Kind = "event";
            declare
               M : constant Msg := (+Attr (Tag, "name"), +Attr (Tag, "since"),
                                    Attr (Tag, "type") = "destructor", others => <>);
            begin
               if In_Event then
                  Ifaces (I).Events.Append (M);
               else
                  Ifaces (I).Requests.Append (M);
               end if;
            end;
         elsif Kind = "arg" then
            declare
               A : constant Arg := (+Attr (Tag, "name"), +Attr (Tag, "type"), +Attr (Tag, "interface"),
                                    Attr (Tag, "allow-null") = "true");
            begin
               if In_Event then
                  Ifaces (I).Events (Ifaces (I).Events.Last_Index).Args.Append (A);
               else
                  Ifaces (I).Requests (Ifaces (I).Requests.Last_Index).Args.Append (A);
               end if;
            end;
         elsif Kind = "enum" then
            Enum_Name := +Attr (Tag, "name");
         elsif Kind = "entry" then
            Ifaces (I).Constants.Append (Constant_Def'(+(To_String (Enum_Name) & "_" & Attr (Tag, "name")), +Attr (Tag, "value")));
         end if;
      end Handle;
   begin
      loop
         P := Index (Text, "<", P);
         exit when P = 0;
         if Index (Text (P .. Natural'Min (P + 3, Text'Last)), "<!--") = P then
            P := Index (Text, "-->", P) + 3;
         else
            declare
               E     : Positive := P;
               Quote : Character := ASCII.NUL;
            begin
               loop
                  E := E + 1;
                  if E > Text'Last then
                     raise Bad_Xml with "unterminated tag";
                  elsif Quote /= ASCII.NUL then
                     if Text (E) = Quote then
                        Quote := ASCII.NUL;
                     end if;
                  elsif Text (E) in '"' | ''' then
                     Quote := Text (E);
                  else
                     exit when Text (E) = '>';
                  end if;
               end loop;
               Handle (Text (P + 1 .. E - 1));
               P := E + 1;
            end;
         end if;
      end loop;
   end Parse;

   ---------------------------------------------------------------- Ada names

   function Is_Reserved (S : String) return Boolean is
     (Index (" abort abs abstract accept access aliased all and array at begin body case constant declare"
             & " delay delta digits do else elsif end entry exception exit for function generic goto if in"
             & " interface is limited loop mod new not null of or others out overriding package pragma"
             & " private procedure protected raise range record rem renames requeue return reverse select"
             & " separate some subtype synchronized tagged task terminate then type until use when while"
             & " with xor ", " " & To_Lower (S) & " ") > 0);

   function Ada_Name (S : String) return String is
      R  : String  := S;
      Up : Boolean := True;
   begin
      for C of R loop
         if Up then
            C := To_Upper (C);
         end if;
         Up := C = '_';
      end loop;
      return (if R (R'Last) = '_' then R & "K" elsif Is_Reserved (R) then R & "_K" else R);
   end Ada_Name;

   function Ada_Type (A : Arg) return String is
      T : constant String := +A.Typ;
   begin
      return (if T = "int" then "Integer_32"
              elsif T = "uint" then "Unsigned_32"
              elsif T = "fixed" then "Wl.Fixed"
              elsif T in "string" | "array" then "String"
              elsif T = "fd" then "Wl.File_Descriptor"
              elsif Length (A.Iface) > 0 then Ada_Name (+A.Iface)
              else "Wl.Object");
   end Ada_Type;

   --  0 if the message creates no object
   function New_Id_Index (M : Msg) return Natural is
   begin
      for I in 1 .. M.Args.Last_Index loop
         if M.Args (I).Typ = "new_id" then
            return I;
         end if;
      end loop;
      return 0;
   end New_Id_Index;

   function Signature (M : Msg) return String is
      R : Unbounded_String := M.Since;
   begin
      for A of M.Args loop
         if A.Nullable then
            Append (R, "?");
         end if;
         declare
            T : constant String := +A.Typ;
         begin
            Append (R, (if T = "int" then "i" elsif T = "uint" then "u" elsif T = "fixed" then "f"
                        elsif T = "string" then "s" elsif T = "object" then "o" elsif T = "array" then "a"
                        elsif T = "fd" then "h" elsif Length (A.Iface) > 0 then "n"
                        elsif T = "new_id" then "sun" else raise Bad_Xml with "arg type " & T));
         end;
      end loop;
      return +R;
   end Signature;

   ---------------------------------------------------------------- output

   function Image (N : Integer) return String is (Trim (N'Image, Ada.Strings.Both));

   function Params (M : Msg; Is_Event : Boolean) return String is
      R : Unbounded_String;
   begin
      for A of M.Args loop
         if A.Typ /= "new_id" or else Is_Event then
            Append (R, "; " & Ada_Name (+A.Name) & " : " & Ada_Type (A));
         end if;
      end loop;
      return +R;
   end Params;

   function Request_Profile (I : Iface; M : Msg) return String is
      N    : constant Natural := New_Id_Index (M);
      Rest : constant String  :=
        Ada_Name (+M.Name) & " (Self : " & Ada_Name (+I.Name) & Params (M, False) & ")";
   begin
      return (if N = 0 then "procedure " & Rest
              else "function " & Rest & " return " & Ada_Name (+M.Args (N).Iface));
   end Request_Profile;

   function Bind_Profile (I : Iface) return String is
     ("function Bind (Self : Wl_Registry; Name : Unsigned_32; Version : Unsigned_32) return "
      & Ada_Name (+I.Name));

   --  wl_registry.bind is the only request with an untyped new_id; it becomes one Bind per interface
   function Is_Bind (M : Msg) return Boolean is
     (New_Id_Index (M) > 0 and then Length (M.Args (New_Id_Index (M)).Iface) = 0);

   procedure Emit_Spec is
   begin
      Put_Line ("--  Generated by wlgen, do not edit");
      Put_Line ("with Interfaces; use Interfaces;");
      Put_Line ("with Wl;");
      Put_Line ("package Proto is");
      for I of Ifaces loop
         Put_Line ("   type " & Ada_Name (+I.Name) & " is new Wl.Object;");
      end loop;
      for I of Ifaces loop
         New_Line;
         Put_Line ("   " & Ada_Name (+I.Name) & "_Version : constant := " & (+I.Version) & ";");
         for C of I.Constants loop
            declare
               V : constant String := +C.Value;
            begin
               Put_Line ("   " & Ada_Name (To_String (I.Name) & "_" & To_String (C.Name)) & " : constant := "
                         & (if Index (V, "0x") = V'First then "16#" & V (V'First + 2 .. V'Last) & "#" else V) & ";");
            end;
         end loop;
         for M of I.Requests loop
            if not Is_Bind (M) then
               Put_Line ("   " & Request_Profile (I, M) & ";");
            end if;
         end loop;
         Put_Line ("   " & Bind_Profile (I) & ";");
      end loop;
      New_Line;
      Put_Line ("   type Handler is limited interface;");
      for I of Ifaces loop
         for M of I.Events loop
            Put_Line ("   procedure On_" & Ada_Name (+M.Name) & " (H : in out Handler; Self : "
                      & Ada_Name (+I.Name) & Params (M, True) & ") is null;");
         end loop;
      end loop;
      New_Line;
      Put_Line ("   procedure Set_Handler (H : not null access Handler'Class);");
      Put_Line ("end Proto;");
   end Emit_Spec;

   procedure Emit_Request (I : Iface; M : Msg; Opcode : Natural) is
      N : constant Natural := New_Id_Index (M);
   begin
      Put_Line ("   " & Request_Profile (I, M) & " is");
      Put_Line ("      M : Wl.Message := Wl.Start (Wl.Object (Self), " & Image (Opcode) & ");");
      Put_Line ("   begin");
      for A of M.Args loop
         Put_Line ("      Wl." & (if A.Typ = "new_id" then "Put_New (M, K_" & Ada_Name (+A.Iface)
                                  elsif A.Typ = "object" then "Put (M, Wl.Object (" & Ada_Name (+A.Name) & ")"
                                  elsif A.Typ = "array" then "Put_Array (M, " & Ada_Name (+A.Name)
                                  else "Put (M, " & Ada_Name (+A.Name)) & ");");
      end loop;
      Put_Line ((if N > 0 then "      return " & Ada_Name (+M.Args (N).Iface) & " (Wl.Object'(Wl.Send (M)));"
                 else "      Wl.Send (M" & (if M.Destructor then ", Destroy => True" else "") & ");"));
      Put_Line ("   end " & Ada_Name (+M.Name) & ";");
      New_Line;
   end Emit_Request;

   procedure Emit_Body is
   begin
      Put_Line ("--  Generated by wlgen, do not edit");
      Put_Line ("with Kinds; use Kinds;");
      Put_Line ("package body Proto is");
      Put_Line ("   type Handler_Access is access all Handler'Class;");
      Put_Line ("   Current : Handler_Access;");
      New_Line;
      for I of Ifaces loop
         for J in 1 .. I.Requests.Last_Index loop
            if Is_Bind (I.Requests (J)) then
               for T of Ifaces loop
                  Put_Line ("   " & Bind_Profile (T) & " is");
                  Put_Line ("      M : Wl.Message := Wl.Start (Wl.Object (Self), " & Image (J - 1) & ");");
                  Put_Line ("   begin");
                  Put_Line ("      Wl.Put (M, Name);");
                  Put_Line ("      Wl.Put (M, String'(""" & (+T.Name) & """));");
                  Put_Line ("      Wl.Put (M, Version);");
                  Put_Line ("      Wl.Put_New (M, K_" & Ada_Name (+T.Name) & ", Version);");
                  Put_Line ("      return " & Ada_Name (+T.Name) & " (Wl.Object'(Wl.Send (M)));");
                  Put_Line ("   end Bind;");
                  New_Line;
               end loop;
            else
               Emit_Request (I, I.Requests (J), J - 1);
            end if;
         end loop;
      end loop;
      Put_Line ("   procedure Decode (K : Kind; Self : Wl.Object; Opcode : Natural; E : in out Wl.Event) is");
      Put_Line ("      H : Handler'Class renames Current.all;");
      Put_Line ("   begin");
      Put_Line ("      case K is");
      for I of Ifaces loop
         if not I.Events.Is_Empty then
            Put_Line ("         when K_" & Ada_Name (+I.Name) & " =>");
            Put_Line ("            case Opcode is");
            for J in 1 .. I.Events.Last_Index loop
               Put_Line ("               when " & Image (J - 1) & " =>");
               declare
                  M    : constant Msg := I.Events (J);
                  Call : Unbounded_String;
               begin
                  if not M.Args.Is_Empty then
                     Put_Line ("                  declare");
                  end if;
                  for N in 1 .. M.Args.Last_Index loop
                     declare
                        A : constant Arg    := M.Args (N);
                        T : constant String := Ada_Type (A);
                     begin
                        Append (Call, ", A" & Image (N));
                        Put_Line ("                     A" & Image (N) & " : constant " & T & " := "
                                  & (if A.Typ = "object" then T & " (Wl.Object'(Wl.Get (E)))"
                                     elsif A.Typ = "new_id" then T & " (Wl.Get_New (E, K_" & Ada_Name (+A.Iface) & "))"
                                     elsif A.Typ = "array" then "Wl.Get_Array (E)"
                                     else "Wl.Get (E)") & ";");
                     end;
                  end loop;
                  if not M.Args.Is_Empty then
                     Put_Line ("                  begin");
                  end if;
                  Put_Line ("                  H.On_" & Ada_Name (+M.Name) & " (" & Ada_Name (+I.Name)
                            & " (Self)" & (+Call) & ");");
                  if not M.Args.Is_Empty then
                     Put_Line ("                  end;");
                  end if;
               end;
            end loop;
            Put_Line ("               when others => raise Wl.Protocol_Error with ""bad opcode"";");
            Put_Line ("            end case;");
         end if;
      end loop;
      Put_Line ("         when others => raise Wl.Protocol_Error with ""event on interface without events"";");
      Put_Line ("      end case;");
      Put_Line ("   end Decode;");
      New_Line;
      Put_Line ("   procedure Set_Handler (H : not null access Handler'Class) is");
      Put_Line ("   begin");
      Put_Line ("      Current := Handler_Access (H);");
      Put_Line ("      Wl.Set_Decoder (Decode'Access);");
      Put_Line ("   end Set_Handler;");
      Put_Line ("end Proto;");
   end Emit_Body;

   procedure Emit_Kinds is
   begin
      Put_Line ("--  Generated by wlgen, do not edit");
      Put_Line ("package Kinds is");
      Put      ("   type Kind is (None");
      for I of Ifaces loop
         Put_Line (",");
         Put ("      K_" & Ada_Name (+I.Name));
      end loop;
      Put_Line (");");
      Put_Line ("end Kinds;");
   end Emit_Kinds;

   procedure Emit_Tables is
      procedure Messages (Prefix : String; V : Msg_Vectors.Vector) is
      begin
         for J in 1 .. V.Last_Index loop
            declare
               P : constant String := Prefix & Image (J);
               N : Natural := 0;
            begin
               Put_Line ("   " & P & "_N : aliased constant String := """ & (+V (J).Name) & """ & ASCII.NUL;");
               Put_Line ("   " & P & "_S : aliased constant String := """ & Signature (V (J)) & """ & ASCII.NUL;");
               Put      ("   " & P & "_T : aliased constant Address_Array := (");
               for A of V (J).Args loop
                  if A.Typ = "new_id" and then Length (A.Iface) = 0 then
                     Put (Image (N) & " .. " & Image (N + 2) & " => Null_Address, ");
                     N := N + 3;
                  else
                     Put (Image (N) & " => " & (if Length (A.Iface) > 0 and then (for some I of Ifaces => I.Name = A.Iface)
                                                then "Table (K_" & Ada_Name (+A.Iface) & ")'Address" else "Null_Address") & ", ");
                     N := N + 1;
                  end if;
               end loop;
               Put_Line (Image (N) & " => Null_Address);");
            end;
         end loop;
         Put ("   " & Prefix & "All : aliased constant Message_Array := (");
         for J in 1 .. V.Last_Index loop
            Put (Image (J) & " => (" & Prefix & Image (J) & "_N'Address, " & Prefix & Image (J) & "_S'Address, "
                 & Prefix & Image (J) & "_T'Address), ");
         end loop;
         Put_Line (Image (V.Last_Index + 1) & " => (others => Null_Address));");
      end Messages;
   begin
      Put_Line ("--  Generated by wlgen, do not edit");
      Put_Line ("with System; use System;");
      Put_Line ("with Kinds; use Kinds;");
      Put_Line ("package body Proto_Tables is");
      Put_Line ("   type Address_Array is array (Natural range <>) of Address with Convention => C;");
      for I of Ifaces loop
         New_Line;
         Put_Line ("   " & Ada_Name (+I.Name) & "_Name : aliased constant String := """ & (+I.Name) & """ & ASCII.NUL;");
         Messages (Ada_Name (+I.Name) & "_R", I.Requests);
         Messages (Ada_Name (+I.Name) & "_E", I.Events);
      end loop;
      Put_Line ("begin");
      for I of Ifaces loop
         Put_Line ("   Table (K_" & Ada_Name (+I.Name) & ") := (" & Ada_Name (+I.Name) & "_Name'Address, " & (+I.Version)
                   & ", " & Image (I.Requests.Last_Index) & ", " & Ada_Name (+I.Name) & "_RAll'Address, "
                   & Image (I.Events.Last_Index) & ", " & Ada_Name (+I.Name) & "_EAll'Address);");
      end loop;
      Put_Line ("end Proto_Tables;");
   end Emit_Tables;

   procedure Write (Name : String; Emit : not null access procedure) is
      F : File_Type;
   begin
      Create (F, Out_File, Argument (1) & "/" & Name);
      Set_Output (F);
      Emit.all;
      Set_Output (Standard_Output);
      Close (F);
   end Write;

begin
   for I in 2 .. Argument_Count loop
      Parse (Read_File (Argument (I)));
   end loop;
   Write ("kinds.ads", Emit_Kinds'Access);
   Write ("proto.ads", Emit_Spec'Access);
   Write ("proto.adb", Emit_Body'Access);
   Write ("proto_tables.adb", Emit_Tables'Access);
end Wlgen;
