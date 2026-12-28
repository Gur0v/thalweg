--  The window tree: workspaces, splits, floating windows and the scratchpad.
--  The rules are ported from sway. This package does not depend on Wayland.
--
--  Nodes live in a fixed array and refer to each other by index. Node 0 means
--  "none", so every link is a valid index and no lookup can go out of range.
with Space; use Space;

package Tree with SPARK_Mode is

   Max_Nodes : constant := 1024;
   type Node is range 0 .. Max_Nodes;
   None : constant Node := 0;
   subtype Workspace is Node range 1 .. 10;
   subtype Window is Node range 11 .. 266;
   subtype Split is Node range 267 .. Max_Nodes;

   type Axis is (Horizontal, Vertical);
   type Side is (Centre, Left, Right, Up, Down);
   subtype Direction is Side range Left .. Down;

   subtype Coordinate is Integer range -65_536 .. 65_536;
   type Box is record
      X, Y          : Coordinate := 0;
      Width, Height : Length := 0;
   end record;

   type Layer is (Tiled, Floating);
   type Stamp is range 0 .. 2 ** 62;
   type Ends is array (Layer) of Node;
   type Shares is array (Axis) of Weight;

   type Element is record
      Used    : Boolean := False;
      Layout  : Axis := Horizontal;         --  how the children are laid out
      Parent  : Node := None;               --  none for a hidden scratchpad window
      Prev    : Node := None;
      Next    : Node := None;
      First   : Ends := [others => None];   --  only workspaces have floating children
      Last    : Ends := [others => None];
      On      : Layer := Tiled;             --  floating only for the root of a floating group
      Scratch : Boolean := False;
      Queued  : Stamp := 0;                 --  position in the scratchpad, lowest is shown first
      Seen    : Stamp := 0;                 --  last time it had focus
      Share   : Shares := [others => 0];    --  0 takes the average of its siblings
      Area    : Box;                        --  border included
      Unsized : Boolean := False;           --  floating, and the app has not picked a size yet
      Full    : Node := None;               --  workspaces only: the fullscreen window
   end record;

   type Elements is array (Node) of Element;

   type State is record
      Nodes   : Elements;
      Focus   : Node := 1;        --  a window, a split (focus parent) or a workspace
      Current : Workspace := 1;
      Clock   : Stamp := 0;
      Screen  : Box;              --  the whole output
      Usable  : Box;              --  what panels leave free
      Gap     : Pixels := 0;
      Border  : Pixels := 0;
   end record;

   --  Queries

   function Workspace_Of (S : State; N : Node) return Node
   with Post => Workspace_Of'Result in None | Workspace;
   function Within (S : State; N, Ancestor : Node) return Boolean;  --  N itself counts
   function Root_Of (S : State; N : Node) return Node;  --  the ancestor directly on a workspace
   function Is_Floating (S : State; N : Node) return Boolean is
     (S.Nodes (Root_Of (S, N)).On = Floating);
   function Newest_Window (S : State; Root : Node) return Node;
   function Window_At (S : State; X, Y : Integer) return Node;

   type Look is (Focused, Focused_Inactive, Unfocused);
   function Look_Of (S : State; N : Node) return Look;

   --  Windows

   procedure Add (S : in out State; On : Workspace; Float : Boolean; N : out Node)
   with Post => N in None | Window;
   procedure Remove (S : in out State; N : Window);
   procedure Set_Focus (S : in out State; N : Node);
   procedure Raise_Floating (S : in out State; N : Node);
   procedure Set_Fullscreen (S : in out State; N : Window; On : Boolean);
   procedure Settle (S : in out State; N : Window; Width, Height : Length);
   procedure Place (S : in out State; N : Node; Area : Box);  --  floating roots only
   procedure Stash (S : in out State; N : Node);  --  hide it in the scratchpad
   procedure Send (S : in out State; N : Node; W : Workspace);  --  the focus stays, unless it was in N
   procedure Arrange (S : in out State);

   --  Commands, each acting on the focus

   procedure Focus_Side (S : in out State; To : Direction);
   procedure Focus_Parent (S : in out State);
   procedure Focus_Other_Layer (S : in out State);
   procedure Focus_Next (S : in out State);  --  around the workspace: tiled windows in order, then floating
   procedure Move_Side (S : in out State; To : Direction);
   procedure Split_Focus (S : in out State; Layout : Axis);
   procedure Toggle_Layout (S : in out State);
   procedure Toggle_Floating (S : in out State);
   procedure Toggle_Fullscreen (S : in out State);
   procedure Switch_To (S : in out State; W : Workspace);
   procedure Move_To (S : in out State; W : Workspace);
   procedure To_Scratchpad (S : in out State);
   procedure Show_Scratchpad (S : in out State);

   --  Dragging a tiled window. Aim says where it would land.

   type Drop is record
      Target : Node := None;
      Where  : Side := Centre;
      Shape  : Box;               --  the rectangle to draw
   end record;

   procedure Aim (S : State; Source : Window; X, Y : Coordinate; D : in out Drop);
   procedure Release (S : in out State; Source : Window; D : Drop);

   --  Dragging the edge between tiled windows

   function Resizable (S : State; N : Node; Edge : Direction) return Node;
   procedure Resize (S : in out State; N : Node; Edge : Direction; Amount : Coordinate);

   procedure Reset (S : out State);

end Tree;
