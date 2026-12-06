--  rujitsu example 02 -- CRC-16/CCITT library package.
--
--  This package is compiled on its own into a .rjobj container and later
--  linked with the application object.  Every function is pure SPARK and
--  carries a postcondition that keeps the accumulator inside 16 bits; the
--  package also proves at SPARK Gold (no unproved checks, no assumptions).

package Crc_Math with SPARK_Mode, Pure is
   type U8  is mod 2 ** 8  with Size => 8;
   type U32 is mod 2 ** 32 with Size => 32;

   --  One byte of CRC-16/CCITT: polynomial 16#1021#, MSB-first.  The
   --  accumulator is masked to 16 bits, so chaining is well defined.
   function Crc16_Step (Crc : U32; Byte_Val : U32) return U32
   with
     Post => Crc16_Step'Result <= 16#FFFF#;

   --  Four bytes of a 32-bit word, most significant byte first.
   function Crc16_Word (Crc : U32; Word : U32) return U32
   with
     Post => Crc16_Word'Result <= 16#FFFF#;

   --  CRC-16/CCITT-FALSE (initial value 16#FFFF#) over one 32-bit word.
   function Crc16_Seed (Seed : U32) return U32
   with
     Post => Crc16_Seed'Result <= 16#FFFF#;
end Crc_Math;
