--  rujitsu example 03 -- FR80 MMIO sensor poll.
--
--  A representation-clause hardware record models the 32-bit sensor status
--  register at 0xFF00_F000.  Run polls the volatile Ready bit with a bounded
--  loop, copies one sample into the Sensor_State struct, clamps the Last
--  field through an in out scalar parameter, and records a timeout as an
--  error.  Run is the only public subprogram; Hw and State are public
--  objects, while the private part holds the poll limit, the status helper
--  and the clamping helper.

with System;

package Sensor_Poll with SPARK_Mode is
   type U1  is mod 2 ** 1  with Size => 1;
   type U2  is mod 2 ** 2  with Size => 2;
   type U4  is mod 2 ** 4  with Size => 4;
   type U8  is mod 2 ** 8  with Size => 8;
   type U16 is mod 2 ** 16 with Size => 16;
   type U32 is mod 2 ** 32 with Size => 32;

   type Status_Reg is record
      Ready    : U1;
      Overrun  : U1;
      Channel  : U2;
      Reserved : U4;
      Fifo     : U8;
      Sample   : U16;
   end record;
   for Status_Reg'Size use 32;
   for Status_Reg use record
      Ready    at 0 range 0 .. 0;
      Overrun  at 0 range 1 .. 1;
      Channel  at 0 range 2 .. 3;
      Reserved at 0 range 4 .. 7;
      Fifo     at 0 range 8 .. 15;
      Sample   at 0 range 16 .. 31;
   end record;

   type Sensor_State is record
      Samples : U32;
      Sum     : U32;
      Last    : U16;
      Errors  : U16;
   end record;

   --  Volatile hardware status register (FR80 sensor interface window).
   Hw : Status_Reg with
     Address         => System'To_Address (16#FF00_F000#),
     Volatile, Import,
     Async_Writers   => True,
     Effective_Reads => True;

   --  State object; startup zeroes it before Run, and Run writes every
   --  field before reading any of them.
   State : Sensor_State;

   procedure Run
   with
     Global => (Input => Hw, Output => State);

private
   --  Maximum bus polls before Run reports a timeout.
   Max_Polls : constant U32 := 8;

   --  One volatile read of the Ready bit in a non-interfering context.
   procedure Read_Ready (Is_Ready : out Boolean)
   with
     Global => (Input => Hw);

   --  Clamp the Last field of Sensor_State through an in out parameter.
   procedure Saturate (Value : in out U16)
   with
     Global => null,
     Always_Terminates;
end Sensor_Poll;
