package body Crc_Math with SPARK_Mode is
   function Crc16_Step (Crc : U32; Byte_Val : U32) return U32 is
      C : U32 := (Crc and 16#FFFF#)
        xor ((Byte_Val and 16#FF#) * 16#100#);
   begin
      for Bit in 0 .. 7 loop
         pragma Loop_Invariant (C <= 16#FFFF#);

         if (C and 16#8000#) /= 0 then
            C := ((C * 2) and 16#FFFF#) xor 16#1021#;
         else
            C := (C * 2) and 16#FFFF#;
         end if;
      end loop;
      return C;
   end Crc16_Step;

   function Crc16_Word (Crc : U32; Word : U32) return U32 is
      C : U32 := Crc;
   begin
      C := Crc16_Step (C, Word / 16#100_0000#);
      C := Crc16_Step (C, Word / 16#1_0000#);
      C := Crc16_Step (C, Word / 16#100#);
      C := Crc16_Step (C, Word and 16#FF#);
      return C;
   end Crc16_Word;

   function Crc16_Seed (Seed : U32) return U32 is
      C : U32 := 16#FFFF#;
   begin
      C := Crc16_Word (C, Seed);
      return C;
   end Crc16_Seed;
end Crc_Math;
