--  rujitsu example 01 -- TX19A hello world.
--
--  The banner spells "RUJITSU TX19A" (13 ASCII bytes).  Mini-SPARK stores it
--  as a U8 constant, which rujitsu places in .rodata.  The generated startup
--  stub copies those bytes into RAM at the chosen data base and then calls
--  Run.  Run sends every byte to the UART transmit register at 0xFF00_4C00
--  with one volatile 32-bit store per character, accumulates a byte checksum
--  and publishes it in the Checksum global.  A CPU probe can therefore check
--  the UART's last character, the checksum and the copied .rodata bytes.

with System;

package Hello_TX with SPARK_Mode is
   type U8  is mod 2 ** 8  with Size => 8;
   type U32 is mod 2 ** 32 with Size => 32;

   Banner_Length : constant U32 := 13;
   Last_Char     : constant U32 := 16#41#;  --  'A'

   type Banner_Index is range 0 .. 12;
   type Banner_Array is array (Banner_Index range 0 .. 12) of U8;

   --  "RUJITSU TX19A" as 13 bytes.  A string literal is not legal Ada for a
   --  modular-component array, so the same bytes are written explicitly.
   Banner : constant Banner_Array :=
     (16#52#, 16#55#, 16#4A#, 16#49#, 16#54#, 16#53#, 16#55#, 16#20#,
      16#54#, 16#58#, 16#31#, 16#39#, 16#41#);

   --  TX19A UART transmit register used by the D800 service console.
   Uart : U32 with
     Address => System'To_Address (16#FF00_4C00#),
     Volatile, Import;

   --  Published checksum of the banner bytes (zero-initialized .bss object).
   Checksum : U32 := 0;

   procedure Run
   with
     Global => (Output => (Uart, Checksum));
end Hello_TX;
