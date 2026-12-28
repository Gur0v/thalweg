package body Tree with SPARK_Mode is

   --  Loops that follow links run at most this often, so a damaged tree
   --  could never hang the session.
   subtype Step is Integer range 1 .. Max_Nodes;

   function Clamp (V : Integer) return Coordinate is
     (Integer'Max (Coordinate'First, Integer'Min (Coordinate'Last, V)));
   function Fit (V : Integer) return Length is
     (Integer'Max (0, Integer'Min (Length'Last, V)));

   function Within_Gaps (S : State) return Box is
     (X      => Clamp (S.Usable.X + S.Gap),
      Y      => Clamp (S.Usable.Y + S.Gap),
      Width  => Fit (S.Usable.Width - 2 * S.Gap),
      Height => Fit (S.Usable.Height - 2 * S.Gap));

   function Axis_Of (To : Direction) return Axis is
     (if To in Left | Right then Horizontal else Vertical);
   function Other (A : Axis) return Axis is
     (if A = Horizontal then Vertical else Horizontal);
   function Neighbour (S : State; N : Node; To : Direction) return Node is
     (if To in Left | Up then S.Nodes (N).Prev else S.Nodes (N).Next);
   function Extent (B : Box; A : Axis) return Length is
     (if A = Horizontal then B.Width else B.Height);
   function Is_Only_Child (S : State; N : Node) return Boolean is
     (S.Nodes (N).Prev = None and then S.Nodes (N).Next = None);

   ------------------------------------------------------------- queries

   function Within (S : State; N, Ancestor : Node) return Boolean is
      Current : Node := N;
   begin
      for I in Step loop
         if Current = Ancestor then
            return True;
         end if;
         exit when Current = None;
         Current := S.Nodes (Current).Parent;
      end loop;
      return False;
   end Within;

   function Workspace_Of (S : State; N : Node) return Node is
      Current : Node := N;
   begin
      for I in Step loop
         if Current in None | Workspace then
            return Current;
         end if;
         Current := S.Nodes (Current).Parent;
      end loop;
      return None;
   end Workspace_Of;

   function Root_Of (S : State; N : Node) return Node is
      Current : Node := N;
   begin
      for I in Step loop
         exit when S.Nodes (Current).Parent in None | Workspace;
         Current := S.Nodes (Current).Parent;
      end loop;
      return Current;
   end Root_Of;

   --  The most recently focused node below Root, None if there is none
   function Newest_Below (S : State; Root : Node; Windows_Only : Boolean) return Node is
      Best : Node := None;
   begin
      for N in Window'First .. Node'Last loop
         if S.Nodes (N).Used
           and then (N in Window or else not Windows_Only)
           and then (Best = None or else S.Nodes (N).Seen > S.Nodes (Best).Seen)
           and then N /= Root
           and then Within (S, N, Root)
         then
            Best := N;
         end if;
      end loop;
      return Best;
   end Newest_Below;

   function Newest_Window (S : State; Root : Node) return Node is
     (if Root in Window then Root else Newest_Below (S, Root, Windows_Only => True));

   --  What gets focus when Root does: itself, the last focused thing in it, or the empty workspace
   function Inactive (S : State; Root : Node) return Node is
      Best : constant Node := (if Root in Window then Root else Newest_Below (S, Root, False));
   begin
      return (if Best = None and then Root in Workspace then Root else Best);
   end Inactive;

   function Newest_On (S : State; W : Workspace; On : Layer) return Node is
      Best : Node := None;
   begin
      for N in Window'First .. Node'Last loop
         if S.Nodes (N).Used
           and then (Best = None or else S.Nodes (N).Seen > S.Nodes (Best).Seen)
           and then Workspace_Of (S, N) = W
           and then S.Nodes (Root_Of (S, N)).On = On
         then
            Best := N;
         end if;
      end loop;
      return Best;
   end Newest_On;

   function Newest_Child (S : State; Parent : Node) return Node is
      Best  : Node := None;
      Child : Node := S.Nodes (Parent).First (Tiled);
   begin
      for I in Step loop
         exit when Child = None;
         if Best = None or else S.Nodes (Child).Seen > S.Nodes (Best).Seen then
            Best := Child;
         end if;
         Child := S.Nodes (Child).Next;
      end loop;
      return Best;
   end Newest_Child;

   function Contains (B : Box; X, Y : Integer) return Boolean is
     (X >= B.X and then Y >= B.Y and then X < B.X + B.Width and then Y < B.Y + B.Height);

   function Window_At (S : State; X, Y : Integer) return Node is
      Root  : Node := S.Nodes (S.Current).Last (Floating);
      Under : Node := None;
   begin
      for I in Step loop
         exit when Root = None;
         if Contains (S.Nodes (Root).Area, X, Y) then
            Under := Root;
            exit;
         end if;
         Root := S.Nodes (Root).Prev;
      end loop;
      for N in Window loop
         if S.Nodes (N).Used
           and then Contains (S.Nodes (N).Area, X, Y)
           and then (if Under /= None then Within (S, N, Under)
                     else Workspace_Of (S, N) = S.Current and then not Is_Floating (S, N))
         then
            return N;
         end if;
      end loop;
      return None;
   end Window_At;

   function Look_Of (S : State; N : Node) return Look is
     (if Within (S, N, S.Focus) then Focused
      elsif S.Nodes (N).Parent /= None and then Newest_Child (S, S.Nodes (N).Parent) = N
      then Focused_Inactive
      else Unfocused);

   ------------------------------------------------------------- links

   procedure Touch (S : in out State; N : Node) is
   begin
      if S.Clock < Stamp'Last then
         S.Clock := S.Clock + 1;
      end if;
      S.Nodes (N).Seen := S.Clock;
   end Touch;

   --  Sway forgets an empty workspace when you leave it, and with it the direction of its layout
   procedure Refresh (S : in out State; W : Workspace) is
   begin
      if W /= S.Current and then S.Nodes (W).First = [None, None] then
         S.Nodes (W).Layout := Horizontal;
      end if;
   end Refresh;

   procedure Queue_Last (S : in out State; N : Node) is
   begin
      if S.Clock < Stamp'Last then
         S.Clock := S.Clock + 1;
      end if;
      S.Nodes (N).Queued := S.Clock;
   end Queue_Last;

   procedure Unlink (S : in out State; N : Node) is
      E : constant Element := S.Nodes (N);
   begin
      if E.Parent = None then
         return;
      end if;
      if E.Prev = None then
         S.Nodes (E.Parent).First (E.On) := E.Next;
      else
         S.Nodes (E.Prev).Next := E.Next;
      end if;
      if E.Next = None then
         S.Nodes (E.Parent).Last (E.On) := E.Prev;
      else
         S.Nodes (E.Next).Prev := E.Prev;
      end if;
      S.Nodes (N).Parent := None;
      S.Nodes (N).Prev := None;
      S.Nodes (N).Next := None;
   end Unlink;

   --  Before = None appends
   procedure Link (S : in out State; N, Parent, Before : Node; On : Layer) is
      Prev : constant Node :=
        (if Before = None then S.Nodes (Parent).Last (On) else S.Nodes (Before).Prev);
   begin
      S.Nodes (N).Parent := Parent;
      S.Nodes (N).On := On;
      S.Nodes (N).Prev := Prev;
      S.Nodes (N).Next := Before;
      if Prev = None then
         S.Nodes (Parent).First (On) := N;
      else
         S.Nodes (Prev).Next := N;
      end if;
      if Before = None then
         S.Nodes (Parent).Last (On) := N;
      else
         S.Nodes (Before).Prev := N;
      end if;
   end Link;

   --  Unlink, ending fullscreen if it was for something in N
   procedure Detach (S : in out State; N : Node) is
      W : constant Node := Workspace_Of (S, N);
   begin
      if W /= None and then S.Nodes (W).Full /= None and then Within (S, S.Nodes (W).Full, N) then
         S.Nodes (W).Full := None;
      end if;
      Unlink (S, N);
   end Detach;

   procedure Move_Beside (S : in out State; N, Fixed : Node; After : Boolean) is
   begin
      Detach (S, N);
      Link (S, N, S.Nodes (Fixed).Parent,
            Before => (if After then S.Nodes (Fixed).Next else Fixed), On => S.Nodes (Fixed).On);
   end Move_Beside;

   procedure Move_Children (S : in out State; From, To, Before : Node) is
      Child : Node;
   begin
      for I in Step loop
         Child := S.Nodes (From).First (Tiled);
         exit when Child = None;
         Unlink (S, Child);
         Link (S, Child, To, Before, Tiled);
      end loop;
   end Move_Children;

   procedure New_Split (S : in out State; Layout : Axis; N : out Node) is
   begin
      N := None;
      for I in Split loop
         if not S.Nodes (I).Used then
            S.Nodes (I) := (Used => True, Layout => Layout, others => <>);
            N := I;
            return;
         end if;
      end loop;
   end New_Split;

   procedure Free (S : in out State; N : Node);
   procedure Focus_And_Raise (S : in out State; N : Node);

   --  Remove N and its ancestors for as long as they are empty splits
   procedure Reap (S : in out State; N : Node) is
      Current : Node := N;
      Parent  : Node;
   begin
      for I in Step loop
         exit when Current not in Split
           or else not S.Nodes (Current).Used
           or else S.Nodes (Current).First (Tiled) /= None;
         Parent := S.Nodes (Current).Parent;
         Free (S, Current);
         Current := Parent;
      end loop;
   end Reap;

   procedure Forget_Share (S : in out State; N : Node) is
   begin
      S.Nodes (N).Share := [others => 0];
   end Forget_Share;

   --  Put all tiled children of W into one new split. N is None if W is empty or no node is free.
   procedure Wrap_Children (S : in out State; W : Workspace; N : out Node) is
   begin
      N := None;
      if S.Nodes (W).First (Tiled) /= None then
         New_Split (S, S.Nodes (W).Layout, N);
         if N /= None then
            Move_Children (S, From => W, To => N, Before => None);
            Link (S, N, W, None, Tiled);
         end if;
      end if;
   end Wrap_Children;

   --  Put N into a new split of its own, or turn its parent around if it is alone there
   procedure Wrap (S : in out State; N : Node; Layout : Axis) is
      E      : Element := S.Nodes (N);
      Around : Node;
      Was    : constant Boolean := S.Focus = N;
   begin
      if E.Scratch then
         Focus_And_Raise (S, Inactive (S, N));
         E := S.Nodes (N);
      end if;
      if E.On = Tiled and then Is_Only_Child (S, N) then
         S.Nodes (E.Parent).Layout := Layout;
         return;
      end if;
      New_Split (S, Layout, Around);
      if Around = None then
         return;
      end if;
      Unlink (S, N);
      Link (S, Around, E.Parent, E.Next, E.On);
      Link (S, N, Around, None, Tiled);
      S.Nodes (Around).Share := E.Share;
      S.Nodes (Around).Area := E.Area;
      S.Nodes (Around).Scratch := E.Scratch;
      Queue_Last (S, Around);
      S.Nodes (N).Scratch := False;
      S.Nodes (N).Unsized := False;
      if Was then
         Touch (S, Around);
         Touch (S, N);
         S.Focus := N;
      end if;
   end Wrap;

   --  The node that follows N and all below it, in reading order
   function Following (S : State; N : Node) return Node is
      Current : Node := N;
   begin
      for I in Step loop
         exit when Current in None | Workspace or else S.Nodes (Current).Next /= None;
         Current := S.Nodes (Current).Parent;
      end loop;
      return (if Current in Workspace then None else S.Nodes (Current).Next);
   end Following;

   --  A split holding only a split that runs the same way as its grandparent
   --  is redundant. Sway removes such pairs after a move, from the top down.
   procedure Squash (S : in out State; W : Node) is
      N : Node := S.Nodes (W).First (Tiled);
      Inner, Parent, Next : Node;
   begin
      for I in Step loop
         exit when N = None;
         Inner := S.Nodes (N).First (Tiled);
         Parent := S.Nodes (N).Parent;
         Next := (if Inner /= None then Inner else Following (S, N));
         if Inner in Split
           and then N in Split
           and then Parent /= None
           and then Is_Only_Child (S, Inner)
           and then S.Nodes (N).Layout /= S.Nodes (Inner).Layout
           and then S.Nodes (Parent).Layout = S.Nodes (Inner).Layout
         then
            Next := Following (S, N);
            Move_Children (S, From => Inner, To => Parent, Before => N);
            Free (S, Inner);
            Free (S, N);
         end if;
         N := Next;
      end loop;
   end Squash;

   ------------------------------------------------------------- focus

   procedure Set_Focus (S : in out State; N : Node) is
      W       : constant Node := Workspace_Of (S, N);
      Current : Node := S.Nodes (N).Parent;
   begin
      if W not in Workspace or else S.Focus = N
        or else (N /= W and then S.Nodes (W).Full /= None
                 and then not Within (S, N, S.Nodes (W).Full))
      then
         return;
      end if;
      for I in Step loop
         exit when Current in None | Workspace;
         Touch (S, Current);
         Current := S.Nodes (Current).Parent;
      end loop;
      Touch (S, W);
      Touch (S, N);
      Refresh (S, W);
      S.Current := W;
      S.Focus := N;
   end Set_Focus;

   --  Drop N from the tree. Focus goes to the last used window nearby, or that window becomes next in line.
   procedure Free (S : in out State; N : Node) is
      Focused : constant Boolean := Within (S, S.Focus, N);
      Current : Node := S.Nodes (N).Parent;
      Next    : Node := None;
   begin
      Detach (S, N);
      S.Nodes (N) := (others => <>);
      if Current = None then
         if not Focused then
            return;
         end if;
         Current := S.Current;
      end if;
      for I in Step loop
         exit when Next /= None or else Current = None;
         Next := (if Current in Workspace and then Newest_Window (S, Current) = None then Current
                  else Newest_Window (S, Current));
         Current := S.Nodes (Current).Parent;
      end loop;
      if Focused then
         S.Focus := S.Current;
         Set_Focus (S, Next);
      elsif Next not in Workspace or else Next = S.Current then
         Touch (S, Next);
         Touch (S, S.Current);
         Touch (S, S.Focus);
      end if;
   end Free;

   procedure Raise_Floating (S : in out State; N : Node) is
      Root   : constant Node := Root_Of (S, N);
      Parent : constant Node := S.Nodes (Root).Parent;
   begin
      if S.Nodes (Root).On = Floating and then Parent /= None then
         Unlink (S, Root);
         Link (S, Root, Parent, None, Floating);
      end if;
   end Raise_Floating;

   procedure Focus_And_Raise (S : in out State; N : Node) is
   begin
      if N /= None then
         Set_Focus (S, N);
         Raise_Floating (S, N);
      end if;
   end Focus_And_Raise;

   --  Focus the last used thing in From, or in W if From is gone or empty
   procedure Fall_Back (S : in out State; From, W : Node) is
      Next : Node := None;
   begin
      if From in Split and then S.Nodes (From).Used then
         Next := Inactive (S, From);
      end if;
      if Next = None and then W /= None then
         Next := Inactive (S, W);
      end if;
      Set_Focus (S, Next);
   end Fall_Back;

   procedure Focus_Floating_Side (S : in out State; To : Direction) is
      function Middle (N : Node) return Integer is
        (if To in Left | Right then 2 * S.Nodes (N).Area.X + S.Nodes (N).Area.Width
         else 2 * S.Nodes (N).Area.Y + S.Nodes (N).Area.Height);
      From              : constant Integer := Middle (S.Focus);
      Closest, Furthest : Node := None;
      Near              : Integer := Integer'Last;
      Far               : Integer := 1;
      Distance          : Integer;
      N                 : Node := S.Nodes (S.Current).First (Floating);
   begin
      for I in Step loop
         exit when N = None;
         if N /= S.Focus then
            Distance := (if To in Left | Up then From - Middle (N) else Middle (N) - From);
            if abs Distance <= 1 then
               Distance := 0;  --  only rounding tells them apart
            end if;
            if Distance > 0 and then Distance < Near then
               Near := Distance;
               Closest := N;
            elsif Distance <= 0 and then Distance < Far then
               Far := Distance;
               Furthest := N;
            end if;
         end if;
         N := S.Nodes (N).Next;
      end loop;
      Focus_And_Raise (S, (if Closest /= None then Closest else Furthest));
   end Focus_Floating_Side;

   procedure Focus_Side (S : in out State; To : Direction) is
      Full    : constant Node := S.Nodes (S.Current).Full;
      Current : Node := S.Focus;
      Wrapped : Node := None;
      Target  : Node := None;
      Parent  : Node;
   begin
      if S.Focus in Workspace or else Full /= None then
         return;
      elsif S.Nodes (S.Focus).On = Floating then
         Focus_Floating_Side (S, To);
         return;
      end if;
      for I in Step loop
         Parent := S.Nodes (Current).Parent;
         exit when Parent = None;
         --  A floating group counts as being in the workspace's row, like in sway
         if S.Nodes (Parent).Layout = Axis_Of (To) then
            Target := Neighbour (S, Current, To);
            exit when Target /= None;
            if Wrapped = None and then not Is_Only_Child (S, Current) then
               Wrapped := (if To in Left | Up then S.Nodes (Parent).Last (S.Nodes (Current).On)
                           else S.Nodes (Parent).First (S.Nodes (Current).On));
            end if;
         end if;
         exit when Parent in Workspace;
         Current := Parent;
      end loop;
      if Target = None then
         Target := Wrapped;
      end if;
      if Target /= None then
         Focus_And_Raise (S, Newest_Window (S, Target));
      end if;
   end Focus_Side;

   procedure Focus_Parent (S : in out State) is
   begin
      if S.Focus not in Workspace and then S.Nodes (S.Current).Full = None then
         Set_Focus (S, S.Nodes (S.Focus).Parent);
      end if;
   end Focus_Parent;

   procedure Focus_Other_Layer (S : in out State) is
      Now    : constant Layer :=
        (if S.Focus not in Workspace and then Is_Floating (S, S.Focus) then Floating else Tiled);
      Target : constant Node := Newest_On (S, S.Current, (if Now = Tiled then Floating else Tiled));
   begin
      if Target /= None then
         Set_Focus (S, Newest_Window (S, Target));
      end if;
   end Focus_Other_Layer;

   --  The first tiled window in N, or after it if N is a window
   function Next_Tiled (S : State; N : Node) return Node is
      Current : Node := N;
      Enter   : Boolean := True;
   begin
      for I in 1 .. 2 * Max_Nodes loop
         if Enter and then S.Nodes (Current).First (Tiled) /= None then
            Current := S.Nodes (Current).First (Tiled);
         elsif Current in None | Workspace then
            return None;
         else
            Enter := S.Nodes (Current).Next /= None;
            Current := (if Enter then S.Nodes (Current).Next else S.Nodes (Current).Parent);
         end if;
         if Enter and then Current in Window then
            return Current;
         end if;
      end loop;
      return None;
   end Next_Tiled;

   --  By index, because focus raises a floating window and that changes their order in the tree
   function Next_Floating (S : State; After : Node) return Node is
   begin
      for N in Window loop
         if N > After and then S.Nodes (N).Used
           and then Workspace_Of (S, N) = S.Current and then Is_Floating (S, N)
         then
            return N;
         end if;
      end loop;
      return None;
   end Next_Floating;

   procedure Focus_Next (S : in out State) is
      Floats : constant Boolean := S.Focus not in Workspace and then Is_Floating (S, S.Focus);
      Target : Node;
   begin
      if S.Nodes (S.Current).Full /= None then
         return;
      end if;
      Target := (if Floats then None else Next_Tiled (S, S.Focus));
      if Target = None then
         Target := Next_Floating (S, (if Floats and then S.Focus in Window then S.Focus else None));
      end if;
      if Target = None then
         Target := Next_Tiled (S, S.Current);
      end if;
      if Target = None then
         Target := Next_Floating (S, None);
      end if;
      Focus_And_Raise (S, Target);
   end Focus_Next;

   procedure Switch_To (S : in out State; W : Workspace) is
      Full : constant Node := S.Nodes (W).Full;
   begin
      Set_Focus (S, (if Full /= None then Full else Inactive (S, W)));
   end Switch_To;

   ------------------------------------------------------------- floating

   function Centred (Within_Box : Box; Width, Height : Length) return Box is
     (X      => Clamp (Within_Box.X + (Within_Box.Width - Width) / 2),
      Y      => Clamp (Within_Box.Y + (Within_Box.Height - Height) / 2),
      Width  => Width,
      Height => Height);

   --  Half the width and three quarters of the height, sway's default
   function Default_Area (S : State; N : Node) return Box is
      Outer : constant Box := Within_Gaps (S);
      Extra : constant Integer := (if N in Window then 2 * S.Border else 0);
   begin
      return Centred (Outer, Fit (Outer.Width / 2 + Extra), Fit (Outer.Height * 3 / 4 + Extra));
   end Default_Area;

   procedure Make_Floating (S : in out State; N : Node) is
      W      : constant Node := Workspace_Of (S, N);
      Parent : constant Node := S.Nodes (N).Parent;
   begin
      Detach (S, N);
      Link (S, N, W, None, Floating);
      S.Nodes (N).Area := Default_Area (S, N);
      S.Nodes (N).Unsized := N in Window;
      if S.Focus = N then
         if Parent in Split then
            Touch (S, Parent);
         end if;
         Touch (S, N);
      end if;
      Reap (S, Parent);
   end Make_Floating;

   --  Tile the detached N beside the last used tile of W
   procedure Join (S : in out State; N : Node; W : Workspace) is
      Reference : constant Node := Newest_On (S, W, Tiled);
   begin
      Forget_Share (S, N);
      if Reference in Window then
         Move_Beside (S, N, Reference, After => True);
      else
         Link (S, N, (if Reference = None then W else Reference), None, Tiled);
      end if;
   end Join;

   procedure Make_Tiled (S : in out State; N : Node) is
      W : constant Node := Workspace_Of (S, N);
   begin
      if W not in Workspace then
         return;
      end if;
      Detach (S, N);
      S.Nodes (N).Scratch := False;
      S.Nodes (N).Unsized := False;
      Join (S, N, W);
   end Make_Tiled;

   --  What a command on a whole floating group or workspace acts on. None if there is nothing.
   procedure Whole_Focus (S : in out State; N : out Node) is
   begin
      N := S.Focus;
      if N in Workspace then
         Wrap_Children (S, N, N);
         if N /= None then
            S.Nodes (S.Current).Layout := Horizontal;
            Set_Focus (S, N);
         end if;
      elsif Is_Floating (S, N) then
         N := Root_Of (S, N);
      end if;
   end Whole_Focus;

   procedure Toggle_Floating (S : in out State) is
      N    : Node;
      Full : constant Node := S.Nodes (S.Current).Full;
   begin
      Whole_Focus (S, N);
      if N /= None then
         if S.Nodes (N).On = Floating then
            Make_Tiled (S, N);
         else
            Make_Floating (S, N);
         end if;
         S.Nodes (S.Current).Full := Full;
      end if;
   end Toggle_Floating;

   procedure Settle (S : in out State; N : Window; Width, Height : Length) is
      W : constant Length := Integer'Max (Integer'Min (75, S.Screen.Width), Integer'Min (Width, S.Screen.Width));
      H : constant Length := Integer'Max (Integer'Min (50, S.Screen.Height), Integer'Min (Height, S.Screen.Height));
   begin
      if S.Nodes (N).On = Floating then
         S.Nodes (N).Area := Centred
           ((if W > S.Usable.Width or else H > S.Usable.Height then S.Screen else S.Usable), W, H);
      end if;
      S.Nodes (N).Unsized := False;
   end Settle;

   procedure Place (S : in out State; N : Node; Area : Box) is
   begin
      if S.Nodes (N).On = Floating then
         S.Nodes (N).Area := Area;
         S.Nodes (N).Unsized := False;
      end if;
   end Place;

   ------------------------------------------------------------- scratchpad

   procedure Hide (S : in out State; N : Node) is
      W       : constant Node := Workspace_Of (S, N);
      Focused : constant Boolean := Within (S, S.Focus, N);
   begin
      Detach (S, N);
      Queue_Last (S, N);
      if Focused then
         S.Focus := S.Current;
         Fall_Back (S, None, W);
      end if;
   end Hide;

   procedure Stash (S : in out State; N : Node) is
      Parent : constant Node := S.Nodes (N).Parent;
      W      : constant Node := Workspace_Of (S, N);
   begin
      if S.Nodes (N).On = Tiled then
         Make_Floating (S, N);
         S.Nodes (N).Unsized := False;
      end if;
      S.Nodes (N).Scratch := True;
      Hide (S, N);
      Fall_Back (S, Parent, W);
   end Stash;

   procedure To_Scratchpad (S : in out State) is
      N : Node;
   begin
      Whole_Focus (S, N);
      if N /= None then
         Stash (S, N);
      end if;
   end To_Scratchpad;

   procedure Show (S : in out State; N : Node) is
   begin
      S.Nodes (S.Current).Full := None;
      Detach (S, N);
      Link (S, N, S.Current, None, Floating);
      Set_Focus (S, Inactive (S, N));
   end Show;

   procedure Show_Scratchpad (S : in out State) is
      Root : Node := None;
      N    : Node := S.Nodes (S.Current).First (Floating);
   begin
      if S.Focus not in Workspace and then Is_Floating (S, S.Focus) then
         Root := Root_Of (S, S.Focus);
         if S.Nodes (Root).Scratch then
            Hide (S, Root);
            return;
         end if;
      end if;
      for I in Step loop
         exit when N = None;
         if S.Nodes (N).Scratch and then N /= Root then
            Show (S, N);
            return;
         end if;
         N := S.Nodes (N).Next;
      end loop;
      N := None;
      for I in Window'First .. Node'Last loop
         if S.Nodes (I).Used and then S.Nodes (I).Scratch
           and then (N = None or else S.Nodes (I).Queued < S.Nodes (N).Queued)
         then
            N := I;
         end if;
      end loop;
      if N /= None then
         Show (S, N);
      end if;
   end Show_Scratchpad;

   ------------------------------------------------------------- windows

   procedure Add (S : in out State; On : Workspace; Float : Boolean; N : out Node) is
      Last   : constant Node := Inactive (S, On);
      Beside : Node := None;
   begin
      N := None;
      for I in Window loop
         if not S.Nodes (I).Used then
            N := I;
            exit;
         end if;
      end loop;
      if N = None then
         return;
      end if;
      if Last not in None | Workspace then
         if S.Nodes (Last).On = Floating then
            Beside := Newest_On (S, On, Tiled);
            if Beside /= None then
               Beside := Newest_Window (S, Beside);
            end if;
         else
            Beside := Last;
         end if;
      end if;
      Refresh (S, On);
      S.Nodes (N) := (Used => True, others => <>);
      if Beside /= None then
         Move_Beside (S, N, Beside, After => True);
      else
         Link (S, N, On, None, Tiled);
      end if;
      if Float then
         Make_Floating (S, N);
      end if;
      if On = S.Current and then S.Nodes (On).Full = None then
         Set_Focus (S, N);
      elsif On /= S.Current then
         Touch (S, N);  --  so that the next one goes beside it
      end if;
   end Add;

   procedure Remove (S : in out State; N : Window) is
      Parent : constant Node := S.Nodes (N).Parent;
   begin
      Free (S, N);
      Reap (S, Parent);
   end Remove;

   procedure Set_Fullscreen (S : in out State; N : Window; On : Boolean) is
      W : constant Node := Workspace_Of (S, N);
   begin
      if W = None then
         return;
      elsif On then
         S.Nodes (W).Full := N;
         if W = S.Current then
            Set_Focus (S, N);
         end if;
      elsif S.Nodes (W).Full = N then
         S.Nodes (W).Full := None;
      end if;
   end Set_Fullscreen;

   procedure Toggle_Fullscreen (S : in out State) is
      N : constant Node := Newest_Window (S, S.Focus);
   begin
      if S.Nodes (S.Current).Full /= None then
         S.Nodes (S.Current).Full := None;
      elsif N in Window then
         Set_Fullscreen (S, N, True);
      end if;
   end Toggle_Fullscreen;

   ------------------------------------------------------------- moving

   --  N moves in direction To and meets Target
   procedure Move_Into (S : in out State; N, Target : Node; To : Direction) is
      W    : constant Node := Workspace_Of (S, N);
      Into : Node := Target;
   begin
      for I in Step loop
         if Into not in Split then
            if S.Nodes (Into).Parent = S.Nodes (N).Parent then
               Move_Beside (S, N, Into, After => To in Right | Down);
            else
               Move_Beside (S, N, Into, After => To in Left | Up);
               Forget_Share (S, N);
               Squash (S, W);
            end if;
            return;
         elsif S.Nodes (Into).Layout = Axis_Of (To) then
            Detach (S, N);
            Link (S, N, Into, (if To in Right | Down then S.Nodes (Into).First (Tiled) else None), Tiled);
            Forget_Share (S, N);
            Squash (S, W);
            return;
         end if;
         Into := Newest_Child (S, Into);
      end loop;
   end Move_Into;

   procedure Move_Side (S : in out State; To : Direction) is
      N          : constant Node := S.Focus;
      Old_Parent : Node;
      Current    : Node := N;
      Parent     : Node;
      Target     : Node := None;
      Wrapped    : Boolean := False;
   begin
      if N in Workspace or else S.Nodes (S.Current).Full /= None
        or else S.Nodes (N).On = Floating
      then
         return;
      end if;
      Old_Parent := S.Nodes (N).Parent;

      --  Look for the closest ancestor that sits in a row or column running this way
      for I in Step loop
         Parent := S.Nodes (Current).Parent;
         if Parent = None or else S.Nodes (Current).On = Floating then
            return;
         elsif S.Nodes (Parent).Layout = Axis_Of (To) then
            Target := Neighbour (S, Current, To);
            exit when Current /= N or else Target /= None;
            if Parent in Workspace then
               return;  --  already at the edge of the only screen
            end if;
            Current := Parent;
         elsif Parent in Workspace then
            --  None does: turn the whole workspace, keeping the old layout as one half
            Wrap_Children (S, Parent, Current);
            if Current = None then
               return;
            end if;
            S.Nodes (Parent).Layout := Axis_Of (To);
            Forget_Share (S, N);
            if Old_Parent = Parent then
               Old_Parent := Current;
            end if;
            Wrapped := True;
         else
            Current := Parent;
         end if;
      end loop;

      if Target /= None then
         Move_Into (S, N, Target, To);
      elsif not Wrapped and then Is_Only_Child (S, N)
        and then S.Nodes (Old_Parent).Parent in None | Workspace
      then
         return;
      else
         Move_Beside (S, N, Current, After => To in Right | Down);
         Forget_Share (S, Current);
         Reap (S, Old_Parent);
         Squash (S, Workspace_Of (S, N));
      end if;
      Reap (S, Old_Parent);
   end Move_Side;

   procedure Split_Focus (S : in out State; Layout : Axis) is
      Middle : Node;
   begin
      if S.Focus in Workspace then
         Wrap_Children (S, S.Current, Middle);
         S.Nodes (S.Current).Layout := Layout;
         if Middle /= None then
            Set_Focus (S, Middle);
         end if;
      else
         Wrap (S, S.Focus, Layout);
      end if;
   end Split_Focus;

   procedure Toggle_Layout (S : in out State) is
      N     : constant Node := S.Focus;
      P     : Node := S.Nodes (N).Parent;
      Outer : Node;
   begin
      if N in Workspace then
         S.Nodes (N).Layout := Other (S.Nodes (N).Layout);
      elsif S.Nodes (N).On = Floating then
         return;
      elsif P in Workspace then
         --  A new split turns, the workspace itself does not, like i3
         Wrap_Children (S, P, P);
         S.Nodes (P).Layout := Other (S.Nodes (P).Layout);
      else
         Outer := S.Nodes (P).Parent;
         if Is_Only_Child (S, N) and then Outer in Split
           and then S.Nodes (P).On = Tiled and then Is_Only_Child (S, P)
         then
            Unlink (S, N);
            Link (S, N, Outer, None, Tiled);
            Free (S, P);
            P := Outer;
         end if;
         S.Nodes (P).Layout := Other (S.Nodes (P).Layout);
      end if;
   end Toggle_Layout;

   procedure Send (S : in out State; N : Node; W : Workspace) is
      Old     : constant Node := Workspace_Of (S, N);  --  none for a hidden scratchpad window
      Parent  : constant Node := S.Nodes (N).Parent;
      Full    : constant Boolean := S.Nodes (Old).Full = N;
      Focused : constant Boolean := Within (S, S.Focus, N);
   begin
      if W = Old and then (S.Nodes (N).On = Floating or else not Is_Floating (S, N)
                           or else S.Nodes (W).First (Tiled) = None)
      then
         return;  --  but something inside a floating group does get tiled, like in sway
      end if;
      Refresh (S, W);
      if Old = None or else S.Nodes (N).On = Floating then
         Detach (S, N);
         Link (S, N, W, None, Floating);
      else
         Detach (S, N);
         if N in Split and then S.Nodes (W).First = [None, None] then
            S.Nodes (W).Layout := S.Nodes (N).Layout;
            Move_Children (S, From => N, To => W, Before => None);
            Free (S, N);
         else
            Join (S, N, W);
         end if;
      end if;
      if Full then
         S.Nodes (W).Full := N;
      end if;
      if Focused then
         S.Focus := S.Current;
         Fall_Back (S, Parent, Old);
      elsif Old = None then
         Touch (S, N);
         Touch (S, S.Current);
         Touch (S, S.Focus);
      end if;
      if Full and then W = S.Current then
         Set_Focus (S, N);  --  it hides all the others
      end if;
      Reap (S, Parent);
   end Send;

   procedure Move_To (S : in out State; W : Workspace) is
      N : Node := S.Focus;
   begin
      if N in Workspace then
         Wrap_Children (S, N, N);
      end if;
      if N /= None then
         Send (S, N, W);
      end if;
   end Move_To;

   ------------------------------------------------------------- geometry

   procedure Arrange_Children (S : in out State; Parent : Node) is
      Along  : constant Axis := S.Nodes (Parent).Layout;
      Area   : constant Box := S.Nodes (Parent).Area;
      Kids   : array (Part) of Node := [others => None];
      Share  : Weights := [others => 0];
      Starts : Lengths;
      Sizes  : Lengths;
      Count  : Part_Count := 0;
      Fresh  : Part_Count := 0;
      Sum    : Long_Long_Integer := 0;
      Typical : Long_Long_Integer;
      Child  : Node := S.Nodes (Parent).First (Tiled);
   begin
      for I in Part loop
         pragma Loop_Invariant (Count = I - 1);
         pragma Loop_Invariant (Fresh <= Count);
         pragma Loop_Invariant (Sum in 0 .. Long_Long_Integer (I - 1) * Scale);
         exit when Child = None;
         Count := I;
         Kids (I) := Child;
         Share (I) := S.Nodes (Child).Share (Along);
         Sum := Sum + Long_Long_Integer (Share (I));
         if Share (I) = 0 then
            Fresh := Fresh + 1;
         end if;
         Child := S.Nodes (Child).Next;
      end loop;
      if Count = 0 then
         return;
      end if;

      --  New windows get the average share, then all shares are scaled to add up to one
      Typical := (if Fresh = Count then Scale
                  else Long_Long_Integer'Max (1, Sum / Long_Long_Integer (Count - Fresh)));
      Typical := Long_Long_Integer'Min (Typical, Scale);
      Sum := Sum + Typical * Long_Long_Integer (Fresh);
      for I in 1 .. Count loop
         if Share (I) = 0 then
            Share (I) := Weight (Typical);
         end if;
         if Sum not in Scale - Long_Long_Integer (Count) .. Scale and then Sum > 0 then
            Share (I) := Weight (Long_Long_Integer'Max
              (1, Long_Long_Integer'Min (Scale, Long_Long_Integer (Share (I)) * Scale / Sum)));
         end if;
         S.Nodes (Kids (I)).Share (Along) := Share (I);
      end loop;

      Divide (Share, Count, Extent (Area, Along), S.Gap, (if Along = Horizontal then 100 else 60), Starts, Sizes);
      for I in 1 .. Count loop
         S.Nodes (Kids (I)).Area :=
           (if Along = Horizontal
            then (Clamp (Area.X + Starts (I)), Area.Y, Sizes (I), Area.Height)
            else (Area.X, Clamp (Area.Y + Starts (I)), Area.Width, Sizes (I)));
      end loop;
   end Arrange_Children;

   procedure Arrange (S : in out State) is
      --  Splits still to do, parents always before their children
      Queue : array (Step) of Node := [others => None];
      Count : Integer range 0 .. Max_Nodes := 0;

      procedure Later (N : Node) is
      begin
         if Count < Max_Nodes then
            Count := Count + 1;
            Queue (Count) := N;
         end if;
      end Later;

      Outer : constant Box := Within_Gaps (S);
      Child : Node;
   begin
      for W in Workspace loop
         S.Nodes (W).Area := Outer;
         Later (W);
      end loop;
      for N in Split loop
         if S.Nodes (N).Used and then S.Nodes (N).On = Floating then
            Later (N);
         end if;
      end loop;
      for I in Step loop
         exit when I > Count;
         Arrange_Children (S, Queue (I));
         Child := S.Nodes (Queue (I)).First (Tiled);
         for J in Step loop
            exit when Child = None;
            if Child in Split then
               Later (Child);
            end if;
            Child := S.Nodes (Child).Next;
         end loop;
      end loop;
   end Arrange;

   ------------------------------------------------------------- resizing with the mouse

   function Resizable (S : State; N : Node; Edge : Direction) return Node is
      Current : Node := N;
      Parent  : Node;
   begin
      for I in Step loop
         Parent := S.Nodes (Current).Parent;
         exit when Current in None | Workspace or else Parent = None
           or else S.Nodes (Current).On = Floating;
         if S.Nodes (Parent).Layout = Axis_Of (Edge) and then Neighbour (S, Current, Edge) /= None then
            return Current;
         end if;
         Current := Parent;
      end loop;
      return None;
   end Resizable;

   procedure Resize (S : in out State; N : Node; Edge : Direction; Amount : Coordinate) is
      Along   : constant Axis := Axis_Of (Edge);
      Beside  : constant Node := Neighbour (S, N, Edge);
      Parent  : constant Node := S.Nodes (N).Parent;
      Minimum : constant := 100;
      Lowest  : constant Integer := (if Along = Horizontal then Minimum else 60);
      Total   : Integer range 0 .. Max_Nodes * Length'Last := 0;
      Child   : Node;

      function Share_Of (Pixels : Integer) return Weight is
        (Weight (Long_Long_Integer'Max (1, Long_Long_Integer'Min
          (Scale, Long_Long_Integer (Pixels) * Scale / Long_Long_Integer (Total)))))
      with Pre => Total > 0;
   begin
      if N = None or else Beside = None or else Parent = None
        or else Extent (S.Nodes (N).Area, Along) + Amount < Lowest
        or else Extent (S.Nodes (Beside).Area, Along) - Amount < Lowest
      then
         return;
      end if;
      Child := S.Nodes (Parent).First (Tiled);
      for I in Step loop
         pragma Loop_Invariant (Total <= (I - 1) * Length'Last);
         exit when Child = None;
         Total := Total + Extent (S.Nodes (Child).Area, Along);
         Child := S.Nodes (Child).Next;
      end loop;
      if Total = 0 then
         return;
      end if;
      Child := S.Nodes (Parent).First (Tiled);
      for I in Step loop
         exit when Child = None;
         S.Nodes (Child).Share (Along) := Share_Of
           (Extent (S.Nodes (Child).Area, Along)
            + (if Child = N then Amount elsif Child = Beside then -Amount else 0));
         Child := S.Nodes (Child).Next;
      end loop;
   end Resize;

   ------------------------------------------------------------- drag and drop

   --  Both from sway's seatop_move_tiling.c
   Layout_Edge : constant := 30;  --  pixels from the edge of a window that mean "beside the whole row"
   Window_Edge : constant := 3;   --  tenths of a window's shorter side that mean "beside this window"

   function Content (S : State; N : Node) return Box is
      A : constant Box := S.Nodes (N).Area;
   begin
      return (Clamp (A.X + S.Border), Clamp (A.Y + S.Border),
              Fit (A.Width - 2 * S.Border), Fit (A.Height - 2 * S.Border));
   end Content;

   procedure Aim (S : State; Source : Window; X, Y : Coordinate; D : in out Drop) is
      subtype Reach is Integer range 2 * Coordinate'First .. 2 * Coordinate'Last;
      Over    : constant Node := Window_At (S, X, Y);
      Inside  : constant Box := Content (S, Over);
      Current : Node := Over;
      Parent  : Node;
      Area    : Box;
      Top     : Reach := Inside.Y + Layout_Edge;
      Bottom  : Reach := Inside.Y + Inside.Height - Layout_Edge;
      Before  : Reach := Inside.X + Layout_Edge;
      Behind  : Reach := Inside.X + Inside.Width - Layout_Edge;
      Lone    : Boolean := True;
      Strip   : Length;
      Closest : Integer;

      procedure Closer (Distance : Integer; Where : Side)
      with Global => (In_Out => (Closest, D))
      is
      begin
         if Distance < Closest then
            Closest := Distance;
            D.Where := Where;
         end if;
      end Closer;
   begin
      D.Target := None;
      D.Where := Centre;
      if Over = None then
         --  Over a panel the rectangle stays where it was, and letting go does nothing
         if Contains (S.Usable, X, Y) then
            D.Target := S.Current;
            D.Shape := S.Nodes (S.Current).Area;
         end if;
         return;
      end if;

      for N in Window loop
         if N /= Source and then S.Nodes (N).Used and then Workspace_Of (S, N) = S.Current
           and then not Is_Floating (S, N)
         then
            Lone := False;
         end if;
      end loop;
      if Lone then
         return;
      end if;

      --  Near the edge of a row, across its direction: beside the whole row
      for I in Step loop
         Parent := S.Nodes (Current).Parent;
         exit when Parent = None;
         Area := S.Nodes (Parent).Area;
         if S.Nodes (Parent).Layout = Horizontal then
            if Y < Top then
               D.Where := Up;
               Top := Integer'Max (Top, Area.Y);
               Area.Height := Fit (Top - Area.Y);
            elsif Y > Bottom then
               D.Where := Down;
               Bottom := Integer'Min (Bottom, Area.Y + Area.Height);
               Area.Height := Fit (Area.Y + Area.Height - Bottom);
               Area.Y := Clamp (Bottom);
            end if;
         else
            if X < Before then
               D.Where := Left;
               Before := Integer'Max (Before, Area.X);
               Area.Width := Fit (Before - Area.X);
            elsif X > Behind then
               D.Where := Right;
               Behind := Integer'Min (Behind, Area.X + Area.Width);
               Area.Width := Fit (Area.X + Area.Width - Behind);
               Area.X := Clamp (Behind);
            end if;
         end if;
         if D.Where /= Centre then
            D.Target := Parent;
            D.Shape := Area;
            return;
         end if;
         exit when Parent in Workspace;
         Current := Parent;
      end loop;

      if Over = Source then
         return;  --  the rectangle stays where it was, and letting go does nothing
      end if;

      --  Near the edge of the window: beside it. Otherwise: trade places.
      Area := S.Nodes (Over).Area;
      Strip := Integer'Min (Inside.Width, Inside.Height) * Window_Edge / 10;
      Closest := Integer'Last;
      Closer (Y - Area.Y, Up);
      Closer (X - Area.X, Left);
      Closer (Area.X + Area.Width - X, Right);
      Closer (Area.Y + Area.Height - Y, Down);
      if Closest > Strip then
         D.Where := Centre;
      end if;
      D.Target := Over;
      D.Shape := Inside;
      case D.Where is
         when Centre => null;
            D.Shape.X := Clamp (Inside.X + Strip);
            D.Shape.Y := Clamp (Inside.Y + Strip);
            D.Shape.Width := Fit (Inside.Width - 2 * Strip);
            D.Shape.Height := Fit (Inside.Height - 2 * Strip);
         when Up => D.Shape.Height := Strip;
         when Left => D.Shape.Width := Strip;
         when Down =>
            D.Shape.Y := Clamp (Inside.Y + Inside.Height - Strip);
            D.Shape.Height := Strip;
         when Right =>
            D.Shape.X := Clamp (Inside.X + Inside.Width - Strip);
            D.Shape.Width := Strip;
      end case;
   end Aim;

   --  Everything that belongs to a place in the tree rather than to the window in it
   procedure Swap (S : in out State; A, B : Node) is
      Mark : Node;
      EA   : constant Element := S.Nodes (A);
      EB   : constant Element := S.Nodes (B);
   begin
      New_Split (S, Horizontal, Mark);  --  holds A's place while A moves
      if Mark = None then
         return;
      end if;
      Move_Beside (S, Mark, A, After => False);
      Move_Beside (S, A, B, After => False);
      Move_Beside (S, B, Mark, After => False);
      Unlink (S, Mark);
      S.Nodes (Mark) := (others => <>);
      S.Nodes (A).Share := EB.Share;
      S.Nodes (A).Area := EB.Area;
      S.Nodes (A).Scratch := EB.Scratch;
      Queue_Last (S, A);
      S.Nodes (B).Share := EA.Share;
      S.Nodes (B).Area := EA.Area;
      S.Nodes (B).Scratch := EA.Scratch;
      if EB.On = Floating then
         Raise_Floating (S, A);
      end if;
      Set_Focus (S, A);
   end Swap;

   procedure Release (S : in out State; Source : Window; D : Drop) is
      Target     : constant Node := D.Target;
      Old_Parent : constant Node := S.Nodes (Source).Parent;
      After      : constant Boolean := D.Where in Right | Down;
      Along      : Axis;
      Middle     : Node;
      Beside     : Node;
   begin
      if Target = None or else Target = Source or else not S.Nodes (Source).Used
        or else (Target not in Workspace and then not S.Nodes (Target).Used)
        or else Old_Parent = None or else Is_Floating (S, Source)
      then
         return;
      end if;

      if Target in Window and then D.Where = Centre then
         Swap (S, Source, Target);
      else
         Detach (S, Source);
         if D.Where = Centre then
            Link (S, Source, S.Current, None, Tiled);
         else
            Along := Axis_Of (D.Where);
            if Target in Workspace then
               Wrap_Children (S, Target, Middle);
               S.Nodes (Target).Layout := Along;
               Link (S, Source, Target, (if After then None else Middle), Tiled);
            else
               if S.Nodes (Target).Parent /= None
                 and then S.Nodes (S.Nodes (Target).Parent).Layout /= Along
               then
                  Wrap (S, Target, Along);
               end if;
               if S.Nodes (Target).Parent = None then
                  Link (S, Source, S.Current, None, Tiled);
               else
                  Move_Beside (S, Source, Target, After);
               end if;
            end if;
         end if;
         Reap (S, Old_Parent);
      end if;

      --  Take the size of a neighbour. Arranging then evens out the row.
      Beside := (if S.Nodes (Source).Prev /= None then S.Nodes (Source).Prev else S.Nodes (Source).Next);
      if Beside /= None then
         S.Nodes (Source).Share := S.Nodes (Beside).Share;
         S.Nodes (Source).Area.Width := S.Nodes (Beside).Area.Width;
         S.Nodes (Source).Area.Height := S.Nodes (Beside).Area.Height;
      end if;
   end Release;

   procedure Reset (S : out State) is
   begin
      S := (others => <>);
      for W in Workspace loop
         S.Nodes (W).Used := True;
      end loop;
   end Reset;

end Tree;
