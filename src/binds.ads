--  What a key can do. Settings holds the actual list.
with Interfaces; use Interfaces;
with Tree;

package Binds is

   --  Modifiers, added together
   Shift : constant := 1;
   Ctrl  : constant := 4;
   Alt   : constant := 8;
   Super : constant := 64;

   --  X keysyms. Letters, digits and punctuation are 'q', '1', '-' and so on.
   subtype Keysym is Unsigned_32;
   function Key (C : Character) return Keysym is (Character'Pos (C));
   Escape                 : constant Keysym := 16#FF1B#;
   Tab                    : constant Keysym := 16#FF09#;
   Return_Key             : constant Keysym := 16#FF0D#;
   Print                  : constant Keysym := 16#FF61#;
   Left_Arrow             : constant Keysym := 16#FF51#;
   Up_Arrow               : constant Keysym := 16#FF52#;
   Right_Arrow            : constant Keysym := 16#FF53#;
   Down_Arrow             : constant Keysym := 16#FF54#;
   Audio_Lower_Volume     : constant Keysym := 16#1008_FF11#;
   Audio_Mute             : constant Keysym := 16#1008_FF12#;
   Audio_Raise_Volume     : constant Keysym := 16#1008_FF13#;
   Audio_Mic_Mute         : constant Keysym := 16#1008_FFB2#;

   type Action is
     (Run,            --  Command, and Release_Command when the key goes up
      Close,
      Fullscreen,
      Focus, Move,    --  To
      Focus_Parent,
      Focus_Layer,    --  between tiled and floating
      Focus_Next,
      Split,          --  Layout
      Toggle_Split,
      Toggle_Floating,
      Stash, Show_Stashed,
      Go_To, Send_To,  --  Number
      Restart,        --  quit, and count on the loop around thalweg to start it again
      Exit_Session);  --  runs Command first if there is one, and exits if that succeeds

   type Text is access constant String;

   type Key_Bind is record
      Mods            : Unsigned_32 := 0;
      Key             : Keysym;
      Act             : Action := Run;
      Command         : Text := null;
      Release_Command : Text := null;
      Locked          : Boolean := False;  --  works while the screen is locked
      To              : Tree.Direction := Tree.Left;
      Layout          : Tree.Axis := Tree.Horizontal;
      Number          : Tree.Workspace := 1;
   end record;
   type List is array (Positive range <>) of Key_Bind;

   type Prefix_List is array (Positive range <>) of Text;

end Binds;
