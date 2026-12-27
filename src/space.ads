--  Dividing a row or column between windows. The postcondition is proven, so
--  tiles never overlap, never leave a hole and always fill the whole length.
package Space with SPARK_Mode, Pure is

   subtype Length is Integer range 0 .. 32_767;
   subtype Pixels is Integer range 0 .. 100;

   Scale : constant := 2 ** 20;
   type Weight is range 0 .. Scale;

   Max_Parts : constant := 1024;
   subtype Part_Count is Integer range 0 .. Max_Parts;
   subtype Part is Part_Count range 1 .. Max_Parts;
   type Weights is array (Part) of Weight;
   type Lengths is array (Part) of Length;

   --  Gaps shrink before windows get narrower than this, as in sway
   Smallest : constant := 100;

   function Fit_Gap (Count : Part; Total : Length; Gap : Pixels) return Pixels is
     (if Count = 1 then 0
      else Integer'Min (Gap, Integer'Max (0, Total - Smallest * Count) / (Count - 1)));

   procedure Divide
     (Share  : Weights;
      Count  : Part;
      Total  : Length;
      Gap    : Pixels;
      Starts : out Lengths;
      Sizes  : out Lengths)
   with Post =>
     Starts (1) = 0
     and then Starts (Count) + Sizes (Count) = Total
     and then (for all I in 1 .. Count - 1 =>
                 Starts (I + 1) = Starts (I) + Sizes (I) + Fit_Gap (Count, Total, Gap));

end Space;
