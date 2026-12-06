with Rujitsu_Types; use Rujitsu_Types;

package body Rujitsu_IR_Opt with SPARK_Mode is

   type Bool_Array is array (VReg_Id) of Boolean;
   type Val_Array  is array (VReg_Id) of U32;
   type VReg_Array is array (VReg_Id) of VReg_Id;

   --  Per-basic-block value facts. Reset at every block boundary: no constant
   --  or copy fact ever crosses a block edge.
   type Block_Facts is record
      Const_Known : Bool_Array  := (others => False);
      Const_Val   : Val_Array   := (others => 0);
      Copy_Known  : Bool_Array  := (others => False);
      Copy_Orig   : VReg_Array  := (others => 0);
   end record;

   procedure Bump (X : in out Natural) is
   begin
      if X < Natural'Last then
         X := X + 1;
      end if;
   end Bump;

   procedure Add_Sat (X : in out Natural; Amount : Natural) is
   begin
      if Amount > Natural'Last - X then
         X := Natural'Last;
      else
         X := X + Amount;
      end if;
   end Add_Sat;

   --  Invalidate every fact attached to a re-defined VReg. Copy aliases are
   --  always recorded against a root VReg, so one level of dependants is
   --  enough: when the root changes, all aliases that name it die too.
   procedure Kill (Facts : in out Block_Facts; V : VReg_Id) is
   begin
      Facts.Const_Known (V) := False;
      Facts.Copy_Known (V)  := False;
      for K in VReg_Id loop
         if Facts.Copy_Known (K) and then Facts.Copy_Orig (K) = V then
            Facts.Copy_Known (K) := False;
            Facts.Const_Known (K) := False;
         end if;
      end loop;
   end Kill;

   --  Replace an operand by its block-local copy origin. Facts are only ever
   --  attached to roots, so a single step reaches the canonical VReg.
   procedure Rewrite
     (Facts : Block_Facts;
      V     : in out VReg_Id;
      Count : in out Natural)
   is
   begin
      if Facts.Copy_Known (V) then
         V := Facts.Copy_Orig (V);
         Bump (Count);
      end if;
   end Rewrite;

   --  Bit-exact 32-bit signed helpers mirroring Rujitsu_IR_Interp.
   function To_I32 (V : U32) return I32 is
     (if V >= 16#8000_0000#
      then I32'First + I32 (V - 16#8000_0000#)
      else I32 (V));

   function To_U32 (V : I32) return U32 is
     (if V < 0
      then 16#8000_0000# + U32 (V - I32'First)
      else U32 (V));

   function Eval_Cmp (Pred : Cmp_Pred; L, R : U32) return U32 is
      Res : Boolean;
   begin
      case Pred is
         when Cmp_Eq  => Res := (L = R);
         when Cmp_Ne  => Res := (L /= R);
         when Cmp_ULt => Res := (L < R);
         when Cmp_ULe => Res := (L <= R);
         when Cmp_UGt => Res := (L > R);
         when Cmp_UGe => Res := (L >= R);
         when Cmp_SLt => Res := (To_I32 (L) < To_I32 (R));
         when Cmp_SLe => Res := (To_I32 (L) <= To_I32 (R));
         when Cmp_SGt => Res := (To_I32 (L) > To_I32 (R));
         when Cmp_SGe => Res := (To_I32 (L) >= To_I32 (R));
      end case;
      return (if Res then 1 else 0);
   end Eval_Cmp;

   function Eval_Cast (Kind : Cast_Kind; V : U32) return U32 is
   begin
      case Kind is
         when Cast_ZExt8 | Cast_Trunc8   => return V and 16#FF#;
         when Cast_ZExt16 | Cast_Trunc16 => return V and 16#FFFF#;
         when Cast_SExt8 =>
            declare
               B : constant U32 := V and 16#FF#;
            begin
               return (if B >= 16#80# then B or 16#FFFF_FF00# else B);
            end;
         when Cast_SExt16 =>
            declare
               H : constant U32 := V and 16#FFFF#;
            begin
               return (if H >= 16#8000# then H or 16#FFFF_0000# else H);
            end;
         when Cast_Bitcast32 =>
            return V;
      end case;
   end Eval_Cast;

   type Fold_Result is record
      OK  : Boolean := False;
      Val : U32     := 0;
   end record;

   --  Fold one pure binary operation. OK = False means "leave the instruction
   --  alone": divide-by-zero and the I32'First / -1 signed overflow case are
   --  never folded.
   function Try_Fold_BinOp
     (Op : BinOp_Kind; L, R : U32) return Fold_Result
   is
      Sh : constant Natural := Natural (R and 31);
   begin
      case Op is
         when Bin_Add  => return (True, L + R);
         when Bin_Sub  => return (True, L - R);
         when Bin_Mul  => return (True, L * R);
         when Bin_And  => return (True, L and R);
         when Bin_Or   => return (True, L or R);
         when Bin_Xor  => return (True, L xor R);
         when Bin_Shl  => return (True, Shift_Left (L, Sh));
         when Bin_Lshr => return (True, Shift_Right (L, Sh));
         when Bin_Ashr =>
            declare
               Logical : constant U32 := Shift_Right (L, Sh);
               Fill    : constant U32 :=
                 (if L >= 16#8000_0000#
                  then not Shift_Right (16#FFFF_FFFF#, Sh)
                  else 0);
            begin
               return (True, Logical or Fill);
            end;
         when Bin_UDiv =>
            if R = 0 then
               return (False, 0);
            end if;
            return (True, L / R);
         when Bin_URem =>
            if R = 0 then
               return (False, 0);
            end if;
            return (True, L mod R);
         when Bin_SDiv =>
            declare
               LI : constant I32 := To_I32 (L);
               RI : constant I32 := To_I32 (R);
            begin
               if RI = 0 then
                  return (False, 0);
               end if;
               if LI = I32'First and then RI = -1 then
                  return (False, 0);
               end if;
               return (True, To_U32 (LI / RI));
            end;
         when Bin_SRem =>
            declare
               LI : constant I32 := To_I32 (L);
               RI : constant I32 := To_I32 (R);
            begin
               if RI = 0 then
                  return (False, 0);
               end if;
               if LI = I32'First and then RI = -1 then
                  return (False, 0);
               end if;
               return (True, To_U32 (LI rem RI));
            end;
      end case;
   end Try_Fold_BinOp;

   --  Optimize one function on a private copy; M is only updated at the end.
   --  Src is an unmodified snapshot so every validity/bounds fact stays
   --  available while the copy is rewritten.
   procedure Optimize_Function
     (Src   : IR_Module;
      Fi    : Func_Id;
      M     : in out IR_Module;
      Stats : in out Opt_Stats)
   is
      F       : IR_Function := Src.Funcs (Fi);
      Facts   : Block_Facts;
      Used    : Bool_Array := (others => False);
      Layout_OK : Boolean := True;
      Prev_End  : Inst_Count_T := 0;
      Before_Total : Natural := 0;
      After_Total  : Natural := 0;
   begin
      pragma Assert (Is_Valid_Function (Src, Src.Funcs (Fi)));

      --  Layout guard: compaction shifts instructions inside their own block
      --  range. That is safe only when block ranges are ordered and disjoint.
      for B in Block_Id loop
         if B < F.Block_Count then
            declare
               First : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).First_Inst;
               Count : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).Inst_Count;
            begin
               pragma Assert (First + Count <= Src.Funcs (Fi).Inst_Count);
               Add_Sat (Before_Total, Count);
               if B > 0 and then First < Prev_End then
                  Layout_OK := False;
               end if;
               Prev_End := First + Count;
            end;
         end if;
      end loop;

      if not Layout_OK then
         Add_Sat (Stats.Insts_Before, Before_Total);
         Add_Sat (Stats.Insts_After, Before_Total);
         return;
      end if;

      --  Pass 1: block-local constant folding and copy propagation.
      for B in Block_Id loop
         if B < F.Block_Count then
            declare
               First : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).First_Inst;
               Count : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).Inst_Count;
               pragma Assert (First + Count <= Src.Funcs (Fi).Inst_Count);
            begin
               Facts := (others => <>);
               for Off in Inst_Count_T loop
                  pragma Loop_Invariant
                    (First + Count <= Src.Funcs (Fi).Inst_Count);
                  if Off < Count then
                     declare
                        I : Instruction := F.Insts (First + Off);
                     begin
                        --  Volatile instructions are opaque: no operand is
                        --  rewritten, no value is folded, nothing is removed.
                        if not I.Is_Volatile then
                           case I.Kind is
                              when Op_Copy =>
                                 Rewrite (Facts, I.Src1, Stats.Propagated_Count);
                              when Op_BinOp | Op_Cmp | Op_Ptr_Add =>
                                 Rewrite (Facts, I.Src1, Stats.Propagated_Count);
                                 Rewrite (Facts, I.Src2, Stats.Propagated_Count);
                              when Op_Cast | Op_Load | Op_Sys_Write =>
                                 Rewrite (Facts, I.Src1, Stats.Propagated_Count);
                              when Op_Store =>
                                 Rewrite (Facts, I.Src1, Stats.Propagated_Count);
                                 Rewrite (Facts, I.Src2, Stats.Propagated_Count);
                              when Op_Call =>
                                 for K in Param_Index loop
                                    if K < I.Arg_Count then
                                       Rewrite (Facts, I.Args (K), Stats.Propagated_Count);
                                    end if;
                                 end loop;
                              when others =>
                                 null;
                           end case;

                           case I.Kind is
                              when Op_BinOp =>
                                 if Facts.Const_Known (I.Src1)
                                   and then Facts.Const_Known (I.Src2)
                                 then
                                    declare
                                       Fold : constant Fold_Result :=
                                         Try_Fold_BinOp
                                           (I.Bin,
                                            Facts.Const_Val (I.Src1),
                                            Facts.Const_Val (I.Src2));
                                    begin
                                       if Fold.OK then
                                          I := Make_Const (I.Dst, Fold.Val);
                                          Bump (Stats.Folded_Count);
                                       end if;
                                    end;
                                 end if;
                              when Op_Cmp =>
                                 if Facts.Const_Known (I.Src1)
                                   and then Facts.Const_Known (I.Src2)
                                 then
                                    I := Make_Const
                                      (I.Dst,
                                       Eval_Cmp
                                         (I.Pred,
                                          Facts.Const_Val (I.Src1),
                                          Facts.Const_Val (I.Src2)));
                                    Bump (Stats.Folded_Count);
                                 end if;
                              when Op_Cast =>
                                 if Facts.Const_Known (I.Src1) then
                                    I := Make_Const
                                      (I.Dst,
                                       Eval_Cast
                                         (I.Cast, Facts.Const_Val (I.Src1)));
                                    Bump (Stats.Folded_Count);
                                 end if;
                              when others =>
                                 null;
                           end case;
                        end if;

                        --  A definition always invalidates facts for its Dst
                        --  and every alias rooted at it, then records the new
                        --  constant / copy fact when one is known.
                        if I.Has_Dst then
                           Kill (Facts, I.Dst);
                           if not I.Is_Volatile then
                              if I.Kind = Op_Const_U32 then
                                 Facts.Const_Known (I.Dst) := True;
                                 Facts.Const_Val (I.Dst) := I.Imm;
                              elsif I.Kind = Op_Copy
                                and then I.Src1 /= I.Dst
                              then
                                 Facts.Copy_Known (I.Dst) := True;
                                 Facts.Copy_Orig (I.Dst) := I.Src1;
                                 if Facts.Const_Known (I.Src1) then
                                    Facts.Const_Known (I.Dst) := True;
                                    Facts.Const_Val (I.Dst) := Facts.Const_Val (I.Src1);
                                 end if;
                              end if;
                           end if;
                        end if;

                        F.Insts (First + Off) := I;
                     end;
                  end if;
               end loop;

               --  Propagate the block's final facts into its terminator.
               declare
                  Term : Terminator := F.Blocks (B).Term;
               begin
                  if Term.Kind = Term_Branch then
                     Rewrite (Facts, Term.Cond, Stats.Propagated_Count);
                  elsif Term.Kind = Term_Ret and then Term.Has_Val then
                     Rewrite (Facts, Term.Ret_Val, Stats.Propagated_Count);
                  end if;
                  F.Blocks (B).Term := Term;
               end;
            end;
         end if;
      end loop;

      --  Pass 2: mark every VReg read anywhere in the function.
      for B in Block_Id loop
         if B < F.Block_Count then
            declare
               First : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).First_Inst;
               Count : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).Inst_Count;
               pragma Assert (First + Count <= Src.Funcs (Fi).Inst_Count);
            begin
               for Off in Inst_Count_T loop
                  if Off < Count then
                     declare
                        I : constant Instruction := F.Insts (First + Off);
                     begin
                        case I.Kind is
                           when Op_Copy =>
                              Used (I.Src1) := True;
                           when Op_BinOp | Op_Cmp | Op_Ptr_Add =>
                              Used (I.Src1) := True;
                              Used (I.Src2) := True;
                           when Op_Cast | Op_Load | Op_Sys_Write =>
                              Used (I.Src1) := True;
                           when Op_Store =>
                              Used (I.Src1) := True;
                              Used (I.Src2) := True;
                           when Op_Call =>
                              for K in Param_Index loop
                                 if K < I.Arg_Count then
                                    Used (I.Args (K)) := True;
                                 end if;
                              end loop;
                           when others =>
                              null;
                        end case;
                     end;
                  end if;
               end loop;
               if F.Blocks (B).Term.Kind = Term_Branch then
                  Used (F.Blocks (B).Term.Cond) := True;
               elsif F.Blocks (B).Term.Kind = Term_Ret
                 and then F.Blocks (B).Term.Has_Val
               then
                  Used (F.Blocks (B).Term.Ret_Val) := True;
               end if;
            end;
         end if;
      end loop;

      --  Pass 3: dead pure instruction elimination with in-block compaction.
      for B in Block_Id loop
         if B < F.Block_Count then
            declare
               First : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).First_Inst;
               Count : constant Inst_Count_T :=
                 Src.Funcs (Fi).Blocks (B).Inst_Count;
               Write : Inst_Count_T := First;
            begin
               pragma Assert (First + Count <= Src.Funcs (Fi).Inst_Count);
               for Off in Inst_Count_T loop
                  pragma Loop_Invariant (Write >= First);
                  pragma Loop_Invariant (Write <= First + Off);
                  if Off < Count then
                     declare
                        I : constant Instruction := F.Insts (First + Off);
                        Keep : constant Boolean :=
                          not I.Has_Dst
                          or else I.Is_Volatile
                          or else not
                            (I.Kind in Op_Const_U32 | Op_Copy | Op_BinOp
                                       | Op_Cmp | Op_Cast | Op_Frame_Addr
                                       | Op_Global_Addr | Op_Ptr_Add)
                          or else Used (I.Dst);
                     begin
                        if Keep then
                           F.Insts (Write) := I;
                           Write := Write + 1;
                        else
                           Bump (Stats.Removed_Count);
                        end if;
                     end;
                  end if;
               end loop;
               F.Blocks (B).Inst_Count := Write - First;
               Add_Sat (After_Total, Natural (Write - First));
            end;
         end if;
      end loop;

      Add_Sat (Stats.Insts_Before, Before_Total);
      Add_Sat (Stats.Insts_After, After_Total);
      M.Funcs (Fi) := F;
   end Optimize_Function;

   procedure Optimize_Module
     (M     : in out IR_Module;
      Stats : out Opt_Stats;
      Ok    : out Boolean)
   is
      Snapshot : constant IR_Module := M;
      Res      : Verify_Result;
   begin
      Stats := (others => 0);
      for Fi in Func_Id loop
         if Fi < Snapshot.Func_Count then
            Optimize_Function (Snapshot, Fi, M, Stats);
         end if;
      end loop;
      Res := Verify_Module (M);
      Ok := Res.OK;
   end Optimize_Module;

end Rujitsu_IR_Opt;
