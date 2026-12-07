with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_Code_Buf;  use Rujitsu_Code_Buf;
with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_IR_Verify; use Rujitsu_IR_Verify;
with Rujitsu_IR_Interp; use Rujitsu_IR_Interp;
with Rujitsu_IR_Opt;    use Rujitsu_IR_Opt;
with Rujitsu_TX19A_Codegen;
with Rujitsu_FR80_Codegen;

--  Host self-test and differential artifact generator for the D800-IR
--  optimizer (constant folding, copy propagation, dead pure code removal).
--
--  Every module is verified with Rujitsu_IR_Verify before and after
--  Optimize_Module, executed by the SPARK reference interpreter on both the
--  original and the optimized form, compiled for TX19A and FR80, and its IR /
--  machine-code size reductions are measured.
--
--  Usage:
--    ./rujitsu/bin/rujitsu_opt_selftest              (in-process checks only)
--    ./rujitsu/bin/rujitsu_opt_selftest <emit_dir>   (also writes .bin,
--                                                     cases.tsv, opt_stats.tsv)
procedure Rujitsu_Opt_Selftest is
   procedure Run_Main is
   package TX_CG renames Rujitsu_TX19A_Codegen;
   package FR_CG renames Rujitsu_FR80_Codegen;

   use type TX_CG.Codegen_Status;
   use type FR_CG.Codegen_Status;

   Base_Addr : constant U32 := 16#0001_0000#;
   Failed    : Boolean := False;
   Emit_Mode : constant Boolean := Ada.Command_Line.Argument_Count >= 1;
   Emit_Dir  : constant String :=
     (if Emit_Mode then Ada.Command_Line.Argument (1) else "");

   Cases_File : Ada.Text_IO.File_Type;
   Stats_File : Ada.Text_IO.File_Type;

   Total_Cases        : Natural := 0;
   Total_Insts_Before : Natural := 0;
   Total_Insts_After  : Natural := 0;
   Total_TX_Orig      : Natural := 0;
   Total_TX_Opt       : Natural := 0;
   Total_FR_Orig      : Natural := 0;
   Total_FR_Opt       : Natural := 0;

   type Pos_Array is array (Inst_Index) of Inst_Index;

   procedure Fail (Msg : String) is
   begin
      Ada.Text_IO.Put_Line ("FAIL: " & Msg);
      Failed := True;
   end Fail;

   function Hex_U32 (V : U32) return String is
      Digits_Str : constant String := "0123456789ABCDEF";
      Res        : String (1 .. 10) := "0x00000000";
      Tmp        : U32 := V;
   begin
      for I in reverse 3 .. 10 loop
         Res (I) := Digits_Str (Natural (Tmp and 16#F#) + 1);
         Tmp := Shift_Right (Tmp, 4);
      end loop;
      return Res;
   end Hex_U32;

   procedure Add_Inst
     (F : in out IR_Function; B : Block_Id; Inst : Rujitsu_IR.Instruction)
   is
      Idx : constant Inst_Index := F.Inst_Count;
   begin
      if F.Blocks (B).Inst_Count = 0 then
         F.Blocks (B).First_Inst := Idx;
      end if;
      F.Insts (Idx) := Inst;
      F.Inst_Count := F.Inst_Count + 1;
      F.Blocks (B).Inst_Count := F.Blocks (B).Inst_Count + 1;
   end Add_Inst;

   function Count_Insts (M : IR_Module) return Natural is
      Total : Natural := 0;
   begin
      for Fi in Func_Id loop
         if Fi < M.Func_Count then
            for B in Block_Id loop
               if B < M.Funcs (Fi).Block_Count then
                  Total := Total + Natural (M.Funcs (Fi).Blocks (B).Inst_Count);
               end if;
            end loop;
         end if;
      end loop;
      return Total;
   end Count_Insts;

   function Count_Bin (F : IR_Function; Op : BinOp_Kind) return Natural is
      Total : Natural := 0;
   begin
      for B in Block_Id loop
         if B < F.Block_Count then
            for Off in Inst_Count_T loop
               if Off < F.Blocks (B).Inst_Count then
                  declare
                     I : constant Instruction :=
                       F.Insts (F.Blocks (B).First_Inst + Off);
                  begin
                     if I.Kind = Op_BinOp and then I.Bin = Op then
                        Total := Total + 1;
                     end if;
                  end;
               end if;
            end loop;
         end if;
      end loop;
      return Total;
   end Count_Bin;

   function Count_Kind (F : IR_Function; Kind : Inst_Kind) return Natural is
      Total : Natural := 0;
   begin
      for B in Block_Id loop
         if B < F.Block_Count then
            for Off in Inst_Count_T loop
               if Off < F.Blocks (B).Inst_Count
                 and then F.Insts (F.Blocks (B).First_Inst + Off).Kind = Kind
               then
                  Total := Total + 1;
               end if;
            end loop;
         end if;
      end loop;
      return Total;
   end Count_Kind;

   procedure Write_Binary (Path : String; Buf : Code_Buffer) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
      S : Stream_Access;
   begin
      if Buf.Len = 0 then
         Fail ("empty binary " & Path);
         return;
      end if;
      Create (F, Out_File, Path);
      S := Stream (F);
      for I in 0 .. Buf.Len - 1 loop
         U8'Write (S, Buf.Data (I));
      end loop;
      Close (F);
   end Write_Binary;

   procedure Record_Case
     (Mod_Name : String;
      Case_Tag : String;
      TX_Off   : Natural;
      FR_Off   : Natural;
      A0, A1, A2, A3 : U32;
      Expected : U32)
   is
   begin
      if Emit_Mode then
         Ada.Text_IO.Put_Line
           (Cases_File,
            Mod_Name & ASCII.HT & Case_Tag & ASCII.HT
            & Hex_U32 (Base_Addr + U32 (TX_Off)) & ASCII.HT
            & Hex_U32 (Base_Addr + U32 (FR_Off)) & ASCII.HT
            & Hex_U32 (A0) & ASCII.HT & Hex_U32 (A1) & ASCII.HT
            & Hex_U32 (A2) & ASCII.HT & Hex_U32 (A3) & ASCII.HT
            & Hex_U32 (Expected));
      end if;
   end Record_Case;

   --  Verify, optimize, verify again, measure IR and machine-code savings.
   --  Both code generators audit every emitted instruction internally.
   procedure Optimize_And_Audit
     (Name : String;
      Orig : IR_Module;
      Opt  : out IR_Module;
      Stats : out Opt_Stats;
      TX_Orig_Offs : out TX_CG.Func_Offset_Array;
      FR_Orig_Offs : out FR_CG.Func_Offset_Array;
      TX_Opt_Offs  : out TX_CG.Func_Offset_Array;
      FR_Opt_Offs  : out FR_CG.Func_Offset_Array)
   is
      V_Orig : constant Verify_Result := Verify_Module (Orig);
      V_Opt  : Verify_Result;
      OK     : Boolean;
      Before : constant Natural := Count_Insts (Orig);

      TX_Orig_Buf, TX_Opt_Buf : Code_Buffer;
      FR_Orig_Buf, FR_Opt_Buf : Code_Buffer;
      TX_Orig_St, TX_Opt_St   : TX_CG.Codegen_Status;
      FR_Orig_St, FR_Opt_St   : FR_CG.Codegen_Status;
   begin
      Stats := (others => 0);
      TX_Orig_Offs := (others => 0);
      FR_Orig_Offs := (others => 0);
      TX_Opt_Offs  := (others => 0);
      FR_Opt_Offs  := (others => 0);

      if not Is_Valid_Module (Orig) then
         Fail (Name & ": Is_Valid_Module failed before optimization, verify err="
               & V_Orig.Err'Image);
         return;
      end if;
      if not V_Orig.OK then
         Fail (Name & ": Verify_Module failed before optimization: "
               & V_Orig.Err'Image);
         return;
      end if;

      Opt := Orig;
      Optimize_Module (Opt, Stats, OK);

      if not OK then
         Fail (Name & ": Optimize_Module reported an invalid module");
         return;
      end if;
      V_Opt := Verify_Module (Opt);
      if not V_Opt.OK then
         Fail (Name & ": Verify_Module failed after optimization: "
               & V_Opt.Err'Image);
         return;
      end if;
      if not Is_Valid_Module (Opt) then
         Fail (Name & ": Is_Valid_Module failed after optimization");
         return;
      end if;

      if Stats.Insts_Before /= Before then
         Fail (Name & ": Insts_Before" & Stats.Insts_Before'Image
               & " /= actual" & Before'Image);
      end if;
      if Stats.Insts_After /= Count_Insts (Opt) then
         Fail (Name & ": Insts_After" & Stats.Insts_After'Image
               & " /= actual" & Count_Insts (Opt)'Image);
      end if;
      if Stats.Insts_After >= Stats.Insts_Before then
         Fail (Name & ": optimizer did not reduce instruction count");
      end if;
      if Stats.Insts_After /= Stats.Insts_Before - Stats.Removed_Count then
         Fail (Name & ": Insts_After /= Insts_Before - Removed_Count");
      end if;

      TX_CG.Compile_Module (Orig, Base_Addr, TX_Orig_Buf, TX_Orig_Offs, TX_Orig_St);
      if TX_Orig_St /= TX_CG.Codegen_OK then
         Fail (Name & ": TX19A original compile failed: " & TX_Orig_St'Image);
         return;
      end if;
      FR_CG.Compile_Module (Orig, Base_Addr, FR_Orig_Buf, FR_Orig_Offs, FR_Orig_St);
      if FR_Orig_St /= FR_CG.Codegen_OK then
         Fail (Name & ": FR80 original compile failed: " & FR_Orig_St'Image);
         return;
      end if;

      TX_CG.Compile_Module (Opt, Base_Addr, TX_Opt_Buf, TX_Opt_Offs, TX_Opt_St);
      if TX_Opt_St /= TX_CG.Codegen_OK then
         Fail (Name & ": TX19A optimized compile failed: " & TX_Opt_St'Image);
         return;
      end if;
      FR_CG.Compile_Module (Opt, Base_Addr, FR_Opt_Buf, FR_Opt_Offs, FR_Opt_St);
      if FR_Opt_St /= FR_CG.Codegen_OK then
         Fail (Name & ": FR80 optimized compile failed: " & FR_Opt_St'Image);
         return;
      end if;

      if TX_Opt_Buf.Len >= TX_Orig_Buf.Len then
         Fail (Name & ": TX19A bytes did not shrink:"
               & TX_Orig_Buf.Len'Image & " ->" & TX_Opt_Buf.Len'Image);
      end if;
      if FR_Opt_Buf.Len >= FR_Orig_Buf.Len then
         Fail (Name & ": FR80 bytes did not shrink:"
               & FR_Orig_Buf.Len'Image & " ->" & FR_Opt_Buf.Len'Image);
      end if;

      if Emit_Mode then
         Write_Binary (Emit_Dir & "/" & Name & "_orig_tx.bin", TX_Orig_Buf);
         Write_Binary (Emit_Dir & "/" & Name & "_orig_fr.bin", FR_Orig_Buf);
         Write_Binary (Emit_Dir & "/" & Name & "_opt_tx.bin", TX_Opt_Buf);
         Write_Binary (Emit_Dir & "/" & Name & "_opt_fr.bin", FR_Opt_Buf);
         Ada.Text_IO.Put_Line
           (Stats_File,
            Name & ASCII.HT
            & Stats.Insts_Before'Image & ASCII.HT
            & Stats.Insts_After'Image & ASCII.HT
            & Stats.Folded_Count'Image & ASCII.HT
            & Stats.Propagated_Count'Image & ASCII.HT
            & Stats.Removed_Count'Image & ASCII.HT
            & TX_Orig_Buf.Len'Image & ASCII.HT
            & TX_Opt_Buf.Len'Image & ASCII.HT
            & FR_Orig_Buf.Len'Image & ASCII.HT
            & FR_Opt_Buf.Len'Image);
      end if;

      Total_Insts_Before := Total_Insts_Before + Stats.Insts_Before;
      Total_Insts_After  := Total_Insts_After + Stats.Insts_After;
      Total_TX_Orig := Total_TX_Orig + TX_Orig_Buf.Len;
      Total_TX_Opt  := Total_TX_Opt + TX_Opt_Buf.Len;
      Total_FR_Orig := Total_FR_Orig + FR_Orig_Buf.Len;
      Total_FR_Opt  := Total_FR_Opt + FR_Opt_Buf.Len;

      Ada.Text_IO.Put_Line
        ("  " & Name & ": IR" & Stats.Insts_Before'Image & " ->"
         & Stats.Insts_After'Image
         & ", folded" & Stats.Folded_Count'Image
         & ", propagated" & Stats.Propagated_Count'Image
         & ", removed" & Stats.Removed_Count'Image
         & ", TX" & TX_Orig_Buf.Len'Image & "B ->" & TX_Opt_Buf.Len'Image
         & "B, FR" & FR_Orig_Buf.Len'Image & "B ->" & FR_Opt_Buf.Len'Image & "B");
   end Optimize_And_Audit;

   --  Execute one case on the reference interpreter for BOTH forms, require
   --  bit-identical results and the hard-coded expected value, then emit the
   --  TX19A/FR80 probe cases for both forms.
   procedure Run_Case
     (Name : String;
      Tag  : String;
      Orig : IR_Module;
      Opt  : IR_Module;
      Entry_Func : Func_Id;
      TX_Orig_Offs : TX_CG.Func_Offset_Array;
      FR_Orig_Offs : FR_CG.Func_Offset_Array;
      TX_Opt_Offs  : TX_CG.Func_Offset_Array;
      FR_Opt_Offs  : FR_CG.Func_Offset_Array;
      A0, A1, A2, A3 : U32;
      Expected : U32)
   is
      Mem_Orig, Mem_Opt : Machine_Memory;
      R_Orig, R_Opt     : Exec_Result;
      Args : constant Arg_Values :=
        (0 => A0, 1 => A1, 2 => A2, 3 => A3, others => 0);
   begin
      Init_Memory (Mem_Orig);
      Execute_Function (Orig, Entry_Func, Args, Mem_Orig, 200_000, R_Orig);
      Init_Memory (Mem_Opt);
      Execute_Function (Opt, Entry_Func, Args, Mem_Opt, 200_000, R_Opt);

      if R_Orig.Status /= Status_OK or else not R_Orig.Has_Return then
         Fail (Name & "/" & Tag & " original interp status="
               & R_Orig.Status'Image);
         return;
      end if;
      if R_Opt.Status /= Status_OK or else not R_Opt.Has_Return then
         Fail (Name & "/" & Tag & " optimized interp status="
               & R_Opt.Status'Image);
         return;
      end if;
      if R_Orig.Return_Val /= Expected then
         Fail (Name & "/" & Tag & " original got="
               & Hex_U32 (R_Orig.Return_Val) & " expected=" & Hex_U32 (Expected));
         return;
      end if;
      if R_Opt.Return_Val /= Expected then
         Fail (Name & "/" & Tag & " optimized got="
               & Hex_U32 (R_Opt.Return_Val) & " expected=" & Hex_U32 (Expected));
         return;
      end if;
      if R_Orig.Return_Val /= R_Opt.Return_Val then
         Fail (Name & "/" & Tag & " original/optimized differ");
         return;
      end if;

      Record_Case
        (Name & "_orig", Tag, TX_Orig_Offs (Entry_Func), FR_Orig_Offs (Entry_Func),
         A0, A1, A2, A3, Expected);
      Record_Case
        (Name & "_opt", Tag, TX_Opt_Offs (Entry_Func), FR_Opt_Offs (Entry_Func),
         A0, A1, A2, A3, Expected);
      Total_Cases := Total_Cases + 1;
   end Run_Case;

   function Is_Volatile_Item (I : Instruction) return Boolean is
     (I.Is_Volatile or else I.Kind = Op_Barrier);

   procedure Collect_Volatile
     (F : IR_Function; Pos : out Pos_Array; Count : out Natural)
   is
   begin
      Pos := (others => 0);
      Count := 0;
      for B in Block_Id loop
         if B < F.Block_Count then
            for Off in Inst_Count_T loop
               if Off < F.Blocks (B).Inst_Count then
                  if Is_Volatile_Item
                    (F.Insts (F.Blocks (B).First_Inst + Off))
                  then
                     Pos (Count) := F.Blocks (B).First_Inst + Off;
                     Count := Count + 1;
                  end if;
               end if;
            end loop;
         end if;
      end loop;
   end Collect_Volatile;

   function Same_Item (A, B : Instruction) return Boolean is
     (A.Kind = B.Kind
      and then A.Is_Volatile = B.Is_Volatile
      and then A.Dst = B.Dst
      and then A.Src1 = B.Src1
      and then A.Src2 = B.Src2
      and then A.Width = B.Width
      and then A.Barrier = B.Barrier);

   --  Volatile loads, stores and barriers must be present in the same order
   --  with identical operands after optimization.
   procedure Check_Volatile_Preserved
     (Name : String; Orig, Opt : IR_Module; Func : Func_Id)
   is
      PO_Arr, PN_Arr : Pos_Array;
      NO, NN : Natural;
   begin
      Collect_Volatile (Orig.Funcs (Func), PO_Arr, NO);
      Collect_Volatile (Opt.Funcs (Func), PN_Arr, NN);
      if NO /= NN then
         Fail (Name & ": volatile/barrier count" & NO'Image
               & " ->" & NN'Image);
         return;
      end if;
      if NO > 0 then
         for K in Inst_Index range 0 .. NO - 1 loop
            declare
               IO    : constant Instruction := Orig.Funcs (Func).Insts (PO_Arr (K));
               I_Opt : constant Instruction := Opt.Funcs (Func).Insts (PN_Arr (K));
            begin
               if not Same_Item (IO, I_Opt) then
                  Fail (Name & ": volatile item" & K'Image & " changed");
                  return;
               end if;
            end;
         end loop;
      end if;
   end Check_Volatile_Preserved;

   --  ---------------------------------------------------------------------
   --  1. Constant folding: arithmetic, shifts, compares, bitwise ops.
   procedure Test_Fold_Arith is
      M_Orig, M_Opt : IR_Module;
      F     : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 23;
      F.VReg_Types  := (others => Ty_U32);
      F.VReg_Types (10) := Ty_I32;
      F.VReg_Types (11) := Ty_I32;
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Const (0, 7));
      Add_Inst (F, 0, Make_Const (1, 5));
      Add_Inst (F, 0, Make_BinOp (2, Bin_Add, 0, 1));      --  12
      Add_Inst (F, 0, Make_Const (3, 3));
      Add_Inst (F, 0, Make_BinOp (4, Bin_Mul, 2, 3));      --  36
      Add_Inst (F, 0, Make_Const (5, 1));
      Add_Inst (F, 0, Make_BinOp (6, Bin_Shl, 4, 5));      --  72
      Add_Inst (F, 0, Make_Const (7, 2));
      Add_Inst (F, 0, Make_BinOp (8, Bin_Lshr, 6, 7));     --  18
      Add_Inst (F, 0, Make_Const (9, 31));
      Add_Inst (F, 0, Make_Const (10, 16#8000_0000#));
      Add_Inst (F, 0, Make_BinOp (11, Bin_Ashr, 10, 9));   --  FFFFFFFF
      Add_Inst (F, 0, Make_Cast (12, Cast_Bitcast32, 11));
      Add_Inst (F, 0, Make_Const (13, 16#FF#));
      Add_Inst (F, 0, Make_Const (14, 16#0F#));
      Add_Inst (F, 0, Make_BinOp (15, Bin_And, 13, 14));   --  0F
      Add_Inst (F, 0, Make_BinOp (16, Bin_Or, 15, 1));     --  0F
      Add_Inst (F, 0, Make_BinOp (17, Bin_Xor, 16, 0));    --  08
      Add_Inst (F, 0, Make_Const (18, 16#1234#));
      Add_Inst (F, 0, Make_Const (19, 16#ABCD#));
      Add_Inst (F, 0, Make_BinOp (20, Bin_Xor, 18, 19));   --  B9F9
      Add_Inst (F, 0, Make_BinOp (21, Bin_Add, 17, 20));   --  BA01
      Add_Inst (F, 0, Make_BinOp (22, Bin_Add, 21, 12));   --  BA00
      F.Blocks (0).Term := Make_Ret_Val (22);

      M_Orig.Func_Count := 1;
      M_Orig.Funcs (0) := F;

      Optimize_And_Audit
        ("opt_fold_arith", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Folded_Count /= 12 then
         Fail ("opt_fold_arith: folded" & Stats.Folded_Count'Image
               & " expected 12");
      end if;
      if M_Opt.Funcs (0).Blocks (0).Inst_Count /= 1 then
         Fail ("opt_fold_arith: optimized block has"
               & M_Opt.Funcs (0).Blocks (0).Inst_Count'Image
               & " instructions, expected 1");
      elsif M_Opt.Funcs (0).Insts (0).Kind /= Op_Const_U32
        or else M_Opt.Funcs (0).Insts (0).Imm /= 16#BA00#
      then
         Fail ("opt_fold_arith: final constant is not 0x0000BA00");
      end if;

      Run_Case ("opt_fold_arith", "arith_chain", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 16#BA00#);
   end Test_Fold_Arith;

   --  ---------------------------------------------------------------------
   --  2. Folding of all comparison classes and all cast kinds.
   procedure Test_Fold_Cmp_Cast is
      M_Orig, M_Opt : IR_Module;
      F     : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 25;
      F.VReg_Types  := (others => Ty_U32);
      F.VReg_Types (2)  := Ty_Bool;
      F.VReg_Types (3)  := Ty_I32;
      F.VReg_Types (4)  := Ty_I32;
      F.VReg_Types (5)  := Ty_Bool;
      F.VReg_Types (6)  := Ty_U8;
      F.VReg_Types (7)  := Ty_I32;
      F.VReg_Types (8)  := Ty_U8;
      F.VReg_Types (11) := Ty_U16;
      F.VReg_Types (21) := Ty_U8;
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Const (0, 16#FFFF_FFFF#));
      Add_Inst (F, 0, Make_Const (1, 1));
      Add_Inst (F, 0, Make_Cmp (2, Cmp_ULt, 0, 1));        --  0
      Add_Inst (F, 0, Make_Const (3, 16#FFFF_FFFF#));      --  I32 -1
      Add_Inst (F, 0, Make_Const (4, 1));
      Add_Inst (F, 0, Make_Cmp (5, Cmp_SLt, 3, 4));        --  1
      Add_Inst (F, 0, Make_Const (6, 16#80#));             --  U8
      Add_Inst (F, 0, Make_Cast (7, Cast_SExt8, 6));       --  FFFFFF80
      Add_Inst (F, 0, Make_Const (8, 16#F0#));             --  U8
      Add_Inst (F, 0, Make_Cast (9, Cast_ZExt8, 8));       --  F0
      Add_Inst (F, 0, Make_Const (10, 16#1234#));
      Add_Inst (F, 0, Make_Cast (11, Cast_Trunc16, 10));   --  1234
      Add_Inst (F, 0, Make_Cast (12, Cast_ZExt16, 11));    --  1234
      Add_Inst (F, 0, Make_Cast (13, Cast_ZExt8, 2));      --  0
      Add_Inst (F, 0, Make_Cast (14, Cast_ZExt8, 5));      --  1
      Add_Inst (F, 0, Make_Const (15, 1));
      Add_Inst (F, 0, Make_BinOp (16, Bin_Shl, 14, 15));   --  2
      Add_Inst (F, 0, Make_BinOp (17, Bin_Or, 13, 16));    --  2
      Add_Inst (F, 0, Make_Cast (18, Cast_Bitcast32, 7));  --  FFFFFF80
      Add_Inst (F, 0, Make_BinOp (19, Bin_Add, 18, 12));   --  000011B4
      Add_Inst (F, 0, Make_Const (20, 16#ABCD#));
      Add_Inst (F, 0, Make_Cast (21, Cast_Trunc8, 20));    --  CD
      Add_Inst (F, 0, Make_Cast (22, Cast_ZExt8, 21));     --  CD
      Add_Inst (F, 0, Make_BinOp (23, Bin_Add, 22, 17));   --  CF
      Add_Inst (F, 0, Make_BinOp (24, Bin_Add, 19, 23));   --  1283
      F.Blocks (0).Term := Make_Ret_Val (24);

      M_Orig.Func_Count := 1;
      M_Orig.Funcs (0) := F;

      Optimize_And_Audit
        ("opt_fold_cmp", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Folded_Count /= 16 then
         Fail ("opt_fold_cmp: folded" & Stats.Folded_Count'Image
               & " expected 16");
      end if;
      if M_Opt.Funcs (0).Blocks (0).Inst_Count /= 1 then
         Fail ("opt_fold_cmp: optimized block has"
               & M_Opt.Funcs (0).Blocks (0).Inst_Count'Image
               & " instructions, expected 1");
      elsif M_Opt.Funcs (0).Insts (0).Kind /= Op_Const_U32
        or else M_Opt.Funcs (0).Insts (0).Imm /= 16#1283#
      then
         Fail ("opt_fold_cmp: final constant is not 0x00001283");
      end if;

      Run_Case ("opt_fold_cmp", "cmp_cast_chain", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 16#1283#);
   end Test_Fold_Cmp_Cast;

   --  ---------------------------------------------------------------------
   --  3. Copy chains are propagated and the now-dead copies disappear.
   procedure Test_Copy_Chain is
      M_Orig, M_Opt : IR_Module;
      F     : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      F.Param_Count := 2;
      F.Param_Types := (0 => Ty_U32, 1 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 7;
      F.VReg_Types  := (others => Ty_U32);
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Copy (2, 0));
      Add_Inst (F, 0, Make_Copy (3, 2));
      Add_Inst (F, 0, Make_Copy (4, 3));
      Add_Inst (F, 0, Make_Copy (5, 1));
      Add_Inst (F, 0, Make_BinOp (6, Bin_Add, 4, 5));
      F.Blocks (0).Term := Make_Ret_Val (6);

      M_Orig.Func_Count := 1;
      M_Orig.Funcs (0) := F;

      Optimize_And_Audit
        ("opt_copy_chain", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Propagated_Count /= 4 then
         Fail ("opt_copy_chain: propagated" & Stats.Propagated_Count'Image
               & " expected 4");
      end if;
      if Stats.Removed_Count /= 4 then
         Fail ("opt_copy_chain: removed" & Stats.Removed_Count'Image
               & " expected 4");
      end if;
      if M_Opt.Funcs (0).Blocks (0).Inst_Count /= 1 then
         Fail ("opt_copy_chain: optimized block has"
               & M_Opt.Funcs (0).Blocks (0).Inst_Count'Image
               & " instructions, expected 1");
      elsif M_Opt.Funcs (0).Insts (0).Kind /= Op_BinOp
        or else M_Opt.Funcs (0).Insts (0).Src1 /= 0
        or else M_Opt.Funcs (0).Insts (0).Src2 /= 1
      then
         Fail ("opt_copy_chain: add operands were not propagated to a, b");
      end if;

      Run_Case ("opt_copy_chain", "sum_3_4", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 3, 4, 0, 0, 7);
      Run_Case ("opt_copy_chain", "sum_wrap", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16#FFFF_FFFF#, 1, 0, 0, 0);
      Run_Case ("opt_copy_chain", "sum_min", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16#8000_0000#, 16#8000_0000#, 0, 0, 0);
   end Test_Copy_Chain;

   --  ---------------------------------------------------------------------
   --  4. Dead pure definitions of every removable opcode are eliminated.
   procedure Test_Dead_Pure is
      M_Orig, M_Opt : IR_Module;
      F, Callee : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      M_Orig.Global_Count := 1;
      M_Orig.Globals (0) :=
        (Section     => Sec_Data,
         Addr        => 16#0002_0100#,
         Size_Bytes  => 16,
         Align_Bytes => 4,
         others      => <>);

      F.Param_Count := 2;
      F.Param_Types := (0 => Ty_Addr32, 1 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 10;
      F.VReg_Types  := (others => Ty_U32);
      F.VReg_Types (0) := Ty_Addr32;
      F.VReg_Types (6) := Ty_Addr32;
      F.VReg_Types (7) := Ty_Addr32;
      F.VReg_Types (8) := Ty_Addr32;
      F.Slot_Count := 1;
      F.Slots (0) := (Size_Bytes => 4, Align_Bytes => 4);
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Const (2, 111));
      Add_Inst (F, 0, Make_Const (3, 222));
      Add_Inst (F, 0, Make_BinOp (4, Bin_Add, 2, 3));
      --  Impure call with an unused result must survive DCE.
      Add_Inst (F, 0, Make_Call (True, 5, 1, 1, (0 => 2, others => 0)));
      Add_Inst (F, 0, Make_Frame_Addr (6, 0));
      Add_Inst (F, 0, Make_Global_Addr (7, 0));
      Add_Inst (F, 0, Make_Ptr_Add (8, 0, 1));
      Add_Inst (F, 0, Make_Const (9, 42));
      F.Blocks (0).Term := Make_Ret_Val (9);

      --  Function 1: callee(v : U32) -> U32 = v + 1.
      Callee := (others => <>);
      Callee.Param_Count := 1;
      Callee.Param_Types := (0 => Ty_U32, others => Ty_U32);
      Callee.Has_Return  := True;
      Callee.Return_Type := Ty_U32;
      Callee.VReg_Count  := 3;
      Callee.VReg_Types  := (others => Ty_U32);
      Callee.Block_Count := 1;
      Add_Inst (Callee, 0, Make_Const (2, 1));
      Add_Inst (Callee, 0, Make_BinOp (1, Bin_Add, 0, 2));
      Callee.Blocks (0).Term := Make_Ret_Val (1);

      M_Orig.Func_Count := 2;
      M_Orig.Funcs (0) := F;
      M_Orig.Funcs (1) := Callee;

      Optimize_And_Audit
        ("opt_dead_pure", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Removed_Count /= 5 then
         Fail ("opt_dead_pure: removed" & Stats.Removed_Count'Image
               & " expected 5");
      end if;
      if M_Opt.Funcs (0).Blocks (0).Inst_Count /= 3 then
         Fail ("opt_dead_pure: optimized block has"
               & M_Opt.Funcs (0).Blocks (0).Inst_Count'Image
               & " instructions, expected 3");
      elsif M_Opt.Funcs (0).Insts (1).Kind /= Op_Call then
         Fail ("opt_dead_pure: dead-result call was eliminated");
      end if;
      if Count_Kind (M_Opt.Funcs (0), Op_Call) /= 1 then
         Fail ("opt_dead_pure: expected exactly one preserved call");
      end if;

      Run_Case ("opt_dead_pure", "dead_ignored", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16#0002_0000#, 16#0002_0010#, 0, 0, 42);
      Run_Case ("opt_dead_pure", "dead_zero_args", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 42);
   end Test_Dead_Pure;

   --  ---------------------------------------------------------------------
   --  5. Negative test: volatile MMIO loads/stores and barriers survive
   --     untouched and in order, while a non-volatile dead constant is gone.
   procedure Test_Volatile is
      M_Orig, M_Opt : IR_Module;
      F     : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      M_Orig.Global_Count := 1;
      M_Orig.Globals (0) :=
        (Section     => Sec_Data,
         Addr        => 16#0002_0100#,
         Size_Bytes  => 16,
         Align_Bytes => 4,
         Is_Volatile => True,
         others      => <>);

      F.Param_Count := 1;
      F.Param_Types := (0 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 8;
      F.VReg_Types  := (others => Ty_U32);
      F.VReg_Types (1) := Ty_Addr32;
      F.VReg_Types (4) := Ty_Addr32;
      F.VReg_Types (3) := Ty_U16;
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Const (2, 16#1234_5678#));
      Add_Inst (F, 0, Make_Global_Addr (1, 0));
      Add_Inst (F, 0, Make_Store (Width_32, 1, 2, Is_Volatile => True));
      Add_Inst (F, 0, Make_Barrier (Barrier_MMIO));
      Add_Inst (F, 0, Make_Const (3, 16#BEEF#));
      Add_Inst (F, 0, Make_Global_Addr (4, 0, 2));
      Add_Inst (F, 0, Make_Store (Width_16, 4, 3, Is_Volatile => True));
      Add_Inst (F, 0, Make_Load (5, Width_32, 1, Is_Volatile => True));
      Add_Inst (F, 0, Make_Load (6, Width_32, 1, Is_Volatile => True));
      Add_Inst (F, 0, Make_Const (7, 999));
      F.Blocks (0).Term := Make_Ret_Val (6);

      M_Orig.Func_Count := 1;
      M_Orig.Funcs (0) := F;

      Optimize_And_Audit
        ("opt_volatile", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Removed_Count /= 1 then
         Fail ("opt_volatile: removed" & Stats.Removed_Count'Image
               & " expected 1 (the dead non-volatile constant)");
      end if;
      if M_Opt.Funcs (0).Blocks (0).Inst_Count /= 9 then
         Fail ("opt_volatile: optimized block has"
               & M_Opt.Funcs (0).Blocks (0).Inst_Count'Image
               & " instructions, expected 9");
      end if;
      Check_Volatile_Preserved ("opt_volatile", M_Orig, M_Opt, 0);

      Run_Case ("opt_volatile", "mmio_build", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 16#1234_BEEF#);
      Run_Case ("opt_volatile", "mmio_arg", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16#1234#, 0, 0, 0, 16#1234_BEEF#);
   end Test_Volatile;

   --  ---------------------------------------------------------------------
   --  6. Division safety: zero divisors and I32'First / -1 stay unfolded,
   --     while safe constant divisions fold.
   procedure Test_Div_Safe is
      M_Orig, M_Opt : IR_Module;
      F     : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;

      procedure Build_Fold_Func
        (G : out IR_Function; Op : BinOp_Kind; L, R : U32; T : IR_Type)
      is
      begin
         G := (others => <>);
         G.Has_Return  := True;
         G.Return_Type := T;
         G.VReg_Count  := 3;
         G.VReg_Types  := (others => T);
         G.Block_Count := 1;
         Add_Inst (G, 0, Make_Const (0, L));
         Add_Inst (G, 0, Make_Const (1, R));
         Add_Inst (G, 0, Make_BinOp (2, Op, 0, 1));
         G.Blocks (0).Term := Make_Ret_Val (2);
      end Build_Fold_Func;
   begin
      --  Function 0: runtime division of two parameters (never folded).
      F := (others => <>);
      F.Param_Count := 2;
      F.Param_Types := (0 => Ty_U32, 1 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 3;
      F.VReg_Types  := (others => Ty_U32);
      F.Block_Count := 1;
      Add_Inst (F, 0, Make_BinOp (2, Bin_UDiv, 0, 1));
      F.Blocks (0).Term := Make_Ret_Val (2);

      M_Orig.Func_Count := 8;
      M_Orig.Funcs (0) := F;

      --  Function 1: UDiv by a literal zero must be preserved.
      Build_Fold_Func (F, Bin_UDiv, 10, 0, Ty_U32);
      M_Orig.Funcs (1) := F;

      --  Functions 2..5: safe constant divisions fold.
      Build_Fold_Func (F, Bin_UDiv, 100, 7, Ty_U32);
      M_Orig.Funcs (2) := F;
      Build_Fold_Func (F, Bin_URem, 100, 7, Ty_U32);
      M_Orig.Funcs (3) := F;
      Build_Fold_Func (F, Bin_SDiv, 16#FFFF_FF9C#, 7, Ty_I32);
      M_Orig.Funcs (4) := F;
      Build_Fold_Func (F, Bin_SRem, 16#FFFF_FF9C#, 7, Ty_I32);
      M_Orig.Funcs (5) := F;

      --  Functions 6..7: signed overflow case must be preserved.
      Build_Fold_Func (F, Bin_SDiv, 16#8000_0000#, 16#FFFF_FFFF#, Ty_I32);
      M_Orig.Funcs (6) := F;
      Build_Fold_Func (F, Bin_SRem, 16#8000_0000#, 16#FFFF_FFFF#, Ty_I32);
      M_Orig.Funcs (7) := F;

      Optimize_And_Audit
        ("opt_div_safe", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Folded_Count /= 4 then
         Fail ("opt_div_safe: folded" & Stats.Folded_Count'Image
               & " expected 4");
      end if;
      if Stats.Removed_Count /= 8 then
         Fail ("opt_div_safe: removed" & Stats.Removed_Count'Image
               & " expected 8");
      end if;
      if Count_Bin (M_Opt.Funcs (1), Bin_UDiv) /= 1 then
         Fail ("opt_div_safe: UDiv by constant zero was not preserved");
      end if;
      if Count_Bin (M_Opt.Funcs (6), Bin_SDiv) /= 1 then
         Fail ("opt_div_safe: I32'First / -1 was folded");
      end if;
      if Count_Bin (M_Opt.Funcs (7), Bin_SRem) /= 1 then
         Fail ("opt_div_safe: I32'First rem -1 was folded");
      end if;
      for Fi in Func_Id range 2 .. 5 loop
         if M_Opt.Funcs (Fi).Blocks (0).Inst_Count /= 1
           or else M_Opt.Funcs (Fi).Insts (0).Kind /= Op_Const_U32
         then
            Fail ("opt_div_safe: function" & Fi'Image & " was not folded");
         end if;
      end loop;
      if M_Opt.Funcs (2).Insts (0).Imm /= 14
        or else M_Opt.Funcs (3).Insts (0).Imm /= 2
        or else M_Opt.Funcs (4).Insts (0).Imm /= 16#FFFF_FFF2#
        or else M_Opt.Funcs (5).Insts (0).Imm /= 16#FFFF_FFFE#
      then
         Fail ("opt_div_safe: folded constants disagree with the interpreter");
      end if;

      Run_Case ("opt_div_safe", "udiv_100_7", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 100, 7, 0, 0, 14);
      Run_Case ("opt_div_safe", "udiv_max_16", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16#FFFF_FFFF#, 16, 0, 0, 16#0FFF_FFFF#);
      Run_Case ("opt_div_safe", "udiv_1000_17", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 1000, 17, 0, 0, 58);
      Run_Case ("opt_div_safe", "fold_udiv", M_Orig, M_Opt, 2,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 14);
      Run_Case ("opt_div_safe", "fold_urem", M_Orig, M_Opt, 3,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 2);
      Run_Case ("opt_div_safe", "fold_sdiv", M_Orig, M_Opt, 4,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 16#FFFF_FFF2#);
      Run_Case ("opt_div_safe", "fold_srem", M_Orig, M_Opt, 5,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 16#FFFF_FFFE#);
   end Test_Div_Safe;

   --  ---------------------------------------------------------------------
   --  7. Value facts die on re-definition and at block boundaries: a stale
   --     copy or constant must never reach a later use or another block.
   procedure Test_Fact_Kill is
      M_Orig, M_Opt : IR_Module;
      F0, F1 : IR_Function;
      Stats  : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      --  Function 0: v1 aliases v0, then v0 is re-defined. The alias must die,
      --  otherwise add(v1, v0) would become add(v0, v0) and return 18 not 16.
      --  v3 is re-defined twice; each add(v3, 1) must use the current value.
      F0 := (others => <>);
      F0.Has_Return  := True;
      F0.Return_Type := Ty_U32;
      F0.VReg_Count  := 9;
      F0.VReg_Types  := (others => Ty_U32);
      F0.Block_Count := 1;

      Add_Inst (F0, 0, Make_Const (0, 7));
      Add_Inst (F0, 0, Make_Copy (1, 0));
      Add_Inst (F0, 0, Make_Const (0, 9));
      Add_Inst (F0, 0, Make_BinOp (2, Bin_Add, 1, 0));    --  7 + 9 = 16
      Add_Inst (F0, 0, Make_Const (3, 100));
      Add_Inst (F0, 0, Make_Const (6, 1));
      Add_Inst (F0, 0, Make_BinOp (4, Bin_Add, 3, 6));    --  101
      Add_Inst (F0, 0, Make_Const (3, 200));
      Add_Inst (F0, 0, Make_BinOp (5, Bin_Add, 3, 6));    --  201
      Add_Inst (F0, 0, Make_BinOp (7, Bin_Add, 2, 4));    --  117
      Add_Inst (F0, 0, Make_BinOp (8, Bin_Add, 7, 5));    --  318
      F0.Blocks (0).Term := Make_Ret_Val (8);

      --  Function 1: BB0 defines v2=5 on one path, BB2 defines v2=9 on the
      --  other, both merge at BB3. Neither constant may leak into BB3.
      F1 := (others => <>);
      F1.Param_Count := 1;
      F1.Param_Types := (0 => Ty_U32, others => Ty_U32);
      F1.Has_Return  := True;
      F1.Return_Type := Ty_U32;
      F1.VReg_Count  := 6;
      F1.VReg_Types  := (others => Ty_U32);
      F1.VReg_Types (3) := Ty_Bool;
      F1.Block_Count := 4;

      Add_Inst (F1, 0, Make_Const (1, 0));
      Add_Inst (F1, 0, Make_Const (2, 5));
      Add_Inst (F1, 0, Make_Cmp (3, Cmp_UGt, 0, 1));
      F1.Blocks (0).Term := Make_Branch (3, 1, 2);

      F1.Blocks (1).First_Inst := F1.Inst_Count;
      F1.Blocks (1).Term := Make_Jump (3);

      Add_Inst (F1, 2, Make_Const (2, 9));
      F1.Blocks (2).Term := Make_Jump (3);

      Add_Inst (F1, 3, Make_Const (4, 1));
      Add_Inst (F1, 3, Make_BinOp (5, Bin_Add, 2, 4));
      F1.Blocks (3).Term := Make_Ret_Val (5);

      M_Orig.Func_Count := 2;
      M_Orig.Funcs (0) := F0;
      M_Orig.Funcs (1) := F1;

      Optimize_And_Audit
        ("opt_fact_kill", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Folded_Count /= 2 then
         Fail ("opt_fact_kill: folded" & Stats.Folded_Count'Image
               & " expected 2 (one add per v3 definition)");
      end if;
      if Stats.Propagated_Count /= 0 then
         Fail ("opt_fact_kill: propagated" & Stats.Propagated_Count'Image
               & " expected 0 (stale alias must not propagate)");
      end if;
      if Stats.Removed_Count /= 3 then
         Fail ("opt_fact_kill: removed" & Stats.Removed_Count'Image
               & " expected 3");
      end if;
      if M_Opt.Funcs (0).Blocks (0).Inst_Count /= 8 then
         Fail ("opt_fact_kill: function 0 has"
               & M_Opt.Funcs (0).Blocks (0).Inst_Count'Image
               & " instructions, expected 8");
      elsif M_Opt.Funcs (0).Insts (3).Kind /= Op_BinOp
        or else M_Opt.Funcs (0).Insts (3).Src1 /= 1
      then
         Fail ("opt_fact_kill: stale copy v1->v0 was propagated");
      elsif M_Opt.Funcs (0).Insts (4).Imm /= 101
        or else M_Opt.Funcs (0).Insts (5).Imm /= 201
      then
         Fail ("opt_fact_kill: re-defined constant fact was not refreshed");
      end if;
      if M_Opt.Funcs (1).Insts (5).Kind /= Op_BinOp then
         Fail ("opt_fact_kill: a block-local constant leaked across blocks");
      end if;

      Run_Case ("opt_fact_kill", "redef_chain", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 318);
      Run_Case ("opt_fact_kill", "merge_pos", M_Orig, M_Opt, 1,
                TXO, FRO, TXN, FRN, 1, 0, 0, 0, 6);
      Run_Case ("opt_fact_kill", "merge_zero", M_Orig, M_Opt, 1,
                TXO, FRO, TXN, FRN, 0, 0, 0, 0, 10);
   end Test_Fact_Kill;

   --  ---------------------------------------------------------------------
   --  8. Boot_Regions-style branch/merge control flow with block-local facts.
   procedure Test_Boot_Regions is
      M_Orig, M_Opt : IR_Module;
      F     : IR_Function;
      Stats : Opt_Stats;
      TXO, TXN : TX_CG.Func_Offset_Array;
      FRO, FRN : FR_CG.Func_Offset_Array;
   begin
      F.Param_Count := 4;
      F.Param_Types := (0 => Ty_U32, 1 => Ty_U32, 2 => Ty_U32, 3 => Ty_U32,
                        others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_Bool;
      F.VReg_Count  := 15;
      F.VReg_Types  := (others => Ty_U32);
      F.VReg_Types (8) := Ty_Bool;
      F.VReg_Types (9) := Ty_Bool;
      F.Block_Count := 5;

      --  BB0: Image_Size > 0; a dead constant is planted here.
      Add_Inst (F, 0, Make_Const (4, 0));
      Add_Inst (F, 0, Make_Const (10, 99));
      Add_Inst (F, 0, Make_Cmp (8, Cmp_UGt, 3, 4));
      F.Blocks (0).Term := Make_Branch (8, 1, 4);

      --  BB1: Region_First <= Image_First through a copy chain.
      Add_Inst (F, 1, Make_Copy (11, 2));
      Add_Inst (F, 1, Make_Copy (12, 11));
      Add_Inst (F, 1, Make_Cmp (8, Cmp_ULe, 0, 12));
      F.Blocks (1).Term := Make_Branch (8, 2, 4);

      --  BB2: Image_First <= Region_Last.
      Add_Inst (F, 2, Make_Cmp (8, Cmp_ULe, 2, 1));
      F.Blocks (2).Term := Make_Branch (8, 3, 4);

      --  BB3: Image_Size - 1 <= Region_Last - Image_First; a dead folded
      --  multiply is planted here.
      Add_Inst (F, 3, Make_Const (5, 1));
      Add_Inst (F, 3, Make_BinOp (6, Bin_Sub, 3, 5));
      Add_Inst (F, 3, Make_BinOp (7, Bin_Sub, 1, 2));
      Add_Inst (F, 3, Make_Cmp (8, Cmp_ULe, 6, 7));
      Add_Inst (F, 3, Make_Const (13, 2));
      Add_Inst (F, 3, Make_BinOp (14, Bin_Mul, 5, 13));
      F.Blocks (3).Term := Make_Ret_Val (8);

      --  BB4: return False.
      Add_Inst (F, 4, Make_Const (9, 0));
      F.Blocks (4).Term := Make_Ret_Val (9);

      M_Orig.Func_Count := 1;
      M_Orig.Funcs (0) := F;

      Optimize_And_Audit
        ("opt_boot_regions", M_Orig, M_Opt, Stats, TXO, FRO, TXN, FRN);

      if Stats.Insts_After /= 9 then
         Fail ("opt_boot_regions: Insts_After" & Stats.Insts_After'Image
               & " expected 9");
      end if;
      if Stats.Folded_Count /= 1 then
         Fail ("opt_boot_regions: folded" & Stats.Folded_Count'Image
               & " expected 1");
      end if;
      if Stats.Propagated_Count /= 2 then
         Fail ("opt_boot_regions: propagated" & Stats.Propagated_Count'Image
               & " expected 2");
      end if;
      if Stats.Removed_Count /= 5 then
         Fail ("opt_boot_regions: removed" & Stats.Removed_Count'Image
               & " expected 5");
      end if;

      Run_Case ("opt_boot_regions", "exact_fit", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16, 31, 16, 16, 1);
      Run_Case ("opt_boot_regions", "overflow_hi", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16, 31, 31, 2, 0);
      Run_Case ("opt_boot_regions", "zero_size", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16, 31, 16, 0, 0);
      Run_Case ("opt_boot_regions", "top_1byte", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 16#FFFF_FFFF#, 16#FFFF_FFFF#, 1, 1);
      Run_Case ("opt_boot_regions", "wrap_32bit", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 0, 16#FFFF_FFFF#, 16#FFFF_FFFF#, 2, 0);
      Run_Case ("opt_boot_regions", "below_lo", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16, 31, 15, 4, 0);
      Run_Case ("opt_boot_regions", "above_hi", M_Orig, M_Opt, 0,
                TXO, FRO, TXN, FRN, 16, 31, 32, 1, 0);
   end Test_Boot_Regions;

begin
   if Emit_Mode then
      Ada.Text_IO.Create (Cases_File, Ada.Text_IO.Out_File,
                          Emit_Dir & "/cases.tsv");
      Ada.Text_IO.Create (Stats_File, Ada.Text_IO.Out_File,
                          Emit_Dir & "/opt_stats.tsv");
   end if;

   Test_Fold_Arith;
   Test_Fold_Cmp_Cast;
   Test_Copy_Chain;
   Test_Dead_Pure;
   Test_Volatile;
   Test_Div_Safe;
   Test_Fact_Kill;
   Test_Boot_Regions;

   if Emit_Mode then
      Ada.Text_IO.Close (Cases_File);
      Ada.Text_IO.Close (Stats_File);
   end if;

   if Failed then
      Ada.Text_IO.Put_Line ("OPTIMIZER SELF-TEST FAILED");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   else
      Ada.Text_IO.Put_Line
        ("Optimizer self-test passed: " & Total_Cases'Image
         & " interpreter cases, IR" & Total_Insts_Before'Image & " ->"
         & Total_Insts_After'Image
         & ", TX" & Total_TX_Orig'Image & "B ->" & Total_TX_Opt'Image
         & "B, FR" & Total_FR_Orig'Image & "B ->" & Total_FR_Opt'Image & "B");
   end if;
   end Run_Main;

   task Worker with Storage_Size => 32 * 1024 * 1024;

   task body Worker is
   begin
      Run_Main;
   exception
      when E : others =>
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "rujitsu_opt_selftest error: " & Ada.Exceptions.Exception_Information (E));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end Worker;
begin
   null;
end Rujitsu_Opt_Selftest;
