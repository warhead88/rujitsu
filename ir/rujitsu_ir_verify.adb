package body Rujitsu_IR_Verify with SPARK_Mode is

   function Verify_Function
     (M        : IR_Module;
      Func_Idx : Func_Id) return Verify_Result
   with
     Pre  => Func_Idx < M.Func_Count,
     Post => Verify_Function'Result.OK = Is_Valid_Function (M, M.Funcs (Func_Idx))
   is
      F : IR_Function renames M.Funcs (Func_Idx);
   begin
      if F.Block_Count = 0 then
         return (OK => False, Err => Err_No_Blocks, Func_Idx => Func_Idx, others => <>);
      end if;

      if F.VReg_Count < F.Param_Count then
         return (OK => False, Err => Err_Param_VRegs, Func_Idx => Func_Idx, others => <>);
      end if;

      for P in Param_Index loop
         pragma Loop_Invariant
           (for all K in Param_Index =>
              (if K < P and then K < F.Param_Count then
                 F.VReg_Types (K) = F.Param_Types (K)));
         if P < F.Param_Count and then F.VReg_Types (P) /= F.Param_Types (P) then
            return (OK => False, Err => Err_Param_Type_Mismatch, Func_Idx => Func_Idx, others => <>);
         end if;
      end loop;

      for S in Slot_Id loop
         pragma Loop_Invariant
           (for all K in Slot_Id =>
              (if K < S and then K < F.Slot_Count then
                 Is_Valid_Slot_Desc (F.Slots (K))));
         if S < F.Slot_Count and then not Is_Valid_Slot_Desc (F.Slots (S)) then
            return (OK => False, Err => Err_Invalid_Slot_Desc, Func_Idx => Func_Idx, others => <>);
         end if;
      end loop;

      for B in Block_Id loop
         pragma Loop_Invariant
           (for all K in Block_Id =>
              (if K < B and then K < F.Block_Count then
                 Is_Valid_Block (M, F, F.Blocks (K))));

         if B < F.Block_Count then
            declare
               Blk : Basic_Block renames F.Blocks (B);
            begin
               if Blk.First_Inst > F.Inst_Count
                 or else Blk.Inst_Count > F.Inst_Count - Blk.First_Inst
               then
                  return (OK => False, Err => Err_Block_Range, Func_Idx => Func_Idx, Block_Idx => B, others => <>);
               end if;

               if not Is_Valid_Terminator (F, Blk.Term) then
                  return (OK => False, Err => Err_Invalid_Terminator, Func_Idx => Func_Idx, Block_Idx => B, others => <>);
               end if;

               for Off in Inst_Index loop
                  pragma Loop_Invariant
                    (for all J in Inst_Index =>
                       (if J < Off and then J < Blk.Inst_Count then
                          Is_Valid_Inst (M, F, F.Insts (Blk.First_Inst + J))));
                  if Off < Blk.Inst_Count then
                     if not Is_Valid_Inst (M, F, F.Insts (Blk.First_Inst + Off)) then
                        return
                          (OK        => False,
                           Err       => Err_Invalid_Inst,
                           Func_Idx  => Func_Idx,
                           Block_Idx => B,
                           Inst_Idx  => Blk.First_Inst + Off,
                           others    => <>);
                     end if;
                  end if;
               end loop;
            end;
         end if;
      end loop;

      return (OK => True, Err => Err_None, Func_Idx => Func_Idx, others => <>);
   end Verify_Function;

   procedure Lemma_Valid_Block_Instruction
     (M : IR_Module; Fi : Func_Id; B : Block_Id; Off : Inst_Index)
   is
      pragma Annotate (GNATprove, Hide_Info, "Expression_Function_Body", Is_Valid_Inst);
      F   : IR_Function renames M.Funcs (Fi);
      Blk : Basic_Block renames F.Blocks (B);
   begin
      pragma Assert (Is_Valid_Block (M, F, Blk));
      pragma Assert (Is_Valid_Inst (M, F, F.Insts (Blk.First_Inst + Off)));
   end Lemma_Valid_Block_Instruction;

   function Verify_Module (M : IR_Module) return Verify_Result is
      pragma Annotate (GNATprove, Hide_Info, "Expression_Function_Body", Is_Valid_Global_Desc);
      Res     : Verify_Result;
      Ranks   : Func_Rank_Array := (others => 0);
      Changed : Boolean;
   begin
      if M.Func_Count = 0 then
         return (OK => False, Err => Err_No_Functions, others => <>);
      end if;

      for G in Global_Id loop
         pragma Loop_Invariant
           (for all K in Global_Id =>
              (if K < G and then K < M.Global_Count then
                 Is_Valid_Global_Desc (M.Globals (K), M.Init_Len)));
         if G < M.Global_Count and then not Is_Valid_Global_Desc (M.Globals (G), M.Init_Len) then
            return (OK => False, Err => Err_Invalid_Global_Desc, others => <>);
         end if;
      end loop;

      for Fi in Func_Id loop
         pragma Loop_Invariant
           (for all K in Func_Id =>
              (if K < Fi and then K < M.Func_Count then
                 Is_Valid_Function (M, M.Funcs (K))));
         if Fi < M.Func_Count then
            Res := Verify_Function (M, Fi);
            if not Res.OK then
               return Res;
            end if;
         end if;
      end loop;

      --  Compute a strict topological call order (rejecting direct and mutual recursion).
      for Round in 0 .. Max_Funcs - 1 loop
         pragma Loop_Invariant (for all K in Func_Id => Ranks (K) < Max_Funcs);
         Changed := False;
         for Fi in Func_Id loop
            pragma Loop_Invariant (for all K in Func_Id => Ranks (K) < Max_Funcs);
            if Fi < M.Func_Count then
               declare
                  F : IR_Function renames M.Funcs (Fi);
               begin
                  for B in Block_Id loop
                     pragma Loop_Invariant (for all K in Func_Id => Ranks (K) < Max_Funcs);
                     if B < F.Block_Count then
                        declare
                           Blk : Basic_Block renames F.Blocks (B);
                        begin
                           for Off in Inst_Index loop
                              pragma Loop_Invariant (for all K in Func_Id => Ranks (K) < Max_Funcs);
                              if Off < Blk.Inst_Count then
                                 declare
                                    Inst : Instruction renames F.Insts (Blk.First_Inst + Off);
                                 begin
                                    if Inst.Kind = Op_Call and then Ranks (Fi) <= Ranks (Inst.Callee) then
                                       if Ranks (Inst.Callee) + 1 >= M.Func_Count then
                                          return
                                            (OK        => False,
                                             Err       => Err_Recursion_Detected,
                                             Func_Idx  => Fi,
                                             Block_Idx => B,
                                             Inst_Idx  => Blk.First_Inst + Off,
                                             others    => <>);
                                       end if;
                                       Ranks (Fi) := Ranks (Inst.Callee) + 1;
                                       Changed := True;
                                    end if;
                                 end;
                              end if;
                           end loop;
                        end;
                     end if;
                  end loop;
               end;
            end if;
         end loop;
         exit when not Changed;
      end loop;

      if not Is_Valid_Call_Order (M, Ranks) then
         return (OK => False, Err => Err_Recursion_Detected, others => <>);
      end if;

      return (OK => True, Err => Err_None, Call_Ranks => Ranks, others => <>);
   end Verify_Module;

end Rujitsu_IR_Verify;
