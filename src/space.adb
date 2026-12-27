package body Space with SPARK_Mode is

   subtype Wide is Long_Long_Integer range 0 .. 2 ** 50;

   procedure Divide
     (Share  : Weights;
      Count  : Part;
      Total  : Length;
      Gap    : Pixels;
      Starts : out Lengths;
      Sizes  : out Lengths)
   is
      Inner : constant Pixels := Fit_Gap (Count, Total, Gap);
      pragma Assert (Inner * (Count - 1) <= Total);
      Usable : constant Length := Total - Inner * (Count - 1);
      Whole  : Wide := 0;   --  sum of all shares
      Seen   : Wide := 0;   --  sum of the shares placed so far
      Edge   : Length := 0; --  end of the previous part, gaps not counted
      Start  : Length := 0; --  start of this part, gaps counted
   begin
      Starts := [others => 0];
      Sizes  := [others => 0];
      for I in 1 .. Count loop
         Whole := Whole + Wide (Share (I));
         pragma Loop_Invariant (Whole <= Wide (I) * Scale);
      end loop;
      Whole := Wide'Max (Whole, 1);

      for I in 1 .. Count loop
         Seen := Seen + Wide (Share (I));
         declare
            Ideal : constant Wide := (Seen * Wide (Usable) + Whole / 2) / Whole;
            Next  : constant Length :=
              (if I = Count then Usable
               else Integer'Max (Edge, Integer (Wide'Min (Ideal, Wide (Usable)))));
         begin
            Starts (I) := Start;
            Sizes (I)  := Next - Edge;
            Edge       := Next;
         end;
         pragma Loop_Invariant (Seen <= Wide (I) * Scale);
         pragma Loop_Invariant (Edge <= Usable);
         pragma Loop_Invariant (Start = Starts (I));
         pragma Loop_Invariant (Start + Sizes (I) = Edge + Inner * (I - 1));
         pragma Loop_Invariant (Starts (1) = 0);
         pragma Loop_Invariant
           (for all J in 1 .. I - 1 => Starts (J + 1) = Starts (J) + Sizes (J) + Inner);
         pragma Loop_Invariant (if I = Count then Edge = Usable);
         if I < Count then
            pragma Assert (Inner * I <= Inner * (Count - 1));
            Start := Start + Sizes (I) + Inner;
         end if;
      end loop;
   end Divide;

end Space;
