package body Rujitsu_IR_Interp with SPARK_Mode is

   type VReg_Values is array (VReg_Id) of U32;
   type Slot_Offsets is array (Slot_Id) of U32;

   type Frame_State is record
      Func      : Func_Id      := 0;
      BB        : Block_Id     := 0;
      PC_Off    : Inst_Count_T := 0;
      SP_Before : U32          := 0;
      Frame_Ptr : U32          := 0;
      VRegs     : VReg_Values  := (others => 0);
      Slot_Offs : Slot_Offsets := (others => 0);
      Has_Dst   : Boolean      := False;
      Call_Dst  : VReg_Id      := 0;
   end record;

   subtype Call_Index is Natural range 0 .. Max_Call_Depth - 1;
   type Call_Stack_Array is array (Call_Index) of Frame_State;

   function To_I32 (V : U32) return I32 is
     (if V >= 16#8000_0000# then I32'First + I32 (V - 16#8000_0000#)
      else I32 (V));

   function To_U32 (V : I32) return U32 is
     (if V < 0 then 16#8000_0000# + U32 (V - I32'First)
      else U32 (V));

   procedure Init_Memory (Mem : out Machine_Memory; Base : U32 := 16#0002_0000#) is
   begin
      Mem := (Base => Base, Data => (others => 0));
   end Init_Memory;

   function Addr_In_Bounds (Mem : Machine_Memory; Addr : U32; Bytes : U32) return Boolean is
     (Addr >= Mem.Base
      and then Bytes <= U32 (Mem_Size)
      and then Addr - Mem.Base <= U32 (Mem_Size) - Bytes);

   procedure Load_Mem
     (Mem    : Machine_Memory;
      Addr   : U32;
      Width  : Mem_Width;
      Val    : out U32;
      Status : out Exec_Status)
   with Pre => True
   is
      Bytes : constant U32 := Width_Bytes (Width);
      Off   : Natural;
   begin
      Val := 0;
      if (Width = Width_16 and then (Addr and 1) /= 0)
        or else (Width = Width_32 and then (Addr and 3) /= 0)
      then
         Status := Status_Mem_Unaligned;
         return;
      end if;

      if not Addr_In_Bounds (Mem, Addr, Bytes) then
         Status := Status_Mem_Out_Of_Bounds;
         return;
      end if;

      Off := Natural (Addr - Mem.Base);
      case Width is
         when Width_8 =>
            Val := U32 (Mem.Data (Off));
         when Width_16 =>
            Val := Shift_Left (U32 (Mem.Data (Off)), 8)
              or U32 (Mem.Data (Off + 1));
         when Width_32 =>
            Val := Shift_Left (U32 (Mem.Data (Off)), 24)
              or Shift_Left (U32 (Mem.Data (Off + 1)), 16)
              or Shift_Left (U32 (Mem.Data (Off + 2)), 8)
              or U32 (Mem.Data (Off + 3));
      end case;
      Status := Status_OK;
   end Load_Mem;

   procedure Store_Mem
     (Mem    : in out Machine_Memory;
      Addr   : U32;
      Width  : Mem_Width;
      Val    : U32;
      Status : out Exec_Status)
   with Pre => True
   is
      Bytes : constant U32 := Width_Bytes (Width);
      Off   : Natural;
   begin
      if (Width = Width_16 and then (Addr and 1) /= 0)
        or else (Width = Width_32 and then (Addr and 3) /= 0)
      then
         Status := Status_Mem_Unaligned;
         return;
      end if;

      if not Addr_In_Bounds (Mem, Addr, Bytes) then
         Status := Status_Mem_Out_Of_Bounds;
         return;
      end if;

      Off := Natural (Addr - Mem.Base);
      case Width is
         when Width_8 =>
            Mem.Data (Off) := U8 (Val and 16#FF#);
         when Width_16 =>
            Mem.Data (Off)     := U8 (Shift_Right (Val, 8) and 16#FF#);
            Mem.Data (Off + 1) := U8 (Val and 16#FF#);
         when Width_32 =>
            Mem.Data (Off)     := U8 (Shift_Right (Val, 24) and 16#FF#);
            Mem.Data (Off + 1) := U8 (Shift_Right (Val, 16) and 16#FF#);
            Mem.Data (Off + 2) := U8 (Shift_Right (Val, 8) and 16#FF#);
            Mem.Data (Off + 3) := U8 (Val and 16#FF#);
      end case;
      Status := Status_OK;
   end Store_Mem;

   procedure Write_Mem_U32
     (Mem    : in out Machine_Memory;
      Addr   : U32;
      Val    : U32;
      OK     : out Boolean)
   is
      St : Exec_Status;
   begin
      Store_Mem (Mem, Addr, Width_32, Val, St);
      OK := (St = Status_OK);
   end Write_Mem_U32;

   procedure Read_Mem_U32
     (Mem    : Machine_Memory;
      Addr   : U32;
      Val    : out U32;
      OK     : out Boolean)
   is
      St : Exec_Status;
   begin
      Load_Mem (Mem, Addr, Width_32, Val, St);
      OK := (St = Status_OK);
   end Read_Mem_U32;

   procedure Load_Module_Globals
     (M   : IR_Module;
      Mem : in out Machine_Memory;
      OK  : out Boolean)
   is
      St     : Exec_Status;
      Loaded : Machine_Memory := Mem;
   begin
      OK := True;
      for Gi in Global_Id loop
         if Gi < M.Global_Count then
            declare
               G : Global_Desc renames M.Globals (Gi);
            begin
               --  Volatile globals model externally driven MMIO. The image
               --  startup leaves them untouched, so the oracle must too.
               if not G.Is_Volatile then
                  if G.Has_Init then
                     for K in Init_Index loop
                        exit when K >= G.Init_Size;
                        Store_Mem (Loaded, G.Addr + U32 (K), Width_8,
                                   U32 (M.Init_Pool (G.Init_Offset + K)), St);
                        if St /= Status_OK then
                           OK := False;
                           return;
                        end if;
                     end loop;
                  elsif G.Section = Sec_Bss then
                     --  .bss has no load image; the startup stub zeroes it.
                     declare
                        K : U32 := 0;
                     begin
                        while K < G.Size_Bytes loop
                           pragma Loop_Invariant (K <= G.Size_Bytes);
                           pragma Loop_Variant (Increases => K);
                           Store_Mem (Loaded, G.Addr + K, Width_8, 0, St);
                           if St /= Status_OK then
                              OK := False;
                              return;
                           end if;
                           K := K + 1;
                        end loop;
                     end;
                  end if;
               end if;
            end;
         end if;
      end loop;
      Mem := Loaded;
   end Load_Module_Globals;

   procedure Compute_Slot_Layout
     (F          : IR_Function;
      Total_Size : out U32;
      Offs       : out Slot_Offsets)
   with
     Pre => (for all S in Slot_Id =>
               (if S < F.Slot_Count then Is_Valid_Slot_Desc (F.Slots (S))))
   is
      Cur : U32 := 0;
   begin
      Offs := (others => 0);
      for S in Slot_Id loop
         pragma Loop_Invariant (Cur <= U32 (S) * (U32 (Max_Slot_Size) + 4));
         if S < F.Slot_Count then
            declare
               Align : constant U32 := F.Slots (S).Align_Bytes;
               Rem_A : constant U32 := Cur mod Align;
            begin
               if Rem_A /= 0 then
                  Cur := Cur + (Align - Rem_A);
               end if;
               Offs (S) := Cur;
               Cur := Cur + F.Slots (S).Size_Bytes;
            end;
         end if;
      end loop;
      --  Round total frame size to 4 bytes
      if (Cur and 3) /= 0 then
         Cur := Cur + (4 - (Cur and 3));
      end if;
      Total_Size := Cur;
   end Compute_Slot_Layout;

   procedure Eval_BinOp
     (Op     : BinOp_Kind;
      L, R   : U32;
      Val    : out U32;
      Status : out Exec_Status)
   with Pre => True
   is
      Sh : constant Natural := Natural (R and 31);
   begin
      Val := 0;
      Status := Status_OK;
      case Op is
         when Bin_Add  => Val := L + R;
         when Bin_Sub  => Val := L - R;
         when Bin_Mul  => Val := L * R;
         when Bin_And  => Val := L and R;
         when Bin_Or   => Val := L or R;
         when Bin_Xor  => Val := L xor R;
         when Bin_Shl  => Val := Shift_Left (L, Sh);
         when Bin_Lshr => Val := Shift_Right (L, Sh);
         when Bin_Ashr =>
            declare
               Logical : constant U32 := Shift_Right (L, Sh);
               Fill    : constant U32 :=
                 (if L >= 16#8000_0000# then not Shift_Right (16#FFFF_FFFF#, Sh) else 0);
            begin
               Val := Logical or Fill;
            end;
         when Bin_UDiv =>
            if R = 0 then
               Status := Status_Div_By_Zero;
            else
               Val := L / R;
            end if;
         when Bin_URem =>
            if R = 0 then
               Status := Status_Div_By_Zero;
            else
               Val := L mod R;
            end if;
         when Bin_SDiv =>
            declare
               LI : constant I32 := To_I32 (L);
               RI : constant I32 := To_I32 (R);
            begin
               if RI = 0 then
                  Status := Status_Div_By_Zero;
               elsif LI = I32'First and then RI = -1 then
                  Status := Status_Signed_Div_Overflow;
               else
                  Val := To_U32 (LI / RI);
               end if;
            end;
         when Bin_SRem =>
            declare
               LI : constant I32 := To_I32 (L);
               RI : constant I32 := To_I32 (R);
            begin
               if RI = 0 then
                  Status := Status_Div_By_Zero;
               elsif LI = I32'First and then RI = -1 then
                  --  The remainder is representable even when the quotient is not.
                  Val := 0;
               else
                  Val := To_U32 (LI rem RI);
               end if;
            end;
      end case;
   end Eval_BinOp;

   function Eval_Cmp (Pred : Cmp_Pred; L, R : U32) return U32
   with Pre => True
   is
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

   function Eval_Cast (Kind : Cast_Kind; V : U32) return U32
   with Pre => True
   is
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

   procedure Setup_Frame
     (M        : IR_Module;
      Func_Idx : Func_Id;
      Args     : Arg_Values;
      SP       : in out U32;
      Mem_Base : U32;
      Frame    : out Frame_State;
      OK       : out Boolean)
   with
     Pre  => Is_Valid_Module (M) and then Func_Idx < M.Func_Count,
     Post => Frame.Func = Func_Idx
       and then Frame.BB < M.Funcs (Func_Idx).Block_Count
   is
      F_Size : U32;
      Offs   : Slot_Offsets;
   begin
      Frame := (Func => Func_Idx, BB => 0, others => <>);
      Compute_Slot_Layout (M.Funcs (Func_Idx), F_Size, Offs);
      if SP < Mem_Base or else SP - Mem_Base < F_Size then
         OK := False;
         return;
      end if;
      Frame.SP_Before := SP;
      SP := SP - F_Size;
      Frame.Frame_Ptr := SP;
      Frame.Slot_Offs := Offs;
      for P in Param_Index loop
         if P < M.Funcs (Func_Idx).Param_Count then
            Frame.VRegs (P) := Args (P);
         end if;
      end loop;
      OK := True;
   end Setup_Frame;

   procedure Execute_Function
     (M          : IR_Module;
      Entry_Func : Func_Id;
      Args       : Arg_Values;
      Mem        : in out Machine_Memory;
      Step_Limit : Positive;
      Result     : out Exec_Result)
   is
      Stack : Call_Stack_Array := (others => <>);
      Depth : Natural range 0 .. Max_Call_Depth;
      SP    : U32;
      OK    : Boolean;
      Steps : Natural := 0;
   begin
      Result := (others => <>);

      if not Verify_Module (M).OK then
         Result.Status := Status_Recursive_Call;
         return;
      end if;
      if Mem.Base > U32'Last - U32 (Mem_Size) then
         Result.Status := Status_Mem_Out_Of_Bounds;
         return;
      end if;
      SP := Mem.Base + U32 (Mem_Size);

      Setup_Frame (M, Entry_Func, Args, SP, Mem.Base, Stack (0), OK);
      if not OK then
         Result.Status := Status_Stack_Overflow;
         return;
      end if;
      Depth := 1;

      while Steps < Step_Limit loop
         pragma Loop_Invariant (Depth in 1 .. Max_Call_Depth);
         pragma Loop_Invariant
           (for all K in Call_Index =>
              (if K < Depth then
                 Stack (K).Func < M.Func_Count
                 and then Stack (K).BB < M.Funcs (Stack (K).Func).Block_Count));

         Steps := Steps + 1;
         declare
            Top  : constant Call_Index := Depth - 1;
            Fi   : constant Func_Id    := Stack (Top).Func;
            Bi   : constant Block_Id   := Stack (Top).BB;
            F    : IR_Function renames M.Funcs (Fi);
            Blk  : Basic_Block renames F.Blocks (Bi);
         begin
            if Stack (Top).PC_Off < Blk.Inst_Count then
               declare
                  Inst : constant Instruction := F.Insts (Blk.First_Inst + Stack (Top).PC_Off);
                  Val  : U32;
                  St   : Exec_Status;
               begin
                  Lemma_Valid_Block_Instruction (M, Fi, Bi, Stack (Top).PC_Off);
                  Stack (Top).PC_Off := Stack (Top).PC_Off + 1;
                  case Inst.Kind is
                     when Op_Const_U32 =>
                        Stack (Top).VRegs (Inst.Dst) := Inst.Imm;
                     when Op_Copy =>
                        Stack (Top).VRegs (Inst.Dst) := Stack (Top).VRegs (Inst.Src1);
                     when Op_BinOp =>
                        Eval_BinOp
                          (Inst.Bin,
                           Stack (Top).VRegs (Inst.Src1),
                           Stack (Top).VRegs (Inst.Src2),
                           Val,
                           St);
                        if St /= Status_OK then
                           Result := (Status => St, Has_Return => False, Return_Val => 0, Steps => Steps);
                           return;
                        end if;
                        Stack (Top).VRegs (Inst.Dst) := Val;
                     when Op_Cmp =>
                        Stack (Top).VRegs (Inst.Dst) :=
                          Eval_Cmp (Inst.Pred, Stack (Top).VRegs (Inst.Src1), Stack (Top).VRegs (Inst.Src2));
                     when Op_Cast =>
                        Stack (Top).VRegs (Inst.Dst) :=
                          Eval_Cast (Inst.Cast, Stack (Top).VRegs (Inst.Src1));
                     when Op_Frame_Addr =>
                        Stack (Top).VRegs (Inst.Dst) :=
                          Stack (Top).Frame_Ptr + Stack (Top).Slot_Offs (Inst.Slot) + Inst.Imm;
                     when Op_Global_Addr =>
                        Stack (Top).VRegs (Inst.Dst) :=
                          M.Globals (Inst.Global).Addr + Inst.Imm;
                     when Op_Ptr_Add =>
                        Stack (Top).VRegs (Inst.Dst) :=
                          Stack (Top).VRegs (Inst.Src1) + Stack (Top).VRegs (Inst.Src2);
                     when Op_Load =>
                        Load_Mem (Mem, Stack (Top).VRegs (Inst.Src1), Inst.Width, Val, St);
                        if St /= Status_OK then
                           Result := (Status => St, Has_Return => False, Return_Val => 0, Steps => Steps);
                           return;
                        end if;
                        Stack (Top).VRegs (Inst.Dst) := Val;
                     when Op_Store =>
                        Store_Mem
                          (Mem,
                           Stack (Top).VRegs (Inst.Src1),
                           Inst.Width,
                           Stack (Top).VRegs (Inst.Src2),
                           St);
                        if St /= Status_OK then
                           Result := (Status => St, Has_Return => False, Return_Val => 0, Steps => Steps);
                           return;
                        end if;
                     when Op_Call =>
                        if Depth = Max_Call_Depth then
                           Result := (Status => Status_Call_Depth, Has_Return => False, Return_Val => 0, Steps => Steps);
                           return;
                        end if;
                        declare
                           Call_Args : Arg_Values := (others => 0);
                        begin
                           for K in Param_Index loop
                              if K < Inst.Arg_Count then
                                 Call_Args (K) := Stack (Top).VRegs (Inst.Args (K));
                              end if;
                           end loop;
                           Stack (Top).Has_Dst  := Inst.Has_Dst;
                           Stack (Top).Call_Dst := Inst.Dst;
                           Setup_Frame (M, Inst.Callee, Call_Args, SP, Mem.Base, Stack (Depth), OK);
                           if not OK then
                              Result := (Status => Status_Stack_Overflow, Has_Return => False, Return_Val => 0, Steps => Steps);
                              return;
                           end if;
                           Depth := Depth + 1;
                        end;
                     when Op_Barrier =>
                        null;
                     when Op_Sys_Read | Op_Sys_Write | Op_Sys_Ctrl =>
                        Result :=
                          (Status     => Status_Unsupported_Sys_Op,
                           Has_Return => False,
                           Return_Val => 0,
                           Steps      => Steps);
                        return;
                  end case;
               end;
            else
               --  Execute basic-block terminator
               case Blk.Term.Kind is
                  when Term_Jump =>
                     Stack (Top).BB     := Blk.Term.True_BB;
                     Stack (Top).PC_Off := 0;
                  when Term_Branch =>
                     if Stack (Top).VRegs (Blk.Term.Cond) /= 0 then
                        Stack (Top).BB := Blk.Term.True_BB;
                     else
                        Stack (Top).BB := Blk.Term.False_BB;
                     end if;
                     Stack (Top).PC_Off := 0;
                  when Term_Ret =>
                     declare
                        Ret_V   : constant U32     := (if Blk.Term.Has_Val then Stack (Top).VRegs (Blk.Term.Ret_Val) else 0);
                        Has_Ret : constant Boolean := Blk.Term.Has_Val;
                     begin
                        SP := Stack (Top).SP_Before;
                        if Depth = 1 then
                           Result :=
                             (Status     => Status_OK,
                              Has_Return => Has_Ret,
                              Return_Val => Ret_V,
                              Steps      => Steps);
                           return;
                        else
                           Depth := Depth - 1;
                           if Has_Ret and then Stack (Depth - 1).Has_Dst then
                              Stack (Depth - 1).VRegs (Stack (Depth - 1).Call_Dst) := Ret_V;
                           end if;
                        end if;
                     end;
               end case;
            end if;
         end;
      end loop;

      Result := (Status => Status_Step_Limit, Has_Return => False, Return_Val => 0, Steps => Steps);
   end Execute_Function;

end Rujitsu_IR_Interp;
