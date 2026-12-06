with Interfaces;

package Rujitsu_Types with SPARK_Mode, Pure is
   type U4  is mod 2 ** 4  with Size => 4;
   type U5  is mod 2 ** 5  with Size => 5;
   type U8  is new Interfaces.Unsigned_8;
   type U11 is mod 2 ** 11 with Size => 11;
   type U16 is new Interfaces.Unsigned_16;
   type U20 is mod 2 ** 20 with Size => 20;
   type U26 is mod 2 ** 26 with Size => 26;
   type U32 is new Interfaces.Unsigned_32;

   type I16 is new Interfaces.Integer_16;
   type I32 is new Interfaces.Integer_32;
end Rujitsu_Types;
