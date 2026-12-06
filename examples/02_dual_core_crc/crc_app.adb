with Crc_Math;
use Crc_Math;

package body Crc_App with SPARK_Mode is
   function Run (Seed : U32) return U32 is
      C : U32 := 16#FFFF#;
   begin
      C := Crc16_Step (C, Seed / 16#100_0000#);
      C := Crc16_Step (C, Seed / 16#1_0000#);
      C := Crc16_Step (C, Seed / 16#100#);
      C := Crc16_Step (C, Seed and 16#FF#);
      return C;
   end Run;
end Crc_App;
