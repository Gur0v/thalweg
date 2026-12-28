--  Defaults. The NixOS module replaces this file with one of its own.
with Binds;      use Binds;
with Interfaces; use Interfaces;
with Tree;

package Settings is

   Gap    : constant := 3;
   Border : constant := 2;

   --  16#RRGGBB#
   Focused_Colour          : constant Unsigned_32 := 16#285577#;
   Focused_Inactive_Colour : constant Unsigned_32 := 16#5F676A#;
   Unfocused_Colour        : constant Unsigned_32 := 16#222222#;
   Drop_Colour             : constant Unsigned_32 := 16#285577#;  --  drawn half transparent

   Repeat_Rate  : constant := 25;   --  keys a second
   Repeat_Delay : constant := 600;  --  milliseconds

   Flat_Pointer  : constant Boolean := False;
   Pointer_Speed : constant := 0.0;  --  -1.0 .. 1.0, only used with Flat_Pointer

   Cursor_Theme : constant String := "";
   Cursor_Size  : constant := 24;

   --  Runs once, when thalweg is ready for panels and wallpaper
   Startup : constant String := "";

   --  Windows whose app id starts like this open floating
   Floating_Apps : constant Prefix_List (1 .. 0) := [others => null];

   Volume : constant String := "pactl set-sink-volume @DEFAULT_SINK@ ";

   Keys : constant List :=
     List'([(Super, Return_Key, Run, new String'("foot"), others => <>),
      (Super, Key ('d'), Run, new String'("fuzzel"), others => <>),
      (Super, Escape, Run, new String'("swaylock"), Locked => True, others => <>),
      (Super, Key ('q'), Close, others => <>),
      (Super, Key ('f'), Fullscreen, others => <>),
      (Super + Shift, Key (' '), Toggle_Floating, others => <>),
      (Super, Key (' '), Focus_Layer, others => <>),
      (Alt, Tab, Focus_Next, others => <>),
      (Super, Key ('a'), Focus_Parent, others => <>),
      (Super, Key ('b'), Split, Layout => Tree.Horizontal, others => <>),
      (Super, Key ('v'), Split, Layout => Tree.Vertical, others => <>),
      (Super, Key ('e'), Toggle_Split, others => <>),
      (Super + Shift, Key ('-'), Stash, others => <>),
      (Super, Key ('-'), Show_Stashed, others => <>),
      (Super + Shift, Key ('c'), Restart, others => <>),
      (Super + Shift, Key ('e'), Exit_Session,
       new String'("[ ""$(printf 'no\nyes' | fuzzel --dmenu --prompt 'End the session? ')"" = yes ]"), others => <>),
      (0, Audio_Mute, Run, new String'("pactl set-sink-mute @DEFAULT_SINK@ toggle"), Locked => True, others => <>),
      (0, Audio_Lower_Volume, Run, new String'(Volume & "-5%"), Locked => True, others => <>),
      (0, Audio_Raise_Volume, Run, new String'(Volume & "+5%"), Locked => True, others => <>),
      (0, Audio_Mic_Mute, Run, new String'("pactl set-source-mute @DEFAULT_SOURCE@ toggle"),
       Locked => True, others => <>),
      (Super, Left_Arrow, Focus, To => Tree.Left, others => <>),
      (Super, Down_Arrow, Focus, To => Tree.Down, others => <>),
      (Super, Up_Arrow, Focus, To => Tree.Up, others => <>),
      (Super, Right_Arrow, Focus, To => Tree.Right, others => <>),
      (Super + Shift, Left_Arrow, Move, To => Tree.Left, others => <>),
      (Super + Shift, Down_Arrow, Move, To => Tree.Down, others => <>),
      (Super + Shift, Up_Arrow, Move, To => Tree.Up, others => <>),
      (Super + Shift, Right_Arrow, Move, To => Tree.Right, others => <>)])
     & List'([for I in 1 .. 10 =>
          (Super, Key (Character'Val (48 + I mod 10)), Go_To, Number => Tree.Node (I), others => <>)])
     & List'([for I in 1 .. 10 =>
          (Super + Shift, Key (Character'Val (48 + I mod 10)), Send_To, Number => Tree.Node (I), others => <>)]);

end Settings;
