with Interfaces; use Interfaces;

--  Rujitsu_Mem -- bare-metal volatile memory and MMIO barrier intrinsics.
--
--  This specification is GNATprove-compatible so Mini-SPARK firmware can prove
--  alignment and address-range preconditions on dynamic SDRAM/MMIO buffers
--  while Rujitsu lowers calls directly to single volatile load/store/barrier
--  instructions on TX19A and FR80 without any assembly trampoline.
package Rujitsu_Mem with SPARK_Mode is
   function Read_U8 (Addr : Unsigned_32) return Unsigned_8
     with Import, Convention => C, Global => null;

   function Read_U16 (Addr : Unsigned_32) return Unsigned_16
     with Pre => Addr mod 2 = 0,
          Import, Convention => C, Global => null;

   function Read_U32 (Addr : Unsigned_32) return Unsigned_32
     with Pre => Addr mod 4 = 0,
          Import, Convention => C, Global => null;

   procedure Write_U8 (Addr : Unsigned_32; Val : Unsigned_8)
     with Import, Convention => C, Global => null, Always_Terminates;

   procedure Write_U16 (Addr : Unsigned_32; Val : Unsigned_16)
     with Pre => Addr mod 2 = 0,
          Import, Convention => C, Global => null, Always_Terminates;

   procedure Write_U32 (Addr : Unsigned_32; Val : Unsigned_32)
     with Pre => Addr mod 4 = 0,
          Import, Convention => C, Global => null, Always_Terminates;

   procedure Barrier_MMIO
     with Import, Convention => C, Global => null, Always_Terminates;
end Rujitsu_Mem;
