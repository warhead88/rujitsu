with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_Code_Buf;  use Rujitsu_Code_Buf;
with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_IR_Verify; use Rujitsu_IR_Verify;
with Rujitsu_Image;     use Rujitsu_Image;

--  SPARK Gold-checked code generator: D800-IR -> Fujitsu FR80 (32-bit Big-Endian).
--  Emits strictly whitelisted non-delayed FR80 instructions via Rujitsu_FR80_ISA.Encode
--  and proves Safe_FR80_Code (Out_Buf, Base_Addr) on success.
--
--  Compile_Module emits a flat code-only image and rejects initialized globals.
--  Compile_Image emits a complete target image: a whitelisted startup stub at
--  offset 0 copies the .rodata/.data load image into RAM, zeroes .bss (leaving
--  volatile MMIO globals untouched), calls function 0, and returns its result.
package Rujitsu_FR80_Codegen with SPARK_Mode is

   type Codegen_Status is
     (Codegen_OK,
      Codegen_Bad_Base_Addr,
      Codegen_Invalid_Module,
      Codegen_Recursive_Call,
      Codegen_Initialized_Globals_Unsupported,
      Codegen_Frame_Too_Large,
      Codegen_Buffer_Overflow,
      Codegen_Unsupported_Target_Op,
      Codegen_Audit_Failed,
      Codegen_Image_Too_Large,
      Codegen_Bad_ISR_Handler);

   type Func_Offset_Array is array (Func_Id) of Natural;

   --  Audit the framed-code profile, including static transfer destinations.
   --  Branches, calls and jumps must land on instruction starts in code.
   function Safe_FR80_Prefix
     (Buf : Code_Buffer; Code_Len : Natural; Base_Addr : U32 := 0) return Boolean;

   --  Same audit as Safe_FR80_Prefix, but the explicit Stage A interrupt
   --  vector wrapper may terminate with RETI. Normal framed code keeps
   --  rejecting RETI/INT and remains unchanged.
   function Safe_FR80_ISR_Prefix
     (Buf : Code_Buffer; Code_Len : Natural; Base_Addr : U32 := 0) return Boolean;

   function Safe_FR80_Code (Buf : Code_Buffer; Base_Addr : U32 := 0) return Boolean is
     (Safe_FR80_Prefix (Buf, Buf.Len, Base_Addr));

   --  Shared IR validation is target-independent. This backend emits flat code
   --  and reports unsupported initialized globals and target-specific operations
   --  (including those requiring a startup or interrupt frame) separately.
   procedure Compile_Module
     (M            : IR_Module;
      Base_Addr    : U32;
      Out_Buf      : out Code_Buffer;
      Func_Offsets : out Func_Offset_Array;
      Status       : out Codegen_Status)
   with
     Post =>
       (if Status = Codegen_OK then
          Is_Valid_Module (M)
          and then not Out_Buf.Overflow
          and then Out_Buf.Len mod 2 = 0
          and then Safe_FR80_Code (Out_Buf, Base_Addr)
          and then
            (for all Fi in Func_Id =>
               (if Fi < M.Func_Count then
                  Func_Offsets (Fi) < Out_Buf.Len
                  and then Func_Offsets (Fi) mod 2 = 0)));

   --  Complete flat image: startup stub + functions + 4-byte-aligned
   --  .rodata/.data load image. Entry is Base_Addr; function 0 is the
   --  user entry called by the startup stub.
   procedure Compile_Image
     (M            : IR_Module;
      Base_Addr    : U32;
      Out_Buf      : out Code_Buffer;
      Func_Offsets : out Func_Offset_Array;
      Layout       : out Image_Layout;
      Status       : out Codegen_Status)
   with
     Post =>
       (if Status = Codegen_OK then
          Is_Valid_Module (M)
          and then Is_Coherent_Layout (M, Layout)
          and then not Out_Buf.Overflow
          and then Out_Buf.Len = Layout.Total_Image_Size
          and then Layout.Code_Base = Base_Addr
          and then Layout.Code_Size mod 2 = 0
          and then Layout.Entry_Offset = Func_Offsets (0)
          and then Safe_FR80_Prefix (Out_Buf, Layout.Code_Size, Base_Addr)
          and then
            (for all Fi in Func_Id =>
               (if Fi < M.Func_Count then
                  Func_Offsets (Fi) < Layout.Code_Size
                  and then Func_Offsets (Fi) mod 2 = 0)));

   --  Stage A interrupt/vector entry. The wrapper saves R0..R7, R12, R13 and
   --  RP, calls a 0-argument, void, leaf IR handler, restores every saved
   --  register and returns with RETI. The handler follows the wrapper, so
   --  Out_Buf is a complete vector image placed at Base_Addr. The wrapper
   --  runs on the interrupt stack supplied by the hardware entry and restores
   --  SP exactly, leaving the saved PC/PS frame for RETI.
   --  Ordinary IR functions still reject Ctrl_FR_Reti.
   procedure Compile_ISR_Wrapper
     (M              : IR_Module;
      Handler        : Func_Id;
      Base_Addr      : U32;
      Out_Buf        : out Code_Buffer;
      Handler_Offset : out Natural;
      Status         : out Codegen_Status)
   with
     Post =>
       (if Status = Codegen_OK then
          Is_Valid_Module (M)
          and then Handler < M.Func_Count
          and then not Out_Buf.Overflow
          and then Out_Buf.Len mod 2 = 0
          and then Safe_FR80_ISR_Prefix (Out_Buf, Out_Buf.Len, Base_Addr)
          and then Handler_Offset > 0
          and then Handler_Offset < Out_Buf.Len
          and then Handler_Offset mod 2 = 0);

end Rujitsu_FR80_Codegen;
