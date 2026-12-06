package body Hello_TX with SPARK_Mode is
   procedure Run is
      Sum : U32 := 0;
      Idx : U32 := 1;
      C   : U32;
   begin
      --  Send the first character outside the loop so the UART output is
      --  definitely assigned before the loop and the stream starts cleanly.
      C := U32 (Banner (Banner_Index (0)));
      Uart := C;
      Sum := C;

      while Idx < Banner_Length loop
         pragma Loop_Invariant (Idx <= Banner_Length);
         pragma Loop_Invariant (Sum <= 16#FF# * Idx);
         pragma Loop_Variant (Increases => Idx);

         C := U32 (Banner (Banner_Index (Idx)));

         --  One volatile store per byte; the UART receives the 13 characters
         --  "RUJITSU TX19A" in order and then keeps the final 'A'.
         Uart := C;
         Sum := Sum + C;

         Idx := Idx + 1;
      end loop;

      Checksum := Sum;
   end Run;
end Hello_TX;
