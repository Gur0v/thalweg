--  Without arguments: named cases, then random commands with the tree checked after each one.
--  With "-": run commands from standard input and print the tree after each (used by like_sway.py).
with Ada.Command_Line;
with Ada.Numerics.Discrete_Random;
with Ada.Strings.Fixed;     use Ada.Strings.Fixed;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;
with Ada.Text_IO;           use Ada.Text_IO;
with Tree;                  use Tree;

procedure Tree_Test is

   S    : State;
   Name : array (Window) of Character := [others => '?'];
   Next : Character := 'A';

   procedure Start (Height : Positive := 1080) is
   begin
      Reset (S);
      S.Screen := (0, 0, 1920, 1080);
      S.Usable := (0, 0, 1920, Height);
      S.Gap := 3;
      S.Border := 2;
      Next := 'A';
   end Start;

   procedure Open (Float : Boolean := False) is
      N : Node;
   begin
      Add (S, S.Current, Float, N);
      if N in Window then
         Name (N) := Next;
         Next := (if Next = 'Z' then 'A' else Character'Succ (Next));
         if Float then
            Settle (S, N, 704, 504);
         end if;
      end if;
   end Open;

   procedure Close is
      Doomed : Node;
      Root   : constant Node := S.Focus;
   begin
      for I in Window loop
         exit when Root = None;
         if S.Nodes (I).Used and then Within (S, I, Root) then
            Doomed := I;
            Remove (S, Doomed);
         end if;
      end loop;
   end Close;

   function Image (N : Integer) return String is (Trim (N'Image, Ada.Strings.Left));

   --  H[A *V[B C]] : letters are windows, * marks the focus
   function Show (N : Node; Sizes : Boolean := False) return String is
      R     : Unbounded_String;
      Child : Node;
      E     : Tree.Element renames S.Nodes (N);
      Area  : constant String :=
        (if Sizes then "(" & Image (E.Area.X) & "," & Image (E.Area.Y) & " "
         & Image (E.Area.Width) & "x" & Image (E.Area.Height) & ")" else "");
   begin
      if S.Focus = N then
         Append (R, "*");
      end if;
      if N in Window then
         return To_String (R) & Name (N) & Area;
      end if;
      Append (R, (if E.Layout = Horizontal then "H[" else "V["));
      Child := E.First (Tiled);
      while Child /= None loop
         Append (R, Show (Child, Sizes));
         Child := S.Nodes (Child).Next;
         if Child /= None then
            Append (R, " ");
         end if;
      end loop;
      Append (R, "]");
      Child := E.First (Floating);
      while Child /= None loop
         Append (R, " +" & Show (Child, Sizes));
         Child := S.Nodes (Child).Next;
      end loop;
      return To_String (R);
   end Show;

   --  What should be on the screen: "A 3 3 1914 1074 FOCUSED; ..."
   function Shown return String is
      Full : constant Node := S.Nodes (S.Current).Full;
      R    : Unbounded_String;
   begin
      for N in Window loop
         if S.Nodes (N).Used and then Workspace_Of (S, N) = S.Current and then Full in None | N then
            declare
               A : constant Box := (if Full = N then S.Screen else S.Nodes (N).Area);
            begin
               Append (R, Name (N) & " " & Image (A.X) & " " & Image (A.Y) & " " & Image (A.Width) & " "
                       & Image (A.Height) & " " & (if Full = N then "FULL" else Look_Of (S, N)'Image) & ";");
            end;
         end if;
      end loop;
      return To_String (R);
   end Shown;

   procedure Drag (Source : Node; X, Y : Coordinate) is
      D : Drop;
   begin
      Arrange (S);
      if Source in Window then
         Set_Focus (S, Source);
         Aim (S, Source, X, Y, D);
         Release (S, Source, D);
      end if;
   end Drag;

   procedure Run (Command : String) is
      Space : constant Natural := Index (Command & " ", " ");
      Verb  : constant String := Command (Command'First .. Space - 1);
      Rest  : constant String := Command (Natural'Min (Space + 1, Command'Last + 1) .. Command'Last);
   begin
      if Verb = "open" then Open;
      elsif Verb = "dialog" then Open (Float => True);
      elsif Verb = "close" then Close;
      elsif Verb = "focus" then Focus_Side (S, Side'Value (Rest));
      elsif Verb = "move" then Move_Side (S, Side'Value (Rest));
      elsif Verb = "parent" then Focus_Parent (S);
      elsif Verb = "splith" then Split_Focus (S, Horizontal);
      elsif Verb = "splitv" then Split_Focus (S, Vertical);
      elsif Verb = "toggle" then Toggle_Layout (S);
      elsif Verb = "float" then
         Toggle_Floating (S);
         for N in Window loop
            if S.Nodes (N).Unsized then
               Settle (S, N, 704, 504);
            end if;
         end loop;
      elsif Verb = "layer" then Focus_Other_Layer (S);
      elsif Verb = "next" then Focus_Next (S);
      elsif Verb = "full" then Toggle_Fullscreen (S);
      elsif Verb = "stash" then To_Scratchpad (S);
      elsif Verb = "show" then Show_Scratchpad (S);
      elsif Verb = "goto" then Switch_To (S, Workspace'Value (Rest));
      elsif Verb = "send" and then Rest (Rest'First) in 'A' .. 'Z' then
         for N in Window loop
            if S.Nodes (N).Used and then Name (N) = Rest (Rest'First) then
               Send (S, N, Workspace'Value (Rest (Rest'First + 2 .. Rest'Last)));
               exit;
            end if;
         end loop;
      elsif Verb = "send" then Move_To (S, Workspace'Value (Rest));
      elsif Verb = "drag" then
         declare
            A : constant Natural := Index (Rest, " ");
            B : constant Natural := Index (Rest, " ", A + 1);
         begin
            for N in Window loop
               if Workspace_Of (S, N) = S.Current and then Name (N) = Rest (Rest'First) then
                  Drag (N, Integer'Value (Rest (A + 1 .. B - 1)), Integer'Value (Rest (B + 1 .. Rest'Last)));
                  exit;
               end if;
            end loop;
         end;
      else
         raise Constraint_Error with "unknown command " & Command;
      end if;
      Arrange (S);
   end Run;

   procedure Expect (Commands, Result : String; Sizes : Boolean := False) is
      From : Positive := Commands'First;
      Stop : Natural;
   begin
      Start;
      while From <= Commands'Last loop
         Stop := Index (Commands & ",", ",", From);
         Run (Trim (Commands (From .. Stop - 1), Ada.Strings.Both));
         From := Stop + 1;
      end loop;
      if Show (S.Current, Sizes) /= Result then
         raise Program_Error with Commands & ": got " & Show (S.Current, Sizes) & ", expected " & Result;
      end if;
   end Expect;

   --  Links agree with each other, nothing is lost and tiles fill their parent exactly
   procedure Check is
      Reached : array (Node) of Boolean := [others => False];

      procedure Visit (N : Node; On : Layer) is
         Child : Node := S.Nodes (N).First (On);
         Prev  : Node := None;
         A     : constant Box := S.Nodes (N).Area;
         Edge  : Integer := (if S.Nodes (N).Layout = Horizontal then A.X else A.Y);
      begin
         while Child /= None loop
            pragma Assert (not Reached (Child) and then S.Nodes (Child).Used);
            Reached (Child) := True;
            pragma Assert (S.Nodes (Child).Parent = N and then S.Nodes (Child).Prev = Prev);
            pragma Assert (S.Nodes (Child).On = On);
            if On = Tiled then
               declare
                  B : constant Box := S.Nodes (Child).Area;
               begin
                  if S.Nodes (N).Layout = Horizontal then
                     pragma Assert (B.X = Edge and then B.Y = A.Y and then B.Height = A.Height);
                     Edge := B.X + B.Width;
                  else
                     pragma Assert (B.Y = Edge and then B.X = A.X and then B.Width = A.Width);
                     Edge := B.Y + B.Height;
                  end if;
                  if S.Nodes (Child).Next = None then
                     pragma Assert (Edge = (if S.Nodes (N).Layout = Horizontal
                                            then A.X + A.Width else A.Y + A.Height));
                  else
                     Edge := (if S.Nodes (N).Layout = Horizontal
                              then S.Nodes (S.Nodes (Child).Next).Area.X
                              else S.Nodes (S.Nodes (Child).Next).Area.Y);
                  end if;
               end;
            end if;
            if Child in Split then
               pragma Assert (S.Nodes (Child).First (Tiled) /= None);
               Visit (Child, Tiled);
            end if;
            Prev := Child;
            Child := S.Nodes (Child).Next;
         end loop;
         pragma Assert (S.Nodes (N).Last (On) = Prev);
      end Visit;
   begin
      for W in Workspace loop
         Visit (W, Tiled);
         Visit (W, Floating);
         pragma Assert (S.Nodes (W).Full = None or else Workspace_Of (S, S.Nodes (W).Full) = W);
      end loop;
      for N in Window'First .. Node'Last loop
         if S.Nodes (N).Used and then S.Nodes (N).Parent = None then
            pragma Assert (S.Nodes (N).Scratch);  --  the only way to be off every workspace
            Reached (N) := True;
            Visit (N, Tiled);
         end if;
      end loop;
      for N in Window'First .. Node'Last loop
         pragma Assert (Reached (N) = S.Nodes (N).Used);
      end loop;
      pragma Assert (S.Focus /= None and then S.Nodes (S.Focus).Used);
      pragma Assert (Workspace_Of (S, S.Focus) = S.Current);
   end Check;

   --  Focus_Next visits every window on the workspace once before it starts over
   procedure Check_Round is
      Before  : constant State := S;
      Visited : array (Window) of Boolean := [others => False];
   begin
      if S.Nodes (S.Current).Full = None then
         for N in Window loop
            if S.Nodes (N).Used and then Workspace_Of (S, N) = S.Current then
               Focus_Next (S);
               pragma Assert (S.Focus in Window and then not Visited (S.Focus));
               Visited (S.Focus) := True;
            end if;
         end loop;
         S := Before;
      end if;
   end Check_Round;

   procedure Random_Commands (Count : Positive) is
      subtype Percent is Integer range 0 .. 99;
      package Numbers is new Ada.Numerics.Discrete_Random (Percent);
      G    : Numbers.Generator;
      Open_Windows : Natural;
      function Pick return Percent is (Numbers.Random (G));
      function Any_Side return String is (Side'Image (Side'Val (1 + Pick mod 4)));
      Command : Unbounded_String;
   begin
      Numbers.Reset (G, 1);
      Start;
      for I in 1 .. Count loop
         Open_Windows := 0;
         for N in Window loop
            Open_Windows := Open_Windows + Boolean'Pos (S.Nodes (N).Used);
         end loop;
         Command := To_Unbounded_String
           (case Pick is
               when 0 .. 13  => (if Open_Windows < 8 or else Pick = 0 then "open" else "close"),
               when 14 .. 15 => "dialog",
               when 16 .. 24 => "close",
               when 25 .. 36 => "focus " & Any_Side,
               when 37 .. 53 => "move " & Any_Side,
               when 54 .. 60 => "parent",
               when 61 .. 64 => "splith",
               when 65 .. 68 => "splitv",
               when 69 .. 73 => "toggle",
               when 74 .. 77 => "float",
               when 78       => "layer",
               when 79       => "next",
               when 80 .. 81 => "full",
               when 82 .. 84 => "stash",
               when 85 .. 87 => "show",
               when 88 .. 89 => "goto" & Integer'Image (1 + Pick mod 3),
               when 90 .. 91 => "send" & Integer'Image (1 + Pick mod 3),
               when 92 .. 93 => "send " & Character'Val (65 + Pick mod 26) & Integer'Image (1 + Pick mod 3),
               when others   => "");
         if Command = "" then
            Drag (Window'Val (11 + Pick mod 8), Pick * 20, Pick * 11);
            Arrange (S);
         else
            Run (To_String (Command));
         end if;
         begin
            if Command = "next" then
               Check_Round;
            end if;
            Check;
         exception
            when others =>
               Put_Line ("broken after" & I'Image & ": " & To_String (Command) & ": " & Show (S.Current));
               raise;
         end;
      end loop;
   end Random_Commands;

begin
   if Ada.Command_Line.Argument_Count > 0 then
      Start (Height => Integer'Value (Ada.Command_Line.Argument (1)));
      while not End_Of_File loop
         Run (Get_Line);
         Put_Line (if Ada.Command_Line.Argument_Count > 1 then Shown else Show (S.Current, Sizes => True));
         Flush;
      end loop;
      return;
   end if;

   --  Results taken from sway 1.12
   Expect ("open, open, splitv, open, close", "H[A V[*B]]");
   Expect ("open, open, toggle", "H[V[A *B]]");
   Expect ("open, toggle", "H[V[*A]]");
   Expect ("open, open, open, open",
           "H[A(3,3 476x1074) B(482,3 476x1074) C(961,3 476x1074) *D(1440,3 477x1074)]", True);
   Expect ("open, open, splith, open", "H[A(3,3 956x1074) H[B(962,3 476x1074) *C(1441,3 476x1074)]]", True);
   Expect ("open, open, open, focus left, move down", "V[H[A C] *B]");
   Expect ("open, open, splitv, open, parent, close", "H[*A]");
   Expect ("open, open, splitv, open, parent, move left", "H[*V[B C] A]");
   Expect ("open, open, splitv, open, focus left, move right", "H[V[B *A C]]");
   Expect ("open, open, open, focus left, float, float", "H[A C *B]");
   Expect ("open, open, focus right", "H[*A B]");
   Expect ("open, stash, show", "H[] +*A");
   Expect ("open, open, stash, open, stash, show, show, show", "H[A] +*C");
   Expect ("open, open, splitv, open, parent, send 5, goto 5", "V[B *C]");
   Expect ("open, open, splitv, open, send A 2, send B 2", "H[V[*C]]");
   Expect ("open, open, splitv, open, send A 2, send B 2, goto 2", "H[A *B]");
   Expect ("open, open, stash, send B 2, goto 2", "H[] +*B");
   Expect ("open, goto 2, open, full, goto 1, send B 1, close", "H[*A]");
   Expect ("open, open, drag A 1440 540", "H[B *A]");
   Expect ("open, open, open, drag A 1910 540", "H[B C *A]");
   Expect ("open, open, drag A 480 540", "H[*A B]");

   Expect ("open, open, splitv, open, open, focus left, next", "H[A V[*B C D]]");
   Expect ("open, open, splitv, open, dialog, dialog, next", "H[*A V[B C]] +D +E");
   Expect ("open, dialog, dialog, next, next, next", "H[A] +B +*C");
   Expect ("open, open, full, next", "H[A *B]");
   Expect ("open, open, full, float", "H[A] +*B");
   pragma Assert (S.Nodes (S.Current).Full = S.Focus);  --  floating it does not end fullscreen

   --  A drop on a panel does nothing
   Expect ("open, open", "H[A *B]");
   S.Usable.Height := S.Usable.Height - 20;
   Arrange (S);
   declare
      D     : Drop;
      Strip : Box;
   begin
      Aim (S, S.Focus, 480, S.Usable.Height - 5, D);
      Strip := D.Shape;
      Aim (S, S.Focus, 480, S.Usable.Height + 5, D);
      pragma Assert (D.Target = None and then D.Shape = Strip and then Strip.Width > 0);
   end;

   Random_Commands (300_000);
   Put_Line ("tree: ok");
end Tree_Test;
