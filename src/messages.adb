with Ada.Strings.Fixed; use Ada.Strings.Fixed;
with Binds;             use Binds;
with Tree;

package body Messages is

   function Parse (Text : String) return Message is
      Space  : constant Natural := Index (Text & " ", " ");
      Verb   : constant String := Text (Text'First .. Space - 1);
      Rest   : constant String := Text (Space + 1 .. Text'Last);
      Last   : constant Natural := Index (Rest, " ", Ada.Strings.Backward);
      Result : Message;
      B      : Key_Bind renames Result.Bind;
   begin
      if Verb = "send" then
         B.Act := Send_To;
         if Last > 0 then
            Result.Window := To_Unbounded_String (Rest (Rest'First .. Last - 1));
         end if;
         B.Number := Tree.Workspace'Value (Rest (Natural'Max (Last + 1, Rest'First) .. Rest'Last));
         return Result;
      elsif Verb /= "" and then Verb (Verb'First) in '0' .. '9' then
         B.Act := Go_To;
         B.Number := Tree.Workspace'Value (Text);
         return Result;
      end if;

      B.Act := Action'Value ([for C of Verb => (if C = '-' then '_' else C)]);
      case B.Act is
         when Focus | Move => B.To := Tree.Direction'Value (Rest);
         when Split => B.Layout := Tree.Axis'Value (Rest);
         when Go_To | Send_To => B.Number := Tree.Workspace'Value (Rest);
         --  A sandboxed app that reaches the socket must not get out through it or end the session
         when Run | Exit_Session => raise Constraint_Error;
         when others =>
            if Rest /= "" then
               raise Constraint_Error;
            end if;
      end case;
      return Result;
   end Parse;

end Messages;
