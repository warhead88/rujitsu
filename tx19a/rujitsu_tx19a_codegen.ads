with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_Code_Buf;  use Rujitsu_Code_Buf;
with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_IR_Verify; use Rujitsu_IR_Verify;
with Rujitsu_Image;     use Rujitsu_Image;
with Rujitsu_TX19A_ISA;
use type Rujitsu_TX19A_ISA.Op_Kind;

--  SPARK Gold-checked code generator: D800-IR -> Toshiba TX19A (32-bit Big-Endian).
--  Statically proves that every emitted word decodes in the TX19A Silicon Whitelist,
--  every branch/jump is followed by an explicit NOP delay slot, and every MTC0 is
--  followed by Mtc0_Hazard_Nops (2) NOPs.
--
--  Compile_Module emits a flat code-only image and rejects initialized globals.
--  Compile_Image emits a complete target image: a whitelisted startup stub at
--  offset 0 copies the .rodata/.data load image into RAM, zeroes .bss (leaving
--  volatile MMIO globals untouched), calls function 0, and returns its result.
package Rujitsu_TX19A_Codegen with SPARK_Mode is

   type Codegen_Status is
     (Codegen_OK,
      Codegen_Bad_Base_Addr,
      Codegen_Invalid_Module,
      Codegen_Recursive_Call,
      Codegen_Initialized_Globals_Unsupported,
      Codegen_Frame_Too_Large,
      Codegen_Buffer_Overflow,
      Codegen_Branch_Out_Of_Range,
      Codegen_Unsupported_Target_Op,
      Codegen_Audit_Failed,
      Codegen_Image_Too_Large,
      Codegen_Bad_ISR_Handler);

   type Func_Offset_Array is array (Func_Id) of Natural;

   function Is_Control_Op (Op : Rujitsu_TX19A_ISA.Op_Kind) return Boolean is
     (Op in Rujitsu_TX19A_ISA.Op_Beq | Rujitsu_TX19A_ISA.Op_Bne
          | Rujitsu_TX19A_ISA.Op_Blez | Rujitsu_TX19A_ISA.Op_Bgtz
          | Rujitsu_TX19A_ISA.Op_Bltz | Rujitsu_TX19A_ISA.Op_J
          | Rujitsu_TX19A_ISA.Op_Jal | Rujitsu_TX19A_ISA.Op_Jr
          | Rujitsu_TX19A_ISA.Op_Jalr);

   function Word_Is_Safe
     (Buf : Code_Buffer; Word_Index : Natural) return Boolean
   with
     Pre => Word_Index < Buf.Len / 4;

   --  Audit only the code prefix, leaving an appended section load image
   --  (which is data, not instructions) outside the instruction stream.
   function Safe_TX19A_Prefix (Buf : Code_Buffer; Code_Len : Natural) return Boolean is
     (Code_Len mod 4 = 0
      and then Code_Len <= Buf.Len
      and then (for all W in 0 .. Code_Len / 4 - 1 => Word_Is_Safe (Buf, W)));

   function Safe_TX19A_Code (Buf : Code_Buffer) return Boolean is
     (Safe_TX19A_Prefix (Buf, Buf.Len));

   function Audit_TX19A_Code (Buf : Code_Buffer) return Boolean
   with Post => Audit_TX19A_Code'Result = Safe_TX19A_Code (Buf);

   --  Stage A interrupt/vector entry. The wrapper saves all 18 caller-saved
   --  GPRs ($at, $v0, $v1, $a0..$a3, $t0..$t9, $ra) in a 72-byte frame,
   --  calls a 0-argument, void, leaf IR handler, restores every saved GPR,
   --  releases the frame and returns with ERET. The handler is emitted
   --  immediately after the wrapper trailer, so Out_Buf is a complete vector
   --  image that can be placed at Base_Addr (for example 0xBFC00400).
   --  Layer 0 of the Stage A vector: the handler runs on the interrupted
   --  stack, since no SSCR bank switch is performed; SP must be valid at
   --  interrupt time. Ordinary IR functions still reject Ctrl_TX_Eret.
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
          and then Out_Buf.Len mod 4 = 0
          and then Safe_TX19A_Code (Out_Buf)
          and then Handler_Offset > 0
          and then Handler_Offset < Out_Buf.Len
          and then Handler_Offset mod 4 = 0);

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
          and then Out_Buf.Len mod 4 = 0
          and then Safe_TX19A_Code (Out_Buf)
          and then
            (for all Fi in Func_Id =>
               (if Fi < M.Func_Count then
                  Func_Offsets (Fi) < Out_Buf.Len
                  and then Func_Offsets (Fi) mod 4 = 0)));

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
          and then Layout.Code_Size mod 4 = 0
          and then Layout.Entry_Offset = Func_Offsets (0)
          and then Safe_TX19A_Prefix (Out_Buf, Layout.Code_Size)
          and then
            (for all Fi in Func_Id =>
               (if Fi < M.Func_Count then
                  Func_Offsets (Fi) < Layout.Code_Size
                  and then Func_Offsets (Fi) mod 4 = 0)));

end Rujitsu_TX19A_Codegen;
