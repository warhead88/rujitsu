with Rujitsu_Types; use Rujitsu_Types;
with Rujitsu_IR;    use Rujitsu_IR;

--  SPARK Gold structural and type verifier for D800-IR modules.
--  Establishes Is_Valid_Module (M), discharging bounds and type invariants
--  for the reference interpreter and the TX19A / FR80 code generators.
package Rujitsu_IR_Verify with SPARK_Mode, Pure is

   type Verify_Error is
     (Err_None,
      Err_No_Functions,
      Err_Invalid_Global_Desc,
      Err_No_Blocks,
      Err_Param_VRegs,
      Err_Param_Type_Mismatch,
      Err_Invalid_Slot_Desc,
      Err_Block_Range,
      Err_Invalid_Inst,
      Err_Invalid_Terminator,
      Err_Recursion_Detected);

   type Func_Rank_Array is array (Func_Id) of Natural;

   type Verify_Result is record
      OK         : Boolean         := False;
      Err        : Verify_Error    := Err_None;
      Func_Idx   : Natural         := 0;
      Block_Idx  : Natural         := 0;
      Inst_Idx   : Natural         := 0;
      Call_Ranks : Func_Rank_Array := (others => 0);
   end record;

   function Is_Valid_Global_Desc (G : Global_Desc; Init_Len : Init_Len_T) return Boolean is
     (G.Size_Bytes in 1 .. 65_536
      and then G.Align_Bytes in 1 | 2 | 4
      and then G.Addr mod G.Align_Bytes = 0
      and then G.Addr <= U32'Last - (G.Size_Bytes - 1)
      and then
        (if G.Is_Volatile then
           not G.Has_Init and then G.Init_Size = 0
         elsif G.Has_Init then
           G.Section in Sec_Rodata | Sec_Data
           and then G.Init_Size = Natural (G.Size_Bytes)
           and then G.Init_Offset <= Init_Len
           and then G.Init_Size <= Init_Len - G.Init_Offset
         else
           G.Init_Size = 0));

   function Is_Valid_Slot_Desc (S : Slot_Desc) return Boolean is
     (S.Size_Bytes in 1 .. Max_Slot_Size and then S.Align_Bytes in 1 | 2 | 4);

   function Width_Matches_Type (W : Mem_Width; T : IR_Type) return Boolean is
     (case W is
         when Width_8  => T in Ty_U8 | Ty_Bool,
         when Width_16 => T = Ty_U16,
         when Width_32 => T in Ty_U32 | Ty_I32 | Ty_Addr32);

   function Is_Valid_BinOp_Types (Op : BinOp_Kind; Dst_T, Lhs_T, Rhs_T : IR_Type) return Boolean is
     (case Op is
         when Bin_Add | Bin_Sub | Bin_Mul | Bin_And | Bin_Or | Bin_Xor =>
            Dst_T in Ty_U32 | Ty_I32 and then Lhs_T = Dst_T and then Rhs_T = Dst_T,
         when Bin_UDiv | Bin_URem | Bin_Lshr =>
            Dst_T = Ty_U32 and then Lhs_T = Ty_U32 and then Rhs_T = Ty_U32,
         when Bin_SDiv | Bin_SRem =>
            Dst_T = Ty_I32 and then Lhs_T = Ty_I32 and then Rhs_T = Ty_I32,
         when Bin_Shl =>
            Dst_T in Ty_U32 | Ty_I32 and then Lhs_T = Dst_T and then Rhs_T = Ty_U32,
         when Bin_Ashr =>
            Dst_T = Ty_I32 and then Lhs_T = Ty_I32 and then Rhs_T = Ty_U32);

   function Is_Valid_Cmp_Types (Pred : Cmp_Pred; Dst_T, Lhs_T, Rhs_T : IR_Type) return Boolean is
     (Dst_T = Ty_Bool
      and then Lhs_T = Rhs_T
      and then
        (case Pred is
            when Cmp_Eq | Cmp_Ne => True,
            when Cmp_ULt | Cmp_ULe | Cmp_UGt | Cmp_UGe =>
               Lhs_T in Ty_U8 | Ty_U16 | Ty_U32 | Ty_Addr32,
            when Cmp_SLt | Cmp_SLe | Cmp_SGt | Cmp_SGe =>
               Lhs_T = Ty_I32));

   function Is_Valid_Cast_Types (Kind : Cast_Kind; Dst_T, Src_T : IR_Type) return Boolean is
     (case Kind is
         when Cast_ZExt8     => Src_T in Ty_U8 | Ty_Bool and then Dst_T in Ty_U16 | Ty_U32 | Ty_I32,
         when Cast_ZExt16    => Src_T = Ty_U16 and then Dst_T in Ty_U32 | Ty_I32,
         when Cast_SExt8     => Src_T in Ty_U8 | Ty_U32 | Ty_I32 and then Dst_T = Ty_I32,
         when Cast_SExt16    => Src_T in Ty_U16 | Ty_U32 | Ty_I32 and then Dst_T = Ty_I32,
         when Cast_Trunc8    => Src_T in Ty_U16 | Ty_U32 | Ty_I32 and then Dst_T = Ty_U8,
         when Cast_Trunc16   => Src_T in Ty_U32 | Ty_I32 and then Dst_T = Ty_U16,
         when Cast_Bitcast32 => Is_Word32_Type (Src_T) and then Is_Word32_Type (Dst_T));

   function Is_Valid_Const_Imm (T : IR_Type; Imm : U32) return Boolean is
     (case T is
         when Ty_Bool   => Imm <= 1,
         when Ty_U8     => Imm <= 16#FF#,
         when Ty_U16    => Imm <= 16#FFFF#,
         when Ty_U32 | Ty_I32 | Ty_Addr32 => True);

   function Is_Valid_Inst
     (M    : IR_Module;
      F    : IR_Function;
      Inst : Instruction) return Boolean
   is
     (case Inst.Kind is
         when Op_Const_U32 =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Is_Valid_Const_Imm (F.VReg_Types (Inst.Dst), Inst.Imm),
         when Op_Copy =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Inst.Src1 < F.VReg_Count
            and then F.VReg_Types (Inst.Dst) = F.VReg_Types (Inst.Src1),
         when Op_BinOp =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Inst.Src1 < F.VReg_Count
            and then Inst.Src2 < F.VReg_Count
            and then Is_Valid_BinOp_Types
              (Inst.Bin,
               F.VReg_Types (Inst.Dst),
               F.VReg_Types (Inst.Src1),
               F.VReg_Types (Inst.Src2)),
         when Op_Cmp =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Inst.Src1 < F.VReg_Count
            and then Inst.Src2 < F.VReg_Count
            and then Is_Valid_Cmp_Types
              (Inst.Pred,
               F.VReg_Types (Inst.Dst),
               F.VReg_Types (Inst.Src1),
               F.VReg_Types (Inst.Src2)),
         when Op_Cast =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Inst.Src1 < F.VReg_Count
            and then Is_Valid_Cast_Types
              (Inst.Cast,
               F.VReg_Types (Inst.Dst),
               F.VReg_Types (Inst.Src1)),
         when Op_Frame_Addr =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then F.VReg_Types (Inst.Dst) = Ty_Addr32
            and then Inst.Slot < F.Slot_Count
            and then Inst.Imm <= F.Slots (Inst.Slot).Size_Bytes,
         when Op_Global_Addr =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then F.VReg_Types (Inst.Dst) = Ty_Addr32
            and then Inst.Global < M.Global_Count
            and then Inst.Imm <= M.Globals (Inst.Global).Size_Bytes
            and then Inst.Imm <= U32'Last - M.Globals (Inst.Global).Addr,
         when Op_Ptr_Add =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Inst.Src1 < F.VReg_Count
            and then Inst.Src2 < F.VReg_Count
            and then F.VReg_Types (Inst.Dst) = Ty_Addr32
            and then F.VReg_Types (Inst.Src1) = Ty_Addr32
            and then F.VReg_Types (Inst.Src2) in Ty_U32 | Ty_I32,
         when Op_Load =>
            Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then Inst.Src1 < F.VReg_Count
            and then F.VReg_Types (Inst.Src1) = Ty_Addr32
            and then Width_Matches_Type (Inst.Width, F.VReg_Types (Inst.Dst)),
         when Op_Store =>
            not Inst.Has_Dst
            and then Inst.Src1 < F.VReg_Count
            and then Inst.Src2 < F.VReg_Count
            and then F.VReg_Types (Inst.Src1) = Ty_Addr32
            and then Width_Matches_Type (Inst.Width, F.VReg_Types (Inst.Src2)),
         when Op_Call =>
            Inst.Callee < M.Func_Count
            and then Inst.Arg_Count = M.Funcs (Inst.Callee).Param_Count
            and then
              (for all K in Param_Index =>
                 (if K < Inst.Arg_Count then
                    Inst.Args (K) < F.VReg_Count
                    and then F.VReg_Types (Inst.Args (K)) = M.Funcs (Inst.Callee).Param_Types (K)))
            and then
              (if Inst.Has_Dst then
                 M.Funcs (Inst.Callee).Has_Return
                 and then Inst.Dst < F.VReg_Count
                 and then F.VReg_Types (Inst.Dst) = M.Funcs (Inst.Callee).Return_Type
               else
                 not M.Funcs (Inst.Callee).Has_Return),
         when Op_Barrier =>
            not Inst.Has_Dst,
         when Op_Sys_Read =>
            Inst.Sys_Reg /= Sys_FR_TBR
            and then Inst.Has_Dst
            and then Inst.Dst < F.VReg_Count
            and then F.VReg_Types (Inst.Dst) = Ty_U32,
         when Op_Sys_Write =>
            not Inst.Has_Dst
            and then Inst.Src1 < F.VReg_Count
            and then F.VReg_Types (Inst.Src1) = Ty_U32
            and then Inst.Sys_Reg /= Sys_FR_PS,
         when Op_Sys_Ctrl =>
            not Inst.Has_Dst
            and then
              (if Inst.Cpu_Ctrl in Ctrl_FR_Stilm | Ctrl_FR_Orccr | Ctrl_FR_Andccr | Ctrl_FR_Int then
                 Inst.Imm <= 255
               else
                 Inst.Imm = 0));

   function Is_Valid_Terminator (F : IR_Function; T : Terminator) return Boolean is
     (case T.Kind is
         when Term_Jump =>
            T.True_BB < F.Block_Count,
         when Term_Branch =>
            T.Cond < F.VReg_Count
            and then F.VReg_Types (T.Cond) = Ty_Bool
            and then T.True_BB < F.Block_Count
            and then T.False_BB < F.Block_Count,
         when Term_Ret =>
            T.Has_Val = F.Has_Return
            and then
              (if T.Has_Val then
                 T.Ret_Val < F.VReg_Count
                 and then F.VReg_Types (T.Ret_Val) = F.Return_Type));

   function Is_Valid_Block
     (M : IR_Module; F : IR_Function; Blk : Basic_Block) return Boolean is
     (Blk.First_Inst <= F.Inst_Count
      and then Blk.Inst_Count <= F.Inst_Count - Blk.First_Inst
      and then Is_Valid_Terminator (F, Blk.Term)
      and then
        (for all Off in Inst_Index =>
           (if Off < Blk.Inst_Count then
              Is_Valid_Inst (M, F, F.Insts (Blk.First_Inst + Off)))));

   function Is_Valid_Function (M : IR_Module; F : IR_Function) return Boolean is
     (F.Block_Count >= 1
      and then F.VReg_Count >= F.Param_Count
      and then
        (for all P in Param_Index =>
           (if P < F.Param_Count then F.VReg_Types (P) = F.Param_Types (P)))
      and then
        (for all S in Slot_Id =>
           (if S < F.Slot_Count then Is_Valid_Slot_Desc (F.Slots (S))))
      and then
        (for all B in Block_Id =>
           (if B < F.Block_Count then Is_Valid_Block (M, F, F.Blocks (B)))));

   function Is_Valid_Module (M : IR_Module) return Boolean is
     (M.Func_Count >= 1
      and then
        (for all G in Global_Id =>
           (if G < M.Global_Count then Is_Valid_Global_Desc (M.Globals (G), M.Init_Len)))
      and then
        (for all Fi in Func_Id =>
           (if Fi < M.Func_Count then Is_Valid_Function (M, M.Funcs (Fi)))));

   procedure Lemma_Valid_Block_Instruction
     (M : IR_Module; Fi : Func_Id; B : Block_Id; Off : Inst_Index)
   with
     Ghost,
     Pre => Fi < M.Func_Count
       and then Is_Valid_Function (M, M.Funcs (Fi))
       and then B < M.Funcs (Fi).Block_Count
       and then Off < M.Funcs (Fi).Blocks (B).Inst_Count,
     Post => Is_Valid_Inst
       (M, M.Funcs (Fi), M.Funcs (Fi).Insts (M.Funcs (Fi).Blocks (B).First_Inst + Off));

   function Is_Valid_Call_Order (M : IR_Module; Ranks : Func_Rank_Array) return Boolean is
     (for all Fi in Func_Id =>
        (if Fi < M.Func_Count then
           (for all B in Block_Id =>
              (if B < M.Funcs (Fi).Block_Count then
                 (for all Off in Inst_Index =>
                    (if Off < M.Funcs (Fi).Blocks (B).Inst_Count
                       and then M.Funcs (Fi).Blocks (B).First_Inst + Off < M.Funcs (Fi).Inst_Count
                       and then M.Funcs (Fi).Insts (M.Funcs (Fi).Blocks (B).First_Inst + Off).Kind = Op_Call
                     then
                       Ranks (M.Funcs (Fi).Insts (M.Funcs (Fi).Blocks (B).First_Inst + Off).Callee)
                         < Ranks (Fi)))))));

   function Verify_Module (M : IR_Module) return Verify_Result
   with
     Post =>
       (if Verify_Module'Result.OK then
          Is_Valid_Module (M)
          and then Is_Valid_Call_Order (M, Verify_Module'Result.Call_Ranks)
        else
          not Is_Valid_Module (M)
          or else Verify_Module'Result.Err = Err_Recursion_Detected);

end Rujitsu_IR_Verify;
