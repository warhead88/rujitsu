with Rujitsu_Types; use Rujitsu_Types;

--  D800-IR: Strictly-typed 3-address CFG intermediate representation shared by
--  the Mini-SPARK frontend, reference interpreter, and TX19A / FR80 backends.
--  Fixed-capacity, heap-free, 32-bit big-endian semantics per docs/mini-spark-spec.md.
package Rujitsu_IR with SPARK_Mode, Pure is

   Max_Funcs        : constant := 64;
   --  Stage A ABI: four register parameters plus four stack parameters on
   --  both TX19A (o32 $a0..$a3 + 16($sp)..28($sp)) and FR80 (R4..R7 +
   --  0($sp)..12($sp)).
   Max_Params       : constant := 8;
   Max_VRegs        : constant := 128;
   Max_Slots        : constant := 32;
   Max_Blocks       : constant := 128;
   Max_Insts        : constant := 512;
   Max_Globals      : constant := 128;
   Max_Slot_Size    : constant := 4096;
   Max_Global_Bytes : constant := 65_536;
   Max_Init_Bytes   : constant := 65_536;

   subtype Func_Count_T   is Natural range 0 .. Max_Funcs;
   subtype Func_Id        is Natural range 0 .. Max_Funcs - 1;

   subtype Param_Count_T  is Natural range 0 .. Max_Params;
   subtype Param_Index    is Natural range 0 .. Max_Params - 1;

   subtype VReg_Count_T   is Natural range 0 .. Max_VRegs;
   subtype VReg_Id        is Natural range 0 .. Max_VRegs - 1;

   subtype Slot_Count_T   is Natural range 0 .. Max_Slots;
   subtype Slot_Id        is Natural range 0 .. Max_Slots - 1;

   subtype Block_Count_T  is Natural range 0 .. Max_Blocks;
   subtype Block_Id       is Natural range 0 .. Max_Blocks - 1;

   subtype Inst_Count_T   is Natural range 0 .. Max_Insts;
   subtype Inst_Index     is Natural range 0 .. Max_Insts - 1;

   subtype Global_Count_T is Natural range 0 .. Max_Globals;
   subtype Global_Id      is Natural range 0 .. Max_Globals - 1;

   subtype Init_Len_T     is Natural range 0 .. Max_Init_Bytes;
   subtype Init_Index     is Natural range 0 .. Max_Init_Bytes - 1;
   type Init_Byte_Array is array (Init_Index) of U8;

   type IR_Type is
     (Ty_U8,
      Ty_U16,
      Ty_U32,
      Ty_I32,
      Ty_Bool,
      Ty_Addr32);

   function Is_Integer_Type (T : IR_Type) return Boolean is
     (T in Ty_U8 | Ty_U16 | Ty_U32 | Ty_I32);

   function Is_Word32_Type (T : IR_Type) return Boolean is
     (T in Ty_U32 | Ty_I32 | Ty_Addr32);

   type BinOp_Kind is
     (Bin_Add, Bin_Sub, Bin_Mul,
      Bin_UDiv, Bin_URem, Bin_SDiv, Bin_SRem,
      Bin_And, Bin_Or, Bin_Xor,
      Bin_Shl, Bin_Lshr, Bin_Ashr);

   type Cmp_Pred is
     (Cmp_Eq, Cmp_Ne,
      Cmp_ULt, Cmp_ULe, Cmp_UGt, Cmp_UGe,
      Cmp_SLt, Cmp_SLe, Cmp_SGt, Cmp_SGe);

   type Cast_Kind is
     (Cast_ZExt8, Cast_ZExt16,
      Cast_SExt8, Cast_SExt16,
      Cast_Trunc8, Cast_Trunc16,
      Cast_Bitcast32);

   type Mem_Width is (Width_8, Width_16, Width_32);

   function Width_Bytes (W : Mem_Width) return U32 is
     (case W is
         when Width_8  => 1,
         when Width_16 => 2,
         when Width_32 => 4);

   type Barrier_Kind is (Barrier_Compiler, Barrier_MMIO);

   --  Silicon-whitelisted low-level CPU registers and control primitives
   --  for TX19A (CPU A) and FR80 (CPU B).
   type Sys_Reg_Id is
     (Sys_TX_Status,
      Sys_TX_Cause,
      Sys_TX_EPC,
      Sys_TX_SSCR,
      Sys_TX_IER,
      Sys_FR_TBR,
      Sys_FR_RP,
      Sys_FR_USP,
      Sys_FR_MDH,
      Sys_FR_MDL,
      Sys_FR_PS);

   type Cpu_Ctrl_Kind is
     (Ctrl_TX_DI,
      Ctrl_TX_EI,
      Ctrl_TX_Eret,
      Ctrl_TX_Wait,
      Ctrl_FR_Stilm,
      Ctrl_FR_Orccr,
      Ctrl_FR_Andccr,
      Ctrl_FR_Int,
      Ctrl_FR_Reti);

   type Inst_Kind is
     (Op_Const_U32,
      Op_Copy,
      Op_BinOp,
      Op_Cmp,
      Op_Cast,
      Op_Frame_Addr,
      Op_Global_Addr,
      Op_Ptr_Add,
      Op_Load,
      Op_Store,
      Op_Call,
      Op_Barrier,
      Op_Sys_Read,
      Op_Sys_Write,
      Op_Sys_Ctrl);

   type Call_Arg_Array is array (Param_Index) of VReg_Id;

   type Instruction is record
      Kind        : Inst_Kind      := Op_Barrier;
      Dst         : VReg_Id        := 0;
      Has_Dst     : Boolean        := False;
      Src1        : VReg_Id        := 0;
      Src2        : VReg_Id        := 0;
      Imm         : U32            := 0;
      Bin         : BinOp_Kind     := Bin_Add;
      Pred        : Cmp_Pred       := Cmp_Eq;
      Cast        : Cast_Kind      := Cast_ZExt8;
      Width       : Mem_Width      := Width_32;
      Is_Volatile : Boolean        := False;
      Slot        : Slot_Id        := 0;
      Global      : Global_Id      := 0;
      Callee      : Func_Id        := 0;
      Arg_Count   : Param_Count_T  := 0;
      Args        : Call_Arg_Array := (others => 0);
      Barrier     : Barrier_Kind   := Barrier_Compiler;
      Sys_Reg     : Sys_Reg_Id     := Sys_TX_Status;
      Cpu_Ctrl    : Cpu_Ctrl_Kind  := Ctrl_TX_DI;
   end record;

   type Term_Kind is (Term_Jump, Term_Branch, Term_Ret);

   type Terminator is record
      Kind     : Term_Kind := Term_Ret;
      Cond     : VReg_Id   := 0;
      True_BB  : Block_Id  := 0;
      False_BB : Block_Id  := 0;
      Has_Val  : Boolean   := False;
      Ret_Val  : VReg_Id   := 0;
   end record;

   type Basic_Block is record
      First_Inst : Inst_Count_T := 0;
      Inst_Count : Inst_Count_T := 0;
      Term       : Terminator   := (others => <>);
   end record;

   type Slot_Desc is record
      Size_Bytes  : U32 := 4;
      Align_Bytes : U32 := 4;
   end record;

   type Section_Kind is (Sec_Rodata, Sec_Data, Sec_Bss);

   type Global_Desc is record
      Section     : Section_Kind := Sec_Bss;
      Addr        : U32          := 0;
      Size_Bytes  : U32          := 4;
      Align_Bytes : U32          := 4;
      Has_Init    : Boolean      := False;
      Init_Offset : Init_Len_T   := 0;
      Init_Size   : Init_Len_T   := 0;
      --  Volatile globals model MMIO registers. The static image never
      --  copies bytes into or zeroes them, and the interpreter leaves their
      --  externally supplied contents untouched.
      Is_Volatile : Boolean      := False;
   end record;

   type Param_Type_Array is array (Param_Index) of IR_Type;
   type VReg_Type_Array  is array (VReg_Id) of IR_Type;
   type Slot_Array       is array (Slot_Id) of Slot_Desc;
   type Block_Array      is array (Block_Id) of Basic_Block;
   type Inst_Array       is array (Inst_Index) of Instruction;
   type Global_Array     is array (Global_Id) of Global_Desc;

   type IR_Function is record
      Param_Count : Param_Count_T    := 0;
      Param_Types : Param_Type_Array := (others => Ty_U32);
      Has_Return  : Boolean          := False;
      Return_Type : IR_Type          := Ty_U32;
      VReg_Count  : VReg_Count_T     := 0;
      VReg_Types  : VReg_Type_Array  := (others => Ty_U32);
      Slot_Count  : Slot_Count_T     := 0;
      Slots       : Slot_Array       := (others => <>);
      Block_Count : Block_Count_T    := 0;
      Blocks      : Block_Array      := (others => <>);
      Inst_Count  : Inst_Count_T     := 0;
      Insts       : Inst_Array       := (others => <>);
   end record;

   type Func_Array is array (Func_Id) of IR_Function;

   type IR_Module is record
      Global_Count : Global_Count_T  := 0;
      Globals      : Global_Array    := (others => <>);
      Init_Len     : Init_Len_T      := 0;
      Init_Pool    : Init_Byte_Array := (others => 0);
      Func_Count   : Func_Count_T    := 0;
      Funcs        : Func_Array      := (others => <>);
   end record;

   --  Convenience constructors for building D800-IR instructions cleanly.

   function Make_Const (Dst : VReg_Id; Val : U32) return Instruction is
     ((Kind => Op_Const_U32, Dst => Dst, Has_Dst => True, Imm => Val, others => <>));

   function Make_Copy (Dst, Src : VReg_Id) return Instruction is
     ((Kind => Op_Copy, Dst => Dst, Has_Dst => True, Src1 => Src, others => <>));

   function Make_BinOp (Dst : VReg_Id; Op : BinOp_Kind; Lhs, Rhs : VReg_Id) return Instruction is
     ((Kind => Op_BinOp, Dst => Dst, Has_Dst => True, Bin => Op, Src1 => Lhs, Src2 => Rhs, others => <>));

   function Make_Cmp (Dst : VReg_Id; Pred : Cmp_Pred; Lhs, Rhs : VReg_Id) return Instruction is
     ((Kind => Op_Cmp, Dst => Dst, Has_Dst => True, Pred => Pred, Src1 => Lhs, Src2 => Rhs, others => <>));

   function Make_Cast (Dst : VReg_Id; Kind : Cast_Kind; Src : VReg_Id) return Instruction is
     ((Kind => Op_Cast, Dst => Dst, Has_Dst => True, Cast => Kind, Src1 => Src, others => <>));

   function Make_Frame_Addr (Dst : VReg_Id; Slot : Slot_Id; Offset : U32 := 0) return Instruction is
     ((Kind => Op_Frame_Addr, Dst => Dst, Has_Dst => True, Slot => Slot, Imm => Offset, others => <>));

   function Make_Global_Addr (Dst : VReg_Id; Global : Global_Id; Offset : U32 := 0) return Instruction is
     ((Kind => Op_Global_Addr, Dst => Dst, Has_Dst => True, Global => Global, Imm => Offset, others => <>));

   function Make_Ptr_Add (Dst, Base, Idx : VReg_Id) return Instruction is
     ((Kind => Op_Ptr_Add, Dst => Dst, Has_Dst => True, Src1 => Base, Src2 => Idx, others => <>));

   function Make_Load
     (Dst : VReg_Id; Width : Mem_Width; Addr : VReg_Id; Is_Volatile : Boolean := False)
      return Instruction
   is
     ((Kind => Op_Load, Dst => Dst, Has_Dst => True, Width => Width, Src1 => Addr,
       Is_Volatile => Is_Volatile, others => <>));

   function Make_Store
     (Width : Mem_Width; Addr, Val : VReg_Id; Is_Volatile : Boolean := False)
      return Instruction
   is
     ((Kind => Op_Store, Width => Width, Src1 => Addr, Src2 => Val,
       Is_Volatile => Is_Volatile, others => <>));

   function Make_Call
     (Has_Dst   : Boolean;
      Dst       : VReg_Id;
      Callee    : Func_Id;
      Arg_Count : Param_Count_T;
      Args      : Call_Arg_Array)
      return Instruction
   is
     ((Kind => Op_Call, Has_Dst => Has_Dst, Dst => Dst, Callee => Callee,
       Arg_Count => Arg_Count, Args => Args, others => <>));

   function Make_Barrier (B : Barrier_Kind := Barrier_MMIO) return Instruction is
     ((Kind => Op_Barrier, Barrier => B, others => <>));

   function Make_Sys_Read (Dst : VReg_Id; S : Sys_Reg_Id) return Instruction is
     ((Kind => Op_Sys_Read, Has_Dst => True, Dst => Dst, Sys_Reg => S, others => <>));

   function Make_Sys_Write (S : Sys_Reg_Id; Src : VReg_Id) return Instruction is
     ((Kind => Op_Sys_Write, Has_Dst => False, Src1 => Src, Sys_Reg => S, others => <>));

   function Make_Sys_Ctrl (C : Cpu_Ctrl_Kind; Imm : U32 := 0) return Instruction is
     ((Kind => Op_Sys_Ctrl, Has_Dst => False, Cpu_Ctrl => C, Imm => Imm, others => <>));

   function Make_Jump (Target : Block_Id) return Terminator is
     ((Kind => Term_Jump, True_BB => Target, others => <>));

   function Make_Branch (Cond : VReg_Id; True_BB, False_BB : Block_Id) return Terminator is
     ((Kind => Term_Branch, Cond => Cond, True_BB => True_BB, False_BB => False_BB, others => <>));

   function Make_Ret_Void return Terminator is
     ((Kind => Term_Ret, Has_Val => False, others => <>));

   function Make_Ret_Val (Val : VReg_Id) return Terminator is
     ((Kind => Term_Ret, Has_Val => True, Ret_Val => Val, others => <>));

end Rujitsu_IR;
