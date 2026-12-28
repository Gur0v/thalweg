with Ada.Calendar;          use Ada.Calendar;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Exceptions;
with Ada.Streams;           use Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;     use Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;           use Ada.Text_IO;
with Ada.Unchecked_Conversion;
with Binds;                 use Binds;
with GNAT.OS_Lib;
with GNAT.Sockets;          use GNAT.Sockets;
with Interfaces;            use Interfaces;
with Interfaces.C;
with Messages;              use Messages;
with Proto;                 use Proto;
with Settings;
with Tree;                  use Tree;
with Wl;

package body Wm is

   use type Interfaces.C.int, Interfaces.C.short, GNAT.OS_Lib.Process_Id;

   All_Edges : constant := River_Window_V1_Edges_Top + River_Window_V1_Edges_Bottom
     + River_Window_V1_Edges_Left + River_Window_V1_Edges_Right;
   Button_Left  : constant := 16#110#;
   Button_Right : constant := 16#111#;

   ------------------------------------------------------------- state

   S : Tree.State;

   Manager   : River_Window_Manager_V1 := River_Window_Manager_V1 (Wl.Null_Object);
   Key_Binds : River_Xkb_Bindings_V1 := River_Xkb_Bindings_V1 (Wl.Null_Object);
   Layers    : River_Layer_Shell_V1 := River_Layer_Shell_V1 (Wl.Null_Object);
   Registry  : Wl_Registry := Wl_Registry (Wl.Null_Object);
   Seat      : River_Seat_V1 := River_Seat_V1 (Wl.Null_Object);
   Ready     : Boolean := False;    --  the first manage sequence is over
   Done      : Boolean := False;

   type Client is record
      Win        : River_Window_V1;
      Node       : River_Node_V1;
      Slot       : Tree.Node := None;  --  none until managed, and for windows beyond what the tree holds
      Fresh      : Boolean := True;
      Id         : Unbounded_String;
      App        : Unbounded_String;
      Pid        : Integer := 0;
      Parent     : River_Window_V1 := River_Window_V1 (Wl.Null_Object);
      Fixed_Size : Boolean := False;
      Own_Frame  : Boolean := False;   --  the app wants to draw its own, and may while it floats
      Width      : Integer := 0;       --  what the app has drawn
      Height     : Integer := 0;
      Asked      : Box := (others => <>);  --  what it was last told to be
      Told       : Boolean := False;       --  and whether it was
      Tiled      : Boolean := False;
      Full       : Boolean := False;
      Resizing   : Boolean := False;       --  told that the mouse is changing its size
      Doomed     : Boolean := False;
   end record;
   package Client_Lists is new Ada.Containers.Vectors (Positive, Client);
   Clients : Client_Lists.Vector;

   type Screen is record
      Output : River_Output_V1;
      Layer  : River_Layer_Shell_Output_V1;
      Whole  : Box;
      Usable : Box;
   end record;
   package Screen_Lists is new Ada.Containers.Vectors (Positive, Screen);
   Screens : Screen_Lists.Vector;  --  the first one is used

   Keys : array (Settings.Keys'Range) of River_Xkb_Binding_V1;
   Held : Natural := 0;            --  the key bind that repeats
   Next_Repeat : Time;

   Buttons     : array (1 .. 2) of River_Pointer_Binding_V1;  --  left moves, right resizes
   Binds_Dirty : Boolean := False;
   Locked      : Boolean := False;

   X, Y    : Coordinate := 0;      --  pointer
   Moved   : Boolean := False;     --  since the last manage sequence
   Entered : River_Window_V1 := River_Window_V1 (Wl.Null_Object);
   Entered_Now : Boolean := False;

   Layer_Has_Focus : Boolean := False;
   Focus_Asked     : Boolean := False;   --  by the user, which takes it away from a panel

   --  The mouse operation in progress
   type Operation is (Idle, Move_Tiled, Move_Floating, Resize_Tiled, Resize_Floating);
   Op        : Operation := Idle;
   Pressed   : Operation := Idle;    --  just asked for: Move_Tiled for any move, Resize_Tiled for any resize
   Pressed_On : Tree.Node := None;   --  set when the app asked
   Released  : Boolean := False;
   Dragged   : Tree.Node := None;
   Anchored  : Tree.Node := None;    --  the floating window being resized, until its last size is in
   Start_X, Start_Y : Coordinate := 0;
   Start_Area       : Box;
   Edge_X, Edge_Y   : Side := Centre;
   Beside_X, Beside_Y : Tree.Node := None;  --  what a tiled resize acts on
   Extent_X, Extent_Y : Integer := 0;
   Target    : Drop;

   --  The rectangle that shows where a dragged window would land
   Compositor  : Wl_Compositor := Wl_Compositor (Wl.Null_Object);
   Viewporter  : Wp_Viewporter := Wp_Viewporter (Wl.Null_Object);
   Pixels      : Wp_Single_Pixel_Buffer_Manager_V1 := Wp_Single_Pixel_Buffer_Manager_V1 (Wl.Null_Object);
   Pixel       : Wl_Buffer := Wl_Buffer (Wl.Null_Object);
   Mark_Shown  : Boolean := False;
   Mark        : Wl_Surface;
   Mark_Shell  : River_Shell_Surface_V1;
   Mark_Node   : River_Node_V1;
   Mark_Port   : Wp_Viewport;
   Mark_Width, Mark_Height : Integer := 0;

   Shapes : Wp_Cursor_Shape_Manager_V1 := Wp_Cursor_Shape_Manager_V1 (Wl.Null_Object);
   Cursor : Wp_Cursor_Shape_Device_V1 := Wp_Cursor_Shape_Device_V1 (Wl.Null_Object);

   Asking_To_Exit : GNAT.OS_Lib.Process_Id := GNAT.OS_Lib.Invalid_Pid;

   procedure Log (Text : String) is
   begin
      Put_Line (Standard_Error, "thalweg: " & Text);
   end Log;

   function Parent_Process return Interfaces.C.int
     with Import, Convention => C, External_Name => "getppid";

   Reset_On_Fork : constant := 16#4000_0000#;  --  with the ordinary scheduler
   function Set_Scheduler
     (Pid, Policy : Interfaces.C.int; Priority : not null access constant Interfaces.C.int) return Interfaces.C.int
     with Import, Convention => C, External_Name => "sched_setscheduler";

   --  Programs started a moment ago, which open their first window where the user was then. Like in
   --  sway, except that a variable tells them apart instead of a process that may be gone by then.
   Launch_Variable : constant String := "THALWEG_LAUNCH";
   type Launch is record
      Token : Unbounded_String;
      Home  : Tree.Node;
      Since : Time;
   end record;
   package Launch_Lists is new Ada.Containers.Vectors (Positive, Launch);
   Launches : Launch_Lists.Vector;

   procedure Forget_Old_Launches is
   begin
      while not Launches.Is_Empty and then Clock - Launches.First_Element.Since not in 0.0 .. 30.0 loop
         Launches.Delete_First;
      end loop;
   end Forget_Old_Launches;

   function Clock_Token return String is
     (Trim (Duration'Image (Clock - Time_Of (2020, 1, 1)), Ada.Strings.Left));

   function Start (Command : String) return GNAT.OS_Lib.Process_Id is
      Dash_C : aliased String := "-c";
      Text   : aliased String := Command;
   begin
      Forget_Old_Launches;
      Launches.Append (Launch'(To_Unbounded_String (Clock_Token), S.Current, Clock));
      Ada.Environment_Variables.Set (Launch_Variable, To_String (Launches.Last_Element.Token));
      return GNAT.OS_Lib.Non_Blocking_Spawn ("/bin/sh", [Dash_C'Unchecked_Access, Text'Unchecked_Access]);
   end Start;

   --  The value of Name in a file of /proc about a process, or "" if there is none or it may not be read
   function About (Pid : Integer; File, Name : String) return String is
      F : File_Type;
   begin
      Open (F, In_File, "/proc/" & Trim (Pid'Image, Ada.Strings.Left) & "/" & File);
      while not End_Of_File (F) loop
         declare
            Line  : constant String := ASCII.NUL & Get_Line (F) & ASCII.NUL;
            Found : constant Natural := Index (Line, ASCII.NUL & Name);
            From  : constant Positive := Found + Name'Length + 1;
         begin
            if Found > 0 then
               Close (F);
               return Line (From .. Index (Line, [ASCII.NUL], From) - 1);
            end if;
         end;
      end loop;
      Close (F);
      return "";
   exception
      when Name_Error | Use_Error | Device_Error | End_Error =>
         if Is_Open (F) then
            Close (F);
         end if;
         return "";
   end About;

   --  The workspace where the program of this process was started, None if its first window is long there.
   --  A sandbox takes the variable away from the program, but not from the processes above it.
   function Take_Launch (Pid : Integer) return Tree.Node is
      Current : Integer := Pid;
      Home    : Tree.Node := None;
   begin
      Forget_Old_Launches;
      for Depth in 1 .. 64 loop
         exit when Current <= 1 or else Launches.Is_Empty;
         declare
            Token : constant String := About (Current, "environ", Launch_Variable & "=");
            Above : constant String := About (Current, "status", "PPid:" & ASCII.HT);
         begin
            if Token /= "" then
               for I in 1 .. Launches.Last_Index loop
                  if Launches (I).Token = Token then
                     Home := Launches (I).Home;
                     Launches.Delete (I);
                     exit;
                  end if;
               end loop;
               return Home;
            end if;
            exit when Above = "";
            Current := Integer'Value (Above);
         end;
      end loop;
      return None;
   end Take_Launch;

   ------------------------------------------------------------- saved state

   Saved      : Unbounded_String;  --  what the last thalweg left behind, without the first line
   Written    : Unbounded_String;
   Started_Up : Boolean := False;  --  the startup command has run, perhaps for the thalweg before this one
   Restoring  : Tree.Node := None;  --  the workspace to go back to

   function Number (N : Tree.Node) return String is (Trim (N'Image, Ada.Strings.Left));

   procedure Load is
      F : File_Type;
   begin
      if not Ada.Directories.Exists (State_File) then
         return;
      end if;
      Open (F, In_File, State_File);
      declare
         Line  : constant String := Get_Line (F);
         Space : constant Natural := Index (Line, " ");
      begin
         if Line (Space + 1 .. Line'Last) = Parent_Process'Image then
            Started_Up := True;
            Restoring := Tree.Node'Value (Line (Line'First .. Space - 1));
            while not End_Of_File (F) loop
               Append (Saved, Get_Line (F) & ASCII.LF);
            end loop;
         end if;
      end;
      Close (F);
   end Load;

   procedure Save is
      Now     : Unbounded_String :=
        To_Unbounded_String (Number (S.Current) & " " & Parent_Process'Image & ASCII.LF);
      Rest    : Unbounded_String;
   begin
      for C of Clients loop
         if C.Slot /= None then
            declare
               Root : constant Tree.Node := Root_Of (S, C.Slot);
               Line : constant Unbounded_String :=
                 C.Id & " " & Number (Workspace_Of (S, C.Slot))
                 & (if S.Nodes (Root).Scratch then " s " elsif S.Nodes (Root).On = Floating then " f "
                    else " t ") & C.App & ASCII.LF;
            begin
               Rest := (if C.Slot = S.Focus then Line & Rest else Rest & Line);
            end;
         end if;
      end loop;
      Append (Now, Rest);
      if Now /= Written then
         Written := Now;
         declare
            use GNAT.OS_Lib;
            Text : constant String := To_String (Now);
            F    : constant File_Descriptor := Create_File (State_File & ".new", Binary);
            Good : Boolean := Write (F, Text'Address, Text'Length) = Text'Length;
         begin
            Close (F);
            if Good then
               Rename_File (State_File & ".new", State_File, Good);
            end if;
            if not Good then
               Log ("cannot save where the windows are");
            end if;
         end;
      end if;
   end Save;

   --  The whole layout, for the thalweg that takes over when the user restarts it. There is none after
   --  a crash, which the layout may have caused, and it only fits a thalweg with the same Tree.
   Layout_File : constant String := State_File & ".tree";
   type Names is array (Window) of Unbounded_String;
   Known : Names;  --  windows of the last thalweg that are still to come, by their place in S

   function Layout_Version return String is (Tree'Version & Parent_Process'Image);

   procedure Save_Layout is
      use Ada.Streams.Stream_IO;
      F    : Ada.Streams.Stream_IO.File_Type;
      Here : Names;
   begin
      for C of Clients loop
         if C.Slot in Window then
            Here (C.Slot) := C.Id;
         end if;
      end loop;
      Create (F, Out_File, Layout_File);
      String'Write (Stream (F), Layout_Version);
      State'Write (Stream (F), S);
      Names'Write (Stream (F), Here);
      Close (F);
   exception
      when X : others => Log ("cannot save the layout: " & Ada.Exceptions.Exception_Message (X));
   end Save_Layout;

   procedure Load_Layout is
      use Ada.Streams.Stream_IO;
      F       : Ada.Streams.Stream_IO.File_Type;
      Version : String (Layout_Version'Range);
      Old     : State;
      There   : Names;
   begin
      if not Ada.Directories.Exists (Layout_File) then
         return;
      end if;
      Open (F, In_File, Layout_File);
      Ada.Directories.Delete_File (Layout_File);  --  first, so that it cannot crash two in a row
      String'Read (Stream (F), Version);
      if Version = Layout_Version then
         State'Read (Stream (F), Old);
         Names'Read (Stream (F), There);
         S := Old;
         Known := There;
         Restoring := None;
      end if;
      Close (F);
   exception
      when X : others => Log ("starting without the old layout: " & Ada.Exceptions.Exception_Message (X));
   end Load_Layout;

   ------------------------------------------------------------- helpers

   function Find (Win : River_Window_V1) return Natural is
   begin
      for I in 1 .. Clients.Last_Index loop
         if Clients (I).Win = Win then
            return I;
         end if;
      end loop;
      return 0;
   end Find;

   function Slot_Of (Win : River_Window_V1) return Tree.Node is
      I : constant Natural := Find (Win);
   begin
      return (if I = 0 then None else Clients (I).Slot);
   end Slot_Of;

   function Coordinate_Of (V : Integer_32) return Coordinate is
     (Coordinate (Integer_32'Max (-65_536, Integer_32'Min (65_536, V))));
   function Length_Of (V : Integer_32) return Natural is
     (Natural (Integer_32'Max (0, Integer_32'Min (32_767, V))));
   function Clamped (V : Integer) return Coordinate is (Coordinate_Of (Integer_32 (V)));

   function Content (A : Box) return Box is
     (X      => A.X + Settings.Border,
      Y      => A.Y + Settings.Border,
      Width  => Integer'Max (1, A.Width - 2 * Settings.Border),
      Height => Integer'Max (1, A.Height - 2 * Settings.Border));

   function Visible (N : Tree.Node) return Boolean is
     (Workspace_Of (S, N) = S.Current
      and then S.Nodes (S.Current).Full in None | N);

   --  A window that floats by itself, so that the app decides on its size
   function Loose (N : Tree.Node) return Boolean is (S.Nodes (N).On = Floating);

   procedure Dirty is
   begin
      Manage_Dirty (Manager);
   end Dirty;

   ------------------------------------------------------------- the session

   type Session is limited new Proto.Handler with null record;

   overriding procedure On_Global
     (H : in out Session; Self : Wl_Registry; Name : Unsigned_32; Interface_K : String; Version : Unsigned_32);
   overriding procedure On_Unavailable (H : in out Session; Self : River_Window_Manager_V1);
   overriding procedure On_Finished (H : in out Session; Self : River_Window_Manager_V1);
   overriding procedure On_Window (H : in out Session; Self : River_Window_Manager_V1; Id : River_Window_V1);
   overriding procedure On_Output (H : in out Session; Self : River_Window_Manager_V1; Id : River_Output_V1);
   overriding procedure On_Seat (H : in out Session; Self : River_Window_Manager_V1; Id : River_Seat_V1);
   overriding procedure On_Session_Locked (H : in out Session; Self : River_Window_Manager_V1);
   overriding procedure On_Session_Unlocked (H : in out Session; Self : River_Window_Manager_V1);
   overriding procedure On_Manage_Start (H : in out Session; Self : River_Window_Manager_V1);
   overriding procedure On_Render_Start (H : in out Session; Self : River_Window_Manager_V1);

   overriding procedure On_Position (H : in out Session; Self : River_Output_V1; X, Y : Integer_32);
   overriding procedure On_Dimensions (H : in out Session; Self : River_Output_V1; Width, Height : Integer_32);
   overriding procedure On_Removed (H : in out Session; Self : River_Output_V1);
   overriding procedure On_Non_Exclusive_Area
     (H : in out Session; Self : River_Layer_Shell_Output_V1; X, Y, Width, Height : Integer_32);

   overriding procedure On_Closed (H : in out Session; Self : River_Window_V1);
   overriding procedure On_App_Id (H : in out Session; Self : River_Window_V1; App_Id : String);
   overriding procedure On_Identifier (H : in out Session; Self : River_Window_V1; Identifier : String);
   overriding procedure On_Unreliable_Pid (H : in out Session; Self : River_Window_V1; Unreliable_Pid : Integer_32);
   overriding procedure On_Parent (H : in out Session; Self : River_Window_V1; Parent : River_Window_V1);
   overriding procedure On_Dimensions_Hint
     (H : in out Session; Self : River_Window_V1; Min_Width, Min_Height, Max_Width, Max_Height : Integer_32);
   overriding procedure On_Dimensions (H : in out Session; Self : River_Window_V1; Width, Height : Integer_32);
   overriding procedure On_Decoration_Hint (H : in out Session; Self : River_Window_V1; Hint : Unsigned_32);
   overriding procedure On_Fullscreen_Requested
     (H : in out Session; Self : River_Window_V1; Output : River_Output_V1);
   overriding procedure On_Exit_Fullscreen_Requested (H : in out Session; Self : River_Window_V1);
   overriding procedure On_Pointer_Move_Requested
     (H : in out Session; Self : River_Window_V1; Seat : River_Seat_V1);
   overriding procedure On_Pointer_Resize_Requested
     (H : in out Session; Self : River_Window_V1; Seat : River_Seat_V1; Edges : Unsigned_32);

   overriding procedure On_Wl_Seat (H : in out Session; Self : River_Seat_V1; Name : Unsigned_32);
   overriding procedure On_Capabilities (H : in out Session; Self : Wl_Seat; Capabilities : Unsigned_32);
   overriding procedure On_Pointer_Enter (H : in out Session; Self : River_Seat_V1; Window : River_Window_V1);
   overriding procedure On_Pointer_Leave (H : in out Session; Self : River_Seat_V1);
   overriding procedure On_Pointer_Position (H : in out Session; Self : River_Seat_V1; X, Y : Integer_32);
   overriding procedure On_Window_Interaction
     (H : in out Session; Self : River_Seat_V1; Window : River_Window_V1);
   overriding procedure On_Op_Release (H : in out Session; Self : River_Seat_V1);
   overriding procedure On_Pressed (H : in out Session; Self : River_Pointer_Binding_V1);
   overriding procedure On_Pressed (H : in out Session; Self : River_Xkb_Binding_V1);
   overriding procedure On_Released (H : in out Session; Self : River_Xkb_Binding_V1);
   overriding procedure On_Stop_Repeat (H : in out Session; Self : River_Xkb_Binding_V1);
   overriding procedure On_Focus_Exclusive (H : in out Session; Self : River_Layer_Shell_Seat_V1);
   overriding procedure On_Focus_Non_Exclusive (H : in out Session; Self : River_Layer_Shell_Seat_V1);
   overriding procedure On_Focus_None (H : in out Session; Self : River_Layer_Shell_Seat_V1);

   overriding procedure On_Type_K (H : in out Session; Self : River_Input_Device_V1; Type_K : Unsigned_32);
   overriding procedure On_Accel_Profiles_Support
     (H : in out Session; Self : River_Libinput_Device_V1; Profiles : Unsigned_32);

   overriding procedure On_Global
     (H : in out Session; Self : Wl_Registry; Name : Unsigned_32; Interface_K : String; Version : Unsigned_32)
   is
      pragma Unreferenced (H);
      Input    : River_Input_Manager_V1;
      Libinput : River_Libinput_Config_V1;
      pragma Unreferenced (Input, Libinput);

      function V (Known : Unsigned_32) return Unsigned_32 is (Unsigned_32'Min (Version, Known));
   begin
      if Interface_K = "river_window_manager_v1" then
         Manager := Bind (Self, Name, V (River_Window_Manager_V1_Version));
      elsif Interface_K = "river_xkb_bindings_v1" then
         Key_Binds := Bind (Self, Name, V (River_Xkb_Bindings_V1_Version));
      elsif Interface_K = "river_layer_shell_v1" then
         Layers := Bind (Self, Name, V (River_Layer_Shell_V1_Version));
      elsif Interface_K = "river_input_manager_v1" then
         Input := Bind (Self, Name, V (River_Input_Manager_V1_Version));
      elsif Interface_K = "river_libinput_config_v1" and then Settings.Flat_Pointer then
         Libinput := Bind (Self, Name, V (River_Libinput_Config_V1_Version));
      elsif Interface_K = "wl_compositor" then
         Compositor := Bind (Self, Name, V (4));
      elsif Interface_K = "wp_viewporter" then
         Viewporter := Bind (Self, Name, 1);
      elsif Interface_K = "wp_single_pixel_buffer_manager_v1" then
         Pixels := Bind (Self, Name, 1);
      elsif Interface_K = "wp_cursor_shape_manager_v1" then
         Shapes := Bind (Self, Name, 1);
      end if;
   end On_Global;

   overriding procedure On_Unavailable (H : in out Session; Self : River_Window_Manager_V1) is
   begin
      raise Program_Error with "another window manager is running";
   end On_Unavailable;

   overriding procedure On_Finished (H : in out Session; Self : River_Window_Manager_V1) is
   begin
      Done := True;
   end On_Finished;

   ------------------------------------------------------------- screens

   procedure Use_Screen is
   begin
      --  Without a screen everything stays as it is until one comes back
      if not Screens.Is_Empty then
         S.Screen := Screens (1).Whole;
         S.Usable := (if Screens (1).Usable.Width > 0 then Screens (1).Usable else S.Screen);
      end if;
   end Use_Screen;

   overriding procedure On_Output (H : in out Session; Self : River_Window_Manager_V1; Id : River_Output_V1) is
   begin
      Screens.Append (Screen'(Output => Id, Layer => Get_Output (Layers, Id), others => <>));
   end On_Output;

   overriding procedure On_Position (H : in out Session; Self : River_Output_V1; X, Y : Integer_32) is
   begin
      for O of Screens loop
         if O.Output = Self then
            O.Whole.X := Coordinate_Of (X);
            O.Whole.Y := Coordinate_Of (Y);
         end if;
      end loop;
      Use_Screen;
   end On_Position;

   overriding procedure On_Dimensions
     (H : in out Session; Self : River_Output_V1; Width, Height : Integer_32) is
   begin
      for O of Screens loop
         if O.Output = Self then
            O.Whole.Width := Length_Of (Width);
            O.Whole.Height := Length_Of (Height);
         end if;
      end loop;
      Use_Screen;
   end On_Dimensions;

   overriding procedure On_Non_Exclusive_Area
     (H : in out Session; Self : River_Layer_Shell_Output_V1; X, Y, Width, Height : Integer_32) is
   begin
      for O of Screens loop
         if O.Layer = Self then
            O.Usable := (Coordinate_Of (X), Coordinate_Of (Y), Length_Of (Width), Length_Of (Height));
         end if;
      end loop;
      Use_Screen;
   end On_Non_Exclusive_Area;

   overriding procedure On_Removed (H : in out Session; Self : River_Output_V1) is
   begin
      for I in reverse 1 .. Screens.Last_Index loop
         if Screens (I).Output = Self then
            Destroy (Screens (I).Layer);
            Screens.Delete (I);
         end if;
      end loop;
      Destroy (Self);
      Use_Screen;
      for C of Clients loop
         C.Full := False;  --  river ends fullscreen along with the screen
      end loop;
   end On_Removed;

   ------------------------------------------------------------- windows

   overriding procedure On_Window (H : in out Session; Self : River_Window_Manager_V1; Id : River_Window_V1) is
   begin
      Clients.Append (Client'(Win => Id, Node => Get_Node (Id), others => <>));
   end On_Window;

   overriding procedure On_Closed (H : in out Session; Self : River_Window_V1) is
      I : constant Natural := Find (Self);
   begin
      if I > 0 then
         if Clients (I).Slot in Window then
            Remove (S, Clients (I).Slot);
         end if;
         Destroy (Clients (I).Node);
         Clients.Delete (I);
      end if;
      for C of Clients loop
         if C.Parent = Self then
            C.Parent := River_Window_V1 (Wl.Null_Object);
         end if;
      end loop;
      if Entered = Self then
         Entered := River_Window_V1 (Wl.Null_Object);
      end if;
      Destroy (Self);
   end On_Closed;

   overriding procedure On_App_Id (H : in out Session; Self : River_Window_V1; App_Id : String) is
   begin
      --  Without line breaks and the like, as it goes into the state file
      Clients (Find (Self)).App := To_Unbounded_String
        (String'([for C of App_Id => (if C in Character'First .. Character'Pred (' ') then '?' else C)]));
   end On_App_Id;

   overriding procedure On_Identifier (H : in out Session; Self : River_Window_V1; Identifier : String) is
   begin
      Clients (Find (Self)).Id := To_Unbounded_String (Identifier);
   end On_Identifier;

   overriding procedure On_Unreliable_Pid (H : in out Session; Self : River_Window_V1; Unreliable_Pid : Integer_32) is
   begin
      Clients (Find (Self)).Pid := Integer (Unreliable_Pid);
   end On_Unreliable_Pid;

   overriding procedure On_Parent (H : in out Session; Self : River_Window_V1; Parent : River_Window_V1) is
   begin
      Clients (Find (Self)).Parent := Parent;
   end On_Parent;

   overriding procedure On_Dimensions_Hint
     (H : in out Session; Self : River_Window_V1; Min_Width, Min_Height, Max_Width, Max_Height : Integer_32) is
   begin
      --  The same test as sway's
      Clients (Find (Self)).Fixed_Size :=
        Min_Width /= 0 and then Min_Height /= 0
        and then (Min_Width = Max_Width or else Min_Height = Max_Height);
   end On_Dimensions_Hint;

   overriding procedure On_Decoration_Hint (H : in out Session; Self : River_Window_V1; Hint : Unsigned_32) is
      C : Client renames Clients (Find (Self));
   begin
      C.Own_Frame := Hint in River_Window_V1_Decoration_Hint_Only_Supports_Csd
                           | River_Window_V1_Decoration_Hint_Prefers_Csd;
      C.Told := False;
   end On_Decoration_Hint;

   overriding procedure On_Dimensions (H : in out Session; Self : River_Window_V1; Width, Height : Integer_32) is
      C : Client renames Clients (Find (Self));
      Outer_Width  : constant Natural := Natural'Min (32_767, Length_Of (Width) + 2 * Settings.Border);
      Outer_Height : constant Natural := Natural'Min (32_767, Length_Of (Height) + 2 * Settings.Border);
   begin
      --  An X11 window can resize itself, so put it back
      if C.Tiled and then not C.Full
        and then C.Width = C.Asked.Width and then C.Height = C.Asked.Height
        and then (Length_Of (Width) /= C.Width or else Length_Of (Height) /= C.Height)
      then
         C.Told := False;
         Dirty;
      end if;
      C.Width := Length_Of (Width);
      C.Height := Length_Of (Height);
      if C.Slot not in Window or else C.Full or else not Loose (C.Slot) then
         return;
      elsif S.Nodes (C.Slot).Unsized then
         Settle (S, C.Slot, Outer_Width, Outer_Height);
      else
         declare
            A     : Box := S.Nodes (C.Slot).Area;
            Shown : constant Boolean := Anchored = C.Slot;
         begin
            --  The edge opposite to the one being dragged stays put
            if Shown and then Edge_X = Left then
               A.X := Clamped (Start_Area.X + Start_Area.Width - Outer_Width);
            end if;
            if Shown and then Edge_Y = Up then
               A.Y := Clamped (Start_Area.Y + Start_Area.Height - Outer_Height);
            end if;
            Place (S, C.Slot, (A.X, A.Y, Outer_Width, Outer_Height));
         end;
      end if;
      --  Its own choice needs no answer, and any other size has to be asked for again
      C.Asked.Width := C.Width;
      C.Asked.Height := C.Height;
   end On_Dimensions;

   overriding procedure On_Fullscreen_Requested
     (H : in out Session; Self : River_Window_V1; Output : River_Output_V1)
   is
      I : constant Natural := Find (Self);
   begin
      if Clients (I).Slot in Window then
         Set_Fullscreen (S, Clients (I).Slot, True);
      elsif Clients (I).Fresh then
         Clients (I).Full := True;  --  asked before it had a place
      end if;
   end On_Fullscreen_Requested;

   overriding procedure On_Exit_Fullscreen_Requested (H : in out Session; Self : River_Window_V1) is
      C : Client renames Clients (Find (Self));
   begin
      if C.Slot in Window then
         Set_Fullscreen (S, C.Slot, False);
      end if;
      --  Not left to Tell, which waits for a screen
      Exit_Fullscreen (Self);
      Inform_Not_Fullscreen (Self);
      C.Full := False;
      C.Told := False;
   end On_Exit_Fullscreen_Requested;

   --  Where the last thalweg had this window. Kind is ' ' if it did not know it.
   procedure Recall (Id : String; Home : out Tree.Node; Kind : out Character) is
      Text : constant String := ASCII.LF & To_String (Saved);
      From : constant Natural := (if Id = "" then 0 else Index (Text, ASCII.LF & Id & " "));
      Stop : Natural;
   begin
      Home := None;
      Kind := ' ';
      if From > 0 then
         Stop := Index (Text, " ", From + Id'Length + 2);
         Home := Tree.Node'Value (Text (From + Id'Length + 2 .. Stop - 1));
         Kind := Text (Stop + 1);
      end if;
   end Recall;

   function Starts_With_Any (App : Unbounded_String; Prefixes : Prefix_List) return Boolean is
     (for some P of Prefixes => Index (App, P.all) = 1);

   procedure Place_New (C : in out Client) is
      Home   : Tree.Node;
      Kind   : Character;
      Parent : constant Tree.Node := Slot_Of (C.Parent);
      Float  : Boolean;
   begin
      Recall (To_String (C.Id), Home, Kind);
      Float := C.Fixed_Size or else C.Parent /= River_Window_V1 (Wl.Null_Object)
        or else Starts_With_Any (C.App, Settings.Floating_Apps);
      Use_Ssd (C.Win);
      Set_Capabilities (C.Win, River_Window_V1_Capabilities_Fullscreen);
      for N in Window loop
         if C.Id /= "" and then Known (N) = C.Id then
            Known (N) := Null_Unbounded_String;
            C.Slot := N;
         end if;
      end loop;
      if C.Slot = None and then Kind = ' ' and then not Float and then C.Width = 0 then
         return;  --  GTK only tells a fixed size along with its first frame, so wait for that like sway
      end if;
      C.Fresh := False;
      C.Told := False;
      --  River leaves windows as the last thalweg had them
      Exit_Fullscreen (C.Win);
      Inform_Not_Fullscreen (C.Win);

      if C.Slot in Window then
         if C.Full then
            Set_Fullscreen (S, C.Slot, True);
            C.Full := False;
         end if;
         return;
      elsif Kind /= ' ' then
         Float := Kind /= 't';
      elsif Parent /= None and then S.Nodes (S.Current).Full = Parent then
         Set_Fullscreen (S, Parent, False);  --  or its dialog would open out of sight
      end if;
      if Kind = ' ' then
         Home := Take_Launch (C.Pid);
      end if;
      Add (S, (if Home in Workspace then Home else S.Current), Float, C.Slot);
      if C.Slot = None then
         Log ("more windows than the tree holds, this one stays unmanaged");
      elsif Kind = 's' and then Home = None then
         Stash (S, C.Slot);
      elsif Kind = 's' then
         S.Nodes (C.Slot).Scratch := True;
      end if;
      if C.Full and then C.Slot in Window then
         Set_Fullscreen (S, C.Slot, True);
      end if;
      C.Full := False;
   end Place_New;

   ------------------------------------------------------------- the seat

   overriding procedure On_Seat (H : in out Session; Self : River_Window_Manager_V1; Id : River_Seat_V1) is
      Layer_Seat : River_Layer_Shell_Seat_V1;
      pragma Unreferenced (Layer_Seat);
   begin
      if Seat /= River_Seat_V1 (Wl.Null_Object) then
         return;  --  one keyboard and mouse is enough
      end if;
      Seat := Id;
      Layer_Seat := Get_Seat (Layers, Id);
      if Settings.Cursor_Theme /= "" then
         Set_Xcursor_Theme (Id, Settings.Cursor_Theme, Settings.Cursor_Size);
      end if;
      for I in Keys'Range loop
         Keys (I) := Get_Xkb_Binding (Key_Binds, Id, Settings.Keys (I).Key, Settings.Keys (I).Mods);
      end loop;
      Buttons := [Get_Pointer_Binding (Id, Button_Left, Super), Get_Pointer_Binding (Id, Button_Right, Super)];
      Binds_Dirty := True;
   end On_Seat;

   overriding procedure On_Wl_Seat (H : in out Session; Self : River_Seat_V1; Name : Unsigned_32) is
      Real : Wl_Seat;
      pragma Unreferenced (Real);
   begin
      if Self = Seat then
         Real := Bind (Registry, Name, 1);
      end if;
   end On_Wl_Seat;

   --  Asking for the pointer before there is a mouse is fatal
   overriding procedure On_Capabilities (H : in out Session; Self : Wl_Seat; Capabilities : Unsigned_32) is
   begin
      if (Capabilities and Wl_Seat_Capability_Pointer) /= 0
        and then Shapes /= Wp_Cursor_Shape_Manager_V1 (Wl.Null_Object)
        and then Cursor = Wp_Cursor_Shape_Device_V1 (Wl.Null_Object)
      then
         Cursor := Get_Pointer (Shapes, Get_Pointer (Self));
      end if;
   end On_Capabilities;

   overriding procedure On_Pointer_Enter (H : in out Session; Self : River_Seat_V1; Window : River_Window_V1) is
   begin
      Entered := Window;
      Entered_Now := True;
   end On_Pointer_Enter;

   overriding procedure On_Pointer_Leave (H : in out Session; Self : River_Seat_V1) is
   begin
      Entered := River_Window_V1 (Wl.Null_Object);
   end On_Pointer_Leave;

   overriding procedure On_Pointer_Position (H : in out Session; Self : River_Seat_V1; X, Y : Integer_32) is
   begin
      Wm.X := Coordinate_Of (X);
      Wm.Y := Coordinate_Of (Y);
      Moved := True;
   end On_Pointer_Position;

   procedure Focus_On (N : Tree.Node) is
   begin
      if N /= None then
         Set_Focus (S, N);
         Focus_Asked := True;
      end if;
   end Focus_On;

   overriding procedure On_Window_Interaction
     (H : in out Session; Self : River_Seat_V1; Window : River_Window_V1)
   is
      N : constant Tree.Node := Slot_Of (Window);
   begin
      Focus_On (N);
      if N /= None then
         Raise_Floating (S, N);
      end if;
   end On_Window_Interaction;

   overriding procedure On_Focus_Exclusive (H : in out Session; Self : River_Layer_Shell_Seat_V1) is
   begin
      Layer_Has_Focus := True;
   end On_Focus_Exclusive;

   overriding procedure On_Focus_Non_Exclusive (H : in out Session; Self : River_Layer_Shell_Seat_V1) is
   begin
      Layer_Has_Focus := True;
   end On_Focus_Non_Exclusive;

   overriding procedure On_Focus_None (H : in out Session; Self : River_Layer_Shell_Seat_V1) is
   begin
      Layer_Has_Focus := False;
   end On_Focus_None;

   overriding procedure On_Session_Locked (H : in out Session; Self : River_Window_Manager_V1) is
   begin
      Locked := True;
      Binds_Dirty := True;
   end On_Session_Locked;

   overriding procedure On_Session_Unlocked (H : in out Session; Self : River_Window_Manager_V1) is
   begin
      Locked := False;
      Binds_Dirty := True;
   end On_Session_Unlocked;

   ------------------------------------------------------------- input devices

   overriding procedure On_Type_K (H : in out Session; Self : River_Input_Device_V1; Type_K : Unsigned_32) is
   begin
      if Type_K = River_Input_Device_V1_Type_Keyboard then
         Set_Repeat_Info (Self, Settings.Repeat_Rate, Settings.Repeat_Delay);
      end if;
   end On_Type_K;

   overriding procedure On_Accel_Profiles_Support
     (H : in out Session; Self : River_Libinput_Device_V1; Profiles : Unsigned_32)
   is
      subtype Raw is String (1 .. 8);
      function To_Raw is new Ada.Unchecked_Conversion (Long_Float, Raw);
      Speed    : constant Raw := To_Raw (Settings.Pointer_Speed);
      Accepted : River_Libinput_Result_V1;
      pragma Unreferenced (Accepted);
   begin
      if (Profiles and River_Libinput_Device_V1_Accel_Profiles_Flat) /= 0 then
         Accepted := Set_Accel_Profile (Self, River_Libinput_Device_V1_Accel_Profile_Flat);
         Accepted := Set_Accel_Speed (Self, Speed);
      end if;
   end On_Accel_Profiles_Support;

   ------------------------------------------------------------- keys

   procedure Run_Bind (B : Key_Bind) is
      Started : GNAT.OS_Lib.Process_Id;
      pragma Unreferenced (Started);
   begin
      if B.Act in Binds.Focus .. Binds.Send_To then
         Focus_Asked := True;
      end if;
      case B.Act is
         when Binds.Run => Started := Start (B.Command.all);
         when Binds.Close =>
            for C of Clients loop
               if C.Slot /= None and then Within (S, C.Slot, S.Focus) then
                  C.Doomed := True;
               end if;
            end loop;
         when Binds.Fullscreen => Toggle_Fullscreen (S);
         when Binds.Focus => Focus_Side (S, B.To);
         when Binds.Move => Move_Side (S, B.To);
         when Binds.Focus_Parent => Focus_Parent (S);
         when Binds.Focus_Layer => Focus_Other_Layer (S);
         when Binds.Focus_Next => Focus_Next (S);
         when Binds.Split => Split_Focus (S, B.Layout);
         when Binds.Toggle_Split => Toggle_Layout (S);
         when Binds.Toggle_Floating => Toggle_Floating (S);
         when Binds.Stash => To_Scratchpad (S);
         when Binds.Show_Stashed => Show_Scratchpad (S);
         when Binds.Go_To => Switch_To (S, B.Number);
         when Binds.Send_To => Move_To (S, B.Number);
         when Binds.Restart => Done := True;
         when Binds.Exit_Session =>
            if B.Command = null then
               Exit_Session (Manager);
            elsif Asking_To_Exit = GNAT.OS_Lib.Invalid_Pid then
               Asking_To_Exit := Start (B.Command.all);
            end if;
      end case;
   end Run_Bind;

   function Index_Of (Key : River_Xkb_Binding_V1) return Natural is
   begin
      for I in Keys'Range loop
         if Keys (I) = Key then
            return I;
         end if;
      end loop;
      return 0;
   end Index_Of;

   overriding procedure On_Pressed (H : in out Session; Self : River_Xkb_Binding_V1) is
      I : constant Natural := Index_Of (Self);
   begin
      if I = 0 or else (Locked and then not Settings.Keys (I).Locked) then
         return;
      end if;
      Run_Bind (Settings.Keys (I));
      Held := (if Settings.Keys (I).Release_Command = null then I else 0);
      Next_Repeat := Clock + Duration (Settings.Repeat_Delay) / 1000;
   end On_Pressed;

   overriding procedure On_Released (H : in out Session; Self : River_Xkb_Binding_V1) is
      I       : constant Natural := Index_Of (Self);
      Started : GNAT.OS_Lib.Process_Id;
      pragma Unreferenced (Started);
   begin
      if I = Held then
         Held := 0;
      end if;
      if I > 0 and then Settings.Keys (I).Release_Command /= null then
         Started := Start (Settings.Keys (I).Release_Command.all);
      end if;
   end On_Released;

   overriding procedure On_Stop_Repeat (H : in out Session; Self : River_Xkb_Binding_V1) is
   begin
      if Index_Of (Self) = Held then
         Held := 0;
      end if;
   end On_Stop_Repeat;

   ------------------------------------------------------------- mouse operations

   overriding procedure On_Pressed (H : in out Session; Self : River_Pointer_Binding_V1) is
   begin
      Pressed := (if Self = Buttons (1) then Move_Tiled else Resize_Tiled);
      Pressed_On := None;
   end On_Pressed;

   overriding procedure On_Pointer_Move_Requested
     (H : in out Session; Self : River_Window_V1; Seat : River_Seat_V1) is
   begin
      Pressed := Move_Tiled;
      Pressed_On := Slot_Of (Self);
   end On_Pointer_Move_Requested;

   overriding procedure On_Pointer_Resize_Requested
     (H : in out Session; Self : River_Window_V1; Seat : River_Seat_V1; Edges : Unsigned_32) is
   begin
      Pressed := Resize_Tiled;
      Pressed_On := Slot_Of (Self);
      Edge_X := (if (Edges and River_Window_V1_Edges_Left) /= 0 then Left
                 elsif (Edges and River_Window_V1_Edges_Right) /= 0 then Right else Centre);
      Edge_Y := (if (Edges and River_Window_V1_Edges_Top) /= 0 then Up
                 elsif (Edges and River_Window_V1_Edges_Bottom) /= 0 then Down else Centre);
   end On_Pointer_Resize_Requested;

   overriding procedure On_Op_Release (H : in out Session; Self : River_Seat_V1) is
   begin
      Released := True;
   end On_Op_Release;

   procedure Set_Cursor (Shape : Unsigned_32) is
   begin
      if Cursor /= Wp_Cursor_Shape_Device_V1 (Wl.Null_Object) then
         Set_Shape (Cursor, 0, Shape);
      end if;
   end Set_Cursor;

   procedure Begin_Operation is
      By_App   : constant Boolean := Pressed_On /= None;
      N        : constant Tree.Node := (if By_App then Pressed_On else Window_At (S, X, Y));
      Resizing : constant Boolean := Pressed = Resize_Tiled;
      Floating : Boolean;
      Area     : Box;
   begin
      Pressed := Idle;
      Pressed_On := None;
      if Op /= Idle or else Locked or else N = None or else not Visible (N)
        or else S.Nodes (S.Current).Full /= None
      then
         return;
      end if;
      Floating := Is_Floating (S, N);
      if By_App and then not Floating then
         return;  --  sway only lets floating windows be moved by their title bar
      end if;

      Focus_On (N);
      Raise_Floating (S, N);
      Dragged := (if Floating then Root_Of (S, N) else N);
      Area := S.Nodes (Dragged).Area;
      Start_Area := Area;
      Start_X := X;
      Start_Y := Y;
      Released := False;
      Target := (others => <>);
      Op := (if Resizing then (if Floating then Resize_Floating else Resize_Tiled)
             else (if Floating then Move_Floating else Move_Tiled));

      if Resizing then
         if not By_App then
            Edge_X := (if X > Area.X + Area.Width / 2 then Right else Left);
            Edge_Y := (if Y > Area.Y + Area.Height / 2 then Down else Up);
         end if;
         Beside_X := (if Edge_X = Centre then None else Resizable (S, N, Edge_X));
         Beside_Y := (if Edge_Y = Centre then None else Resizable (S, N, Edge_Y));
         Extent_X := S.Nodes (Beside_X).Area.Width;
         Extent_Y := S.Nodes (Beside_Y).Area.Height;
         Set_Cursor
           (case Edge_Y is
               when Up     => (case Edge_X is
                                  when Left   => Wp_Cursor_Shape_Device_V1_Shape_Nw_Resize,
                                  when Right  => Wp_Cursor_Shape_Device_V1_Shape_Ne_Resize,
                                  when others => Wp_Cursor_Shape_Device_V1_Shape_N_Resize),
               when Down   => (case Edge_X is
                                  when Left   => Wp_Cursor_Shape_Device_V1_Shape_Sw_Resize,
                                  when Right  => Wp_Cursor_Shape_Device_V1_Shape_Se_Resize,
                                  when others => Wp_Cursor_Shape_Device_V1_Shape_S_Resize),
               when others => (if Edge_X = Left then Wp_Cursor_Shape_Device_V1_Shape_W_Resize
                               else Wp_Cursor_Shape_Device_V1_Shape_E_Resize));
      else
         Set_Cursor (Wp_Cursor_Shape_Device_V1_Shape_Grab);
      end if;
      Anchored := (if Op = Resize_Floating then Dragged else None);
      Op_Start_Pointer (Seat);
   end Begin_Operation;

   procedure Go_On_With_Operation is
      Right_By : constant Integer := X - Start_X;
      Down_By  : constant Integer := Y - Start_Y;

      --  How far a size is from what the pointer says it should be
      function Missing (Edge : Side; Start, Now, By : Integer) return Coordinate is
        (Clamped (Start + (if Edge in Right | Down then By else -By) - Now));

      A : Box := Start_Area;
   begin
      if not S.Nodes (Dragged).Used or else Workspace_Of (S, Dragged) /= S.Current
        or else S.Nodes (S.Current).Full /= None or else Locked
      then
         Released := True;
         Target := (others => <>);
      elsif Right_By = 0 and then Down_By = 0 and then not Moved then
         null;
      else
         case Op is
            when Idle => null;
            when Move_Tiled =>
               if Right_By /= 0 or else Down_By /= 0 or else Target /= (others => <>) then
                  Aim (S, Dragged, X, Y, Target);
               end if;
            when Move_Floating =>
               A := S.Nodes (Dragged).Area;
               A.X := Clamped (Start_Area.X + Right_By);
               A.Y := Clamped (Start_Area.Y + Down_By);
               Place (S, Dragged, A);
            when Resize_Tiled =>
               if Beside_X /= None then
                  Resize (S, Beside_X, Edge_X,
                          Missing (Edge_X, Extent_X, S.Nodes (Beside_X).Area.Width, Right_By));
               end if;
               if Beside_Y /= None then
                  Resize (S, Beside_Y, Edge_Y,
                          Missing (Edge_Y, Extent_Y, S.Nodes (Beside_Y).Area.Height, Down_By));
               end if;
            when Resize_Floating =>
               if Edge_X /= Centre then
                  A.Width := Integer'Max (75, Integer'Min
                    (S.Screen.Width, A.Width + Missing (Edge_X, 0, 0, Right_By)));
               end if;
               if Edge_Y /= Centre then
                  A.Height := Integer'Max (50, Integer'Min
                    (S.Screen.Height, A.Height + Missing (Edge_Y, 0, 0, Down_By)));
               end if;
               if Edge_X = Left then
                  A.X := Clamped (Start_Area.X + Start_Area.Width - A.Width);
               end if;
               if Edge_Y = Up then
                  A.Y := Clamped (Start_Area.Y + Start_Area.Height - A.Height);
               end if;
               Place (S, Dragged, A);
         end case;
      end if;

      if Released then
         if Op = Move_Tiled and then Dragged in Window then
            Release (S, Dragged, Target);
         end if;
         Op := Idle;
         Dragged := None;
         Op_End (Seat);
         Set_Cursor (Wp_Cursor_Shape_Device_V1_Shape_Default);
      end if;
   end Go_On_With_Operation;

   ------------------------------------------------------------- manage: sizes, focus and keys

   procedure Tell (C : in out Client) is
      Home : constant Tree.Node := Workspace_Of (S, C.Slot);
      Full : constant Boolean := Home /= None and then S.Nodes (Home).Full = C.Slot;
      Area : Box;
   begin
      if C.Resizing and then Op = Idle then
         Inform_Resize_End (C.Win);
         C.Resizing := False;
      end if;

      if Full /= C.Full and then not Screens.Is_Empty then
         if Full then
            Fullscreen (C.Win, Screens (1).Output);
            Inform_Fullscreen (C.Win);
         else
            Exit_Fullscreen (C.Win);
            Inform_Not_Fullscreen (C.Win);
         end if;
         C.Full := Full;
         C.Told := False;
      end if;

      if not C.Told or else C.Tiled = Loose (C.Slot) then
         C.Tiled := not Loose (C.Slot);
         Set_Tiled (C.Win, (if C.Tiled then All_Edges else River_Window_V1_Edges_None));
         if C.Own_Frame and then not C.Tiled then
            Use_Csd (C.Win);
         else
            Use_Ssd (C.Win);
         end if;
      end if;

      if not C.Full and then (not C.Told or else Visible (C.Slot)) then
         Area := S.Nodes (C.Slot).Area;
         if S.Nodes (C.Slot).Unsized then
            Area := (others => <>);  --  its own choice
         else
            Area := Content (if Area.Width = 0 then S.Usable else Area);
         end if;
         if not C.Told or else Area.Width /= C.Asked.Width or else Area.Height /= C.Asked.Height then
            if Op in Resize_Tiled | Resize_Floating and then not C.Resizing then
               Inform_Resize_Start (C.Win);
               C.Resizing := True;
            end if;
            Propose_Dimensions (C.Win, Integer_32 (Area.Width), Integer_32 (Area.Height));
            C.Asked := Area;
            C.Told := True;
         end if;
      end if;
   end Tell;

   procedure Update_Binds is
   begin
      for I in Keys'Range loop
         if Locked and then not Settings.Keys (I).Locked then
            Disable (Keys (I));
         else
            Set_Layout_Override (Keys (I), 0);  --  the same keys in every keyboard layout
            Enable (Keys (I));
         end if;
      end loop;
      for B of Buttons loop
         if Locked then
            Disable (B);
         else
            Enable (B);
         end if;
      end loop;
      Held := 0;
      Binds_Dirty := False;
   end Update_Binds;

   overriding procedure On_Manage_Start (H : in out Session; Self : River_Window_Manager_V1) is
   begin
      --  River only tells the room beside panels in the next round, so do not lay out windows twice
      if not Ready and then (Screens.Is_Empty or else Screens (1).Usable.Width = 0) then
         Manage_Finish (Self);
         return;
      end if;

      if Op = Idle then
         Anchored := None;
      end if;
      for C of Clients loop
         if C.Fresh then
            Place_New (C);
         end if;
      end loop;
      if not Ready then
         for N in Window loop
            if S.Nodes (N).Used and then (for all C of Clients => C.Slot /= N) then
               Remove (S, N);  --  closed while there was no thalweg
            end if;
         end loop;
      end if;
      if Restoring in Workspace then
         Switch_To (S, Restoring);
         Restoring := None;
         for C of Clients loop
            if C.Slot in Window and then Visible (C.Slot) and then Index (Saved, To_String (C.Id) & " ") = 1 then
               Set_Focus (S, C.Slot);
            end if;
         end loop;
      end if;

      if Seat /= River_Seat_V1 (Wl.Null_Object) then
         if Binds_Dirty then
            Update_Binds;
         end if;
         --  Not when a window slid under a resting pointer, or is only in view because thalweg was away
         if Entered_Now and then Moved and then Op = Idle and then not Locked
           and then Visible (Slot_Of (Entered))
         then
            Focus_On (Slot_Of (Entered));
         end if;
         Entered_Now := False;
         if Pressed /= Idle then
            Begin_Operation;
         end if;
         if Op /= Idle then
            Go_On_With_Operation;
         end if;
         Moved := False;
      end if;

      Arrange (S);
      for C of Clients loop
         if C.Slot /= None then
            Tell (C);
         elsif not C.Told then
            Propose_Dimensions (C.Win, 0, 0);
            C.Told := True;
         end if;
         if C.Doomed then
            Close (C.Win);
            C.Doomed := False;
         end if;
      end loop;

      --  Repeat the focus every time: river 0.5.2 can crash if the focused window closes without it
      if Seat /= River_Seat_V1 (Wl.Null_Object) and then (Focus_Asked or else not Layer_Has_Focus) then
         if S.Focus in Window then
            for C of Clients loop
               if C.Slot = S.Focus then
                  Focus_Window (Seat, C.Win);
               end if;
            end loop;
         else
            Clear_Focus (Seat);
         end if;
         Focus_Asked := False;
      end if;
      if not Screens.Is_Empty then
         Set_Default (Screens (1).Layer);
      end if;
      Manage_Finish (Self);
      Ready := True;
   end On_Manage_Start;

   ------------------------------------------------------------- render: positions, borders and order

   procedure Draw (C : Client) is
      function Part (Colour, Shift : Unsigned_32) return Unsigned_32 is
        ((Shift_Right (Colour, Natural (Shift)) and 16#FF#) * 16#0101_0101#);

      Inside : constant Box := Content (S.Nodes (C.Slot).Area);
      Colour : constant Unsigned_32 :=
        (case Look_Of (S, C.Slot) is
            when Focused          => Settings.Focused_Colour,
            when Focused_Inactive => Settings.Focused_Inactive_Colour,
            when Unfocused        => Settings.Unfocused_Colour);
      Cut    : constant Boolean := C.Width > Inside.Width or else C.Height > Inside.Height;
   begin
      Show (C.Win);
      Place_Top (C.Node);
      --  An app that did not take all of its place sits in the middle of it
      Set_Position (C.Node,
                    Integer_32 (Inside.X + Integer'Max (0, Inside.Width - C.Width) / 2),
                    Integer_32 (Inside.Y + Integer'Max (0, Inside.Height - C.Height) / 2));
      if Cut then
         Set_Content_Clip_Box (C.Win, 0, 0, Integer_32 (Inside.Width), Integer_32 (Inside.Height));
      else
         Set_Content_Clip_Box (C.Win, 0, 0, 0, 0);
      end if;
      Set_Borders (C.Win, (if C.Own_Frame and then Loose (C.Slot) then River_Window_V1_Edges_None else All_Edges),
                   Settings.Border,
                   Part (Colour, 16), Part (Colour, 8), Part (Colour, 0), Unsigned_32'Last);
   end Draw;

   procedure Hide_Mark is
   begin
      if Mark_Shown then
         Destroy (Mark_Node);
         Destroy (Mark_Shell);
         Destroy (Mark_Port);
         Destroy (Mark);
         Mark_Shown := False;
         Mark_Width := 0;
      end if;
   end Hide_Mark;

   procedure Show_Mark (B : Box) is
      function Half (Shift : Natural) return Unsigned_32 is
        ((Shift_Right (Settings.Drop_Colour, Shift) and 16#FF#) * 16#0101_0101# / 2);
   begin
      if not Mark_Shown then
         if Pixel = Wl_Buffer (Wl.Null_Object) then
            Pixel := Create_U32_Rgba_Buffer (Pixels, Half (16), Half (8), Half (0), Unsigned_32'Last / 2);
         end if;
         Mark := Create_Surface (Compositor);
         Mark_Shell := Get_Shell_Surface (Manager, Mark);
         Mark_Node := Get_Node (Mark_Shell);
         Mark_Port := Get_Viewport (Viewporter, Mark);
         Mark_Shown := True;
      end if;
      Set_Position (Mark_Node, Integer_32 (B.X), Integer_32 (B.Y));
      Place_Top (Mark_Node);
      if B.Width /= Mark_Width or else B.Height /= Mark_Height then
         Set_Destination (Mark_Port, Integer_32 (B.Width), Integer_32 (B.Height));
         Attach (Mark, Pixel, 0, 0);
         Damage_Buffer (Mark, 0, 0, 1, 1);
         Sync_Next_Commit (Mark_Shell);  --  so that size and position change in the same frame
         Commit (Mark);
         Mark_Width := B.Width;
         Mark_Height := B.Height;
      end if;
   end Show_Mark;

   overriding procedure On_Render_Start (H : in out Session; Self : River_Window_Manager_V1) is
      Root : Tree.Node;
   begin
      if not Ready then
         Render_Finish (Self);
         return;
      end if;

      --  Tiled windows at the bottom, then the floating ones from back to front
      for C of Clients loop
         if C.Fresh then
            Hide (C.Win);
            if C.Width > 0 then
               Manage_Dirty (Self);
            end if;
         elsif C.Slot = None then
            Place_Top (C.Node);
         elsif not Visible (C.Slot) then
            Hide (C.Win);
         elsif not Is_Floating (S, C.Slot) then
            Draw (C);
         end if;
      end loop;
      Root := S.Nodes (S.Current).First (Floating);
      while Root /= None loop
         for C of Clients loop
            if C.Slot /= None and then Visible (C.Slot) and then Within (S, C.Slot, Root) then
               Draw (C);
            end if;
         end loop;
         Root := S.Nodes (Root).Next;
      end loop;

      if Op = Move_Tiled and then Target.Shape.Width > 0 and then Target.Shape.Height > 0 then
         Show_Mark (Target.Shape);
      else
         Hide_Mark;
      end if;
      Render_Finish (Self);
   end On_Render_Start;

   ------------------------------------------------------------- requests from other programs

   Requests : Socket_Type := No_Socket;

   procedure Listen is
      Ignored : Boolean;
   begin
      GNAT.OS_Lib.Delete_File (Socket_File, Ignored);
      Create_Socket (Requests, Family_Unix, Socket_Datagram);
      Set_Close_On_Exec (Requests, True, Ignored);
      Bind_Socket (Requests, Unix_Socket_Address (Socket_File));
   exception
      when X : Socket_Error =>
         Log ("no requests from other programs: " & Ada.Exceptions.Exception_Message (X));
         Requests := No_Socket;
   end Listen;

   --  Anything that is not a command is ignored, and so is everything while the screen is locked
   procedure Receive is
      Data : Stream_Element_Array (1 .. Longest + 1);
      Last : Stream_Element_Offset;
      Text : String (1 .. Longest);
      M    : Message;
   begin
      Receive_Socket (Requests, Data, Last);
      if Last > Longest or else Locked then
         return;
      end if;
      for I in 1 .. Last loop
         Text (Integer (I)) := Character'Val (Data (I));
      end loop;
      M := Parse (Text (1 .. Integer (Last)));
      if M.Window = "" then
         Run_Bind (M.Bind);
      else
         for C of Clients loop
            if C.Slot in Window and then C.Id = M.Window then
               Send (S, C.Slot, M.Bind.Number);
            end if;
         end loop;
      end if;
      Dirty;
   exception
      when Socket_Error | Constraint_Error => null;
   end Receive;

   ------------------------------------------------------------- main loop

   procedure Run is
      H        : aliased Session;
      Wait     : Integer;
      Finished : GNAT.OS_Lib.Process_Id;
      Good     : Boolean;
      Ignored  : GNAT.OS_Lib.Process_Id with Unreferenced;
      Watched  : Wl.Poll_Array (1 .. 1);
      Normal   : aliased constant Interfaces.C.int := 0;
      Unused   : Interfaces.C.int with Unreferenced;
   begin
      --  Programs started from here must not inherit the priority that ananicy gives thalweg
      Unused := Set_Scheduler (0, Reset_On_Fork, Normal'Access);
      Load;
      Reset (S);
      Load_Layout;
      S.Gap := Settings.Gap;
      S.Border := Settings.Border;
      Set_Handler (H'Unchecked_Access);
      Registry := Get_Registry (Wl_Display (Wl.Connect));
      Wl.Dispatch;
      if Manager = River_Window_Manager_V1 (Wl.Null_Object) then
         raise Program_Error with "this compositor is not river";
      end if;
      Wl.Dispatch;  --  raises if another thalweg is running, whose socket has to stay
      Listen;
      Watched (1) := (Fd => (if Requests = No_Socket then -1 else Interfaces.C.int (To_C (Requests))),
                      Events => Wl.Poll_In, others => <>);

      while not Done loop
         Wait := -1;
         if Held > 0 then
            if Clock >= Next_Repeat then
               Run_Bind (Settings.Keys (Held));
               Dirty;
               Next_Repeat := Clock + 1.0 / Settings.Repeat_Rate;
            end if;
            Wait := Integer'Max (0, Integer ((Next_Repeat - Clock) * 1000));
         end if;
         if Asking_To_Exit /= GNAT.OS_Lib.Invalid_Pid then
            Wait := (if Wait < 0 then 100 else Integer'Min (Wait, 100));
         end if;
         Wl.Dispatch (Wait, Watched);
         if Watched (1).Revents /= 0 then
            Receive;
         end if;

         if Ready then
            if Op = Idle then
               Save;
            end if;
            if not Started_Up and then Settings.Startup /= "" then
               Ignored := Start (Settings.Startup);
            end if;
            Started_Up := True;
         end if;
         loop
            GNAT.OS_Lib.Non_Blocking_Wait_Process (Finished, Good);
            exit when Finished = GNAT.OS_Lib.Invalid_Pid;
            if Finished = Asking_To_Exit then
               Asking_To_Exit := GNAT.OS_Lib.Invalid_Pid;
               if Good then
                  Exit_Session (Manager);
               end if;
            end if;
         end loop;
      end loop;
      if Ready then
         Save_Layout;
      end if;
   end Run;

end Wm;
