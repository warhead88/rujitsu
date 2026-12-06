with Rujitsu_TX19A_ISA; use Rujitsu_TX19A_ISA;

package body Rujitsu_TX19A_Codegen with SPARK_Mode is

   R_Zero : constant Reg := 0;
   R_V0   : constant Reg := 2;
   R_A0   : constant Reg := 4;
   R_T0   : constant Reg := 8;
   R_T1   : constant Reg := 9;
   R_T2   : constant Reg := 10;
   R_T3   : constant Reg := 11;
   R_T4   : constant Reg := 12;
   R_SP   : constant Reg := 29;
   R_FP   : constant Reg := 30;
   R_RA   : constant Reg := 31;

   type Slot_Offset_Array is array (Slot_Id) of Natural;
   type Block_Offset_Array is array (Block_Id) of Natural;
   type Module_Block_Offsets is array (Func_Id) of Block_Offset_Array;

   --  o32 reserves a 16-byte incoming argument home area at the call-time SP.
   --  Stage A adds the four stack parameters after it at 16($sp)..28($sp).
   Out_Arg_Offset  : constant := 16;
   Out_Arg_Bytes   : constant := 4 * (Max_Params - 4);
   Arg_Home_Bytes  : constant := Out_Arg_Offset + Out_Arg_Bytes;

   --  The callee reaches stack parameters through a signed 16-bit immediate
   --  displacement from its frame base: Frame_Size + 28 must stay positive.
   Max_Frame_Bytes : constant := 32_736;

   --  Caller-saved GPRs saved by the Stage A interrupt entry.
   subtype Saved_Index is Natural range 1 .. 18;
   type Saved_Reg_Array is array (Saved_Index) of Reg;
   Saved_Regs : constant Saved_Reg_Array :=
     (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 24, 25, 31);
   Save_Bytes : constant := 4 * Saved_Regs'Length;

   --  Deterministic Stage A vector layout: [save + JAL][restore + ERET][handler].
   ISR_Header_Bytes  : constant := 4 + 4 * Saved_Regs'Length + 8;
   ISR_Trailer_Bytes : constant := 4 * Saved_Regs'Length + 4 + 4;
   ISR_Handler_Off   : constant := ISR_Header_Bytes + ISR_Trailer_Bytes;


   type Frame_Layout is record
      OK         : Boolean                   := False;
      Slot_Offs  : Slot_Offset_Array         := (others => 0);
      FP_Save    : Natural                   := 0;
      RA_Save    : Natural                   := 0;
      Frame_Size : Natural                   := Arg_Home_Bytes + 8;
   end record;

   --  Stage B hot-VReg allocation: the six o32 callee-saved $s0..$s5
   --  ($16..$21) hold the hottest virtual registers. Their incoming values
   --  live in the (otherwise unused) stack slots of the pinned VRegs, so the
   --  8-byte stack alignment and every stack-argument offset are unchanged.
   Max_Pinned : constant := 6;
   --  Pinning costs one callee-saved save and one restore; only VRegs that
   --  are touched at least this often can shrink the code.
   Min_Pin_Weight : constant := 3;
   --  Worst-case hotness: Max_Insts instructions with at most 8 call args
   --  plus one destination, one parameter point and one terminator point.
   Weight_Bound : constant := 4_096;
   subtype Pin_Index is Natural range 1 .. Max_Pinned;

   function Pin_Reg (Ix : Pin_Index) return Reg is (Reg (15 + Ix));

   type VReg_Map is record
      Is_Pinned : Boolean := False;
      Hw_Reg    : Reg     := Pin_Reg (1);
   end record;

   type VReg_Map_Array is array (VReg_Id) of VReg_Map;

   --  Number of times V is read by one IR instruction.
   function Inst_Use_Count (Inst : Rujitsu_IR.Instruction; V : VReg_Id) return Natural
   with Post => Inst_Use_Count'Result <= Max_Params
   is
      Count : Natural := 0;
   begin
      case Inst.Kind is
         when Op_Copy | Op_Cast | Op_Load | Op_Sys_Write =>
            if Inst.Src1 = V then
               Count := Count + 1;
            end if;
         when Op_BinOp | Op_Cmp | Op_Ptr_Add | Op_Store =>
            if Inst.Src1 = V then
               Count := Count + 1;
            end if;
            if Inst.Src2 = V then
               Count := Count + 1;
            end if;
         when Op_Call =>
            for K in Param_Index loop
               pragma Loop_Invariant (Count <= K);
               if K < Inst.Arg_Count and then Inst.Args (K) = V then
                  Count := Count + 1;
               end if;
            end loop;
         when others =>
            null;
      end case;
      return Count;
   end Inst_Use_Count;

   --  Deterministic hotness: one point per use plus one point per definition.
   function VReg_Weight (F : IR_Function; V : VReg_Id) return Natural
   with Post => VReg_Weight'Result <= Weight_Bound
   is
      --  Modular arithmetic: the count cannot overflow, and the result is
      --  clamped to the documented bound for the hotness comparison.
      Count : U32 := 0;
   begin
      --  The prologue defines every parameter.
      if V < F.Param_Count then
         Count := Count + 1;
      end if;
      for I in Inst_Index loop
         if I < F.Inst_Count then
            Count := Count + U32 (Inst_Use_Count (F.Insts (I), V));
            if F.Insts (I).Has_Dst and then F.Insts (I).Dst = V then
               Count := Count + 1;
            end if;
         end if;
      end loop;
      --  Terminator operands are uses too.
      for B in Block_Id loop
         if B < F.Block_Count then
            case F.Blocks (B).Term.Kind is
               when Term_Branch =>
                  if F.Blocks (B).Term.Cond = V then
                     Count := Count + 1;
                  end if;
               when Term_Ret =>
                  if F.Blocks (B).Term.Has_Val and then F.Blocks (B).Term.Ret_Val = V then
                     Count := Count + 1;
                  end if;
               when Term_Jump =>
                  null;
            end case;
         end if;
      end loop;
      if Count > U32 (Weight_Bound) then
         return Weight_Bound;
      else
         return Natural (Count);
      end if;
   end VReg_Weight;

   --  Select the Max_Pinned hottest VRegs; ties keep the lowest VReg index.
   procedure Allocate_Regs (F : IR_Function; Map : out VReg_Map_Array)
   with Pre => F.VReg_Count <= Max_VRegs
   is
      Weight   : array (VReg_Id) of Natural := (others => 0);
      Used     : array (VReg_Id) of Boolean := (others => False);
      Best     : VReg_Id;
      Best_W   : Natural;
      Has_Best : Boolean;
   begin
      Map := (others => (Is_Pinned => False, Hw_Reg => Pin_Reg (1)));
      for V in VReg_Id loop
         if V < F.VReg_Count then
            Weight (V) := VReg_Weight (F, V);
         end if;
      end loop;
      for Slot in Pin_Index loop
         Has_Best := False;
         Best     := 0;
         Best_W   := 0;
         for V in VReg_Id loop
            if V < F.VReg_Count
              and then not Used (V)
              and then Weight (V) >= Min_Pin_Weight
              and then Weight (V) > Best_W
            then
               Best     := V;
               Best_W   := Weight (V);
               Has_Best := True;
            end if;
         end loop;
         exit when not Has_Best;
         Used (Best) := True;
         Map (Best) := (Is_Pinned => True, Hw_Reg => Pin_Reg (Slot));
      end loop;
   end Allocate_Regs;

   function Word_Is_Safe
     (Buf : Code_Buffer; Word_Index : Natural) return Boolean
   is
      Dec : constant Decode_Result := Decode (Read_U32 (Buf, Word_Index * 4));
      Nops : Natural range 0 .. Mtc0_Hazard_Nops := 0;
   begin
      if not Dec.Valid then
         return False;
      elsif Dec.Inst.Op = Op_Wait then
         return Word_Index > 0
           and then Read_U32 (Buf, (Word_Index - 1) * 4) = Encode ((Op => Op_Sync));
      elsif Is_Control_Op (Dec.Inst.Op) then
         Nops := 1;
      elsif Dec.Inst.Op = Op_Mtc0 then
         Nops := Mtc0_Hazard_Nops;
      end if;
      return Nops <= Buf.Len / 4 - Word_Index - 1
        and then (for all K in 1 .. Nops => Read_U32 (Buf, (Word_Index + K) * 4) = 0);
   end Word_Is_Safe;

   function Audit_TX19A_Code (Buf : Code_Buffer) return Boolean is
   begin
      return Safe_TX19A_Code (Buf);
   end Audit_TX19A_Code;

   --  A Stage A interrupt handler must be a self-contained void leaf: the
   --  vector image emitted by Compile_ISR_Wrapper only carries this function.
   function Is_Leaf_Handler (F : IR_Function) return Boolean is
     (for all B in Block_Id =>
        (if B < F.Block_Count then
           (for all Off in Inst_Index =>
              (if Off < F.Blocks (B).Inst_Count
                 and then F.Blocks (B).First_Inst + Off < Max_Insts
               then
                 F.Insts (F.Blocks (B).First_Inst + Off).Kind /= Op_Call))));

   function Is_ISR_Handler (M : IR_Module; Handler : Func_Id) return Boolean is
     (Handler < M.Func_Count
      and then M.Funcs (Handler).Param_Count = 0
      and then not M.Funcs (Handler).Has_Return
      and then Is_Leaf_Handler (M.Funcs (Handler)));

   procedure Emit_Inst (Buf : in out Code_Buffer; Inst : Rujitsu_TX19A_ISA.Instruction)
   with
     Pre  => Is_Canonical (Inst)
       and then not Is_Control_Op (Inst.Op)
       and then Inst.Op /= Op_Mtc0
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      Emit_U32 (Buf, Encode (Inst));
   end Emit_Inst;

   procedure Emit_Ctrl_With_Nop (Buf : in out Code_Buffer; Inst : Rujitsu_TX19A_ISA.Instruction)
   with
     Pre  => Is_Canonical (Inst)
       and then Is_Control_Op (Inst.Op)
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Buf.Overflow or else Buf.Len > Max_Code_Bytes - 8 then
         Buf.Overflow := True;
         return;
      end if;
      Emit_U32 (Buf, Encode (Inst));
      Emit_U32 (Buf, Encode ((Op => Op_Nop)));
   end Emit_Ctrl_With_Nop;

   procedure Emit_Mtc0_With_Hazard
     (Buf : in out Code_Buffer;
      Rt  : Reg;
      CR  : CP0_Reg)
   with
     Pre  => Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Buf.Overflow or else Buf.Len > Max_Code_Bytes - 12 then
         Buf.Overflow := True;
         return;
      end if;
      Emit_U32 (Buf, Encode ((Op => Op_Mtc0, C_Rt => Rt, C_Reg => CR)));
      Emit_U32 (Buf, Encode ((Op => Op_Nop)));
      Emit_U32 (Buf, Encode ((Op => Op_Nop)));
   end Emit_Mtc0_With_Hazard;

   function To_Imm16_Signed (Delta_I : Integer) return U16
   with Pre => Delta_I in -32_768 .. 32_767
   is
   begin
      if Delta_I >= 0 then
         return U16 (Delta_I);
      else
         return U16 (65_536 + Delta_I);
      end if;
   end To_Imm16_Signed;

   procedure Emit_Imm32 (Buf : in out Code_Buffer; Dst : Reg; Val : U32)
   with
     Pre  => Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
      Hi : constant U16 := U16 (Shift_Right (Val, 16) and 16#FFFF#);
      Lo : constant U16 := U16 (Val and 16#FFFF#);
   begin
      Emit_Inst (Buf, (Op => Op_Lui, L_Rt => Dst, L_Imm16 => Hi));
      Emit_Inst (Buf, (Op => Op_Ori, I_Rt => Dst, I_Rs => Dst, Imm16 => Lo));
   end Emit_Imm32;

   procedure Compute_Layout (F : IR_Function; Layout : out Frame_Layout)
   with
     Pre  => (for all S in Slot_Id =>
                (if S < F.Slot_Count then Is_Valid_Slot_Desc (F.Slots (S)))),
     Post =>
       (if Layout.OK then
          Layout.Frame_Size >= Arg_Home_Bytes + 8
          and then Layout.Frame_Size <= Max_Frame_Bytes
          and then Layout.Frame_Size mod 8 = 0
          and then Arg_Home_Bytes + F.VReg_Count * 4 <= Layout.FP_Save
          and then Layout.FP_Save = Layout.Frame_Size - 8
          and then Layout.RA_Save = Layout.Frame_Size - 4)
   is
      Cur : Natural := Arg_Home_Bytes + F.VReg_Count * 4;
   begin
      Layout := (others => <>);

      for S in Slot_Id loop
         pragma Loop_Invariant (Cur <= 32_768);
         pragma Loop_Invariant (Cur >= Arg_Home_Bytes + F.VReg_Count * 4);
         if S < F.Slot_Count then
            declare
               Align : constant Natural := Natural (F.Slots (S).Align_Bytes);
               Rem_A : constant Natural := Cur mod Align;
               Pad   : constant Natural := (if Rem_A = 0 then 0 else Align - Rem_A);
               Size  : constant Natural := Natural (F.Slots (S).Size_Bytes);
            begin
               if Cur > 32_000 - Pad - Size then
                  Layout.OK := False;
                  return;
               end if;
               Cur := Cur + Pad;
               Layout.Slot_Offs (S) := Cur;
               Cur := Cur + Size;
            end;
         end if;
      end loop;

      --  Align to 8 bytes and reserve 8 bytes for saved $fp and $ra.
      declare
         Rem8  : constant Natural := Cur mod 8;
         Pad8  : constant Natural := (if Rem8 = 0 then 0 else 8 - Rem8);
         Total : constant Natural := Cur + Pad8 + 8;
      begin
         if Total > Max_Frame_Bytes then
            Layout.OK := False;
            return;
         end if;
         Layout.Frame_Size := Total;
         Layout.FP_Save    := Total - 8;
         Layout.RA_Save    := Total - 4;
         Layout.OK         := True;
      end;
   end Compute_Layout;

   procedure Load_VReg
     (Buf    : in out Code_Buffer;
      Layout : Frame_Layout;
      Map    : VReg_Map_Array;
      Dst    : Reg;
      V      : VReg_Id)
   with
     Pre  => Layout.OK
       and then Arg_Home_Bytes + V * 4 <= Max_Frame_Bytes
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
      Off : constant Natural := Arg_Home_Bytes + V * 4;
   begin
      if Map (V).Is_Pinned then
         if Map (V).Hw_Reg /= Dst then
            Emit_Inst (Buf, (Op => Op_Addu, Rd => Dst, Rs => Map (V).Hw_Reg, Rt => R_Zero));
         end if;
      else
         Emit_Inst (Buf, (Op => Op_Lw, I_Rt => Dst, I_Rs => R_FP, Imm16 => U16 (Off)));
      end if;
   end Load_VReg;

   procedure Store_VReg
     (Buf    : in out Code_Buffer;
      Layout : Frame_Layout;
      Map    : VReg_Map_Array;
      Src    : Reg;
      V      : VReg_Id)
   with
     Pre  => Layout.OK
       and then Arg_Home_Bytes + V * 4 <= Max_Frame_Bytes
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
      Off : constant Natural := Arg_Home_Bytes + V * 4;
   begin
      if Map (V).Is_Pinned then
         if Map (V).Hw_Reg /= Src then
            Emit_Inst (Buf, (Op => Op_Addu, Rd => Map (V).Hw_Reg, Rs => Src, Rt => R_Zero));
         end if;
      else
         Emit_Inst (Buf, (Op => Op_Sw, I_Rt => Src, I_Rs => R_FP, Imm16 => U16 (Off)));
      end if;
   end Store_VReg;

   procedure Emit_Branch_Delta
     (Buf       : in out Code_Buffer;
      Op        : Op_Kind;
      Rs, Rt    : Reg;
      Pass      : Positive;
      Target_PC : Natural;
      Status    : in out Codegen_Status)
   with
     Pre  => Op in Op_Beq | Op_Bne and then Buf.Len mod 4 = 0 and then Target_PC mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
      Off16 : U16 := 0;
   begin
      if Pass = 2 then
         declare
            Diff_Bytes : constant Integer := Target_PC - (Buf.Len + 4);
            Diff_Words : constant Integer := Diff_Bytes / 4;
         begin
            if Diff_Words < -32_768 or else Diff_Words > 32_767 then
               Status := Codegen_Branch_Out_Of_Range;
               Off16  := 0;
            else
               Off16 := To_Imm16_Signed (Diff_Words);
            end if;
         end;
      end if;
      if Op = Op_Beq then
         Emit_Ctrl_With_Nop (Buf, (Op => Op_Beq, B_Rs => Rs, B_Rt => Rt, B_Off => Off16));
      else
         Emit_Ctrl_With_Nop (Buf, (Op => Op_Bne, B_Rs => Rs, B_Rt => Rt, B_Off => Off16));
      end if;
   end Emit_Branch_Delta;

   procedure Emit_Signed_Div_Rem
     (Buf      : in out Code_Buffer;
      Want_Rem : Boolean)
   with
     Pre  => Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      --  Inputs: $t0 = lhs, $t1 = rhs. Output: $t0.
      --  Branchless magnitude extraction using TX19A whitelist ops only.
      Emit_Inst (Buf, (Op => Op_Slt,  Rd => R_T2, Rs => R_T0, Rt => R_Zero)); -- neg_a
      Emit_Inst (Buf, (Op => Op_Slt,  Rd => R_T3, Rs => R_T1, Rt => R_Zero)); -- neg_b
      --  |lhs| -> $t0
      Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T4, Rs => R_Zero, Rt => R_T2)); -- mask_a
      Emit_Inst (Buf, (Op => Op_Xor,  Rd => R_T0, Rs => R_T0, Rt => R_T4));
      Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T0, Rs => R_T0, Rt => R_T4));
      --  |rhs| -> $t1
      Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T4, Rs => R_Zero, Rt => R_T3)); -- mask_b
      Emit_Inst (Buf, (Op => Op_Xor,  Rd => R_T1, Rs => R_T1, Rt => R_T4));
      Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T1, Rs => R_T1, Rt => R_T4));
      --  Unsigned division on magnitudes
      Emit_Inst (Buf, (Op => Op_Divu, M_Rs => R_T0, M_Rt => R_T1));
      if Want_Rem then
         Emit_Inst (Buf, (Op => Op_Mfhi, H_Rd => R_T0));
         Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T4, Rs => R_Zero, Rt => R_T2)); -- neg_a mask
      else
         Emit_Inst (Buf, (Op => Op_Mflo, H_Rd => R_T0));
         Emit_Inst (Buf, (Op => Op_Xor,  Rd => R_T2, Rs => R_T2, Rt => R_T3));   -- neg_q
         Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T4, Rs => R_Zero, Rt => R_T2)); -- neg_q mask
      end if;
      Emit_Inst (Buf, (Op => Op_Xor,  Rd => R_T0, Rs => R_T0, Rt => R_T4));
      Emit_Inst (Buf, (Op => Op_Subu, Rd => R_T0, Rs => R_T0, Rt => R_T4));
   end Emit_Signed_Div_Rem;

   --  Register holding V for an operand read: the pinned GPR itself (no
   --  code at all) or Scratch after one frame load.
   procedure Read_VReg
     (Buf     : in out Code_Buffer;
      Layout  : Frame_Layout;
      Map     : VReg_Map_Array;
      Scratch : Reg;
      V       : VReg_Id;
      R       : out Reg)
   with
     Pre  => Layout.OK
       and then Arg_Home_Bytes + V * 4 <= Max_Frame_Bytes
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Map (V).Is_Pinned then
         R := Map (V).Hw_Reg;
      else
         Emit_Inst
           (Buf,
            (Op    => Op_Lw,
             I_Rt  => Scratch,
             I_Rs  => R_FP,
             Imm16 => U16 (Arg_Home_Bytes + V * 4)));
         R := Scratch;
      end if;
   end Read_VReg;

   --  Destination home: the pinned GPR or the $t0 accumulator.
   function Dst_Reg (Map : VReg_Map_Array; V : VReg_Id) return Reg is
     (if Map (V).Is_Pinned then Map (V).Hw_Reg else R_T0);

   procedure Emit_Instruction
     (M            : IR_Module;
      F            : IR_Function;
      Inst         : Rujitsu_IR.Instruction;
      Layout       : Frame_Layout;
      Map          : VReg_Map_Array;
      Base_Addr    : U32;
      Func_Offsets : Func_Offset_Array;
      Pass         : Positive;
      Buf          : in out Code_Buffer;
      Status       : in out Codegen_Status)
   with
     Pre  => Is_Valid_Inst (M, F, Inst)
       and then Layout.OK
       and then Arg_Home_Bytes + F.VReg_Count * 4 <= Max_Frame_Bytes
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      case Inst.Kind is
         when Op_Const_U32 =>
            if Map (Inst.Dst).Is_Pinned then
               Emit_Imm32 (Buf, Map (Inst.Dst).Hw_Reg, Inst.Imm);
            else
               Emit_Imm32 (Buf, R_T0, Inst.Imm);
               Store_VReg (Buf, Layout, Map, R_T0, Inst.Dst);
            end if;

         when Op_Copy =>
            declare
               L : Reg;
            begin
               Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, L);
               if Map (Inst.Dst).Is_Pinned then
                  if Map (Inst.Dst).Hw_Reg /= L then
                     Emit_Inst
                       (Buf, (Op => Op_Addu, Rd => Map (Inst.Dst).Hw_Reg,
                              Rs => L, Rt => R_Zero));
                  end if;
               else
                  Store_VReg (Buf, Layout, Map, L, Inst.Dst);
               end if;
            end;

         when Op_BinOp =>
            case Inst.Bin is
               when Bin_Add | Bin_Sub | Bin_And | Bin_Or | Bin_Xor =>
                  declare
                     L, R : Reg;
                     D    : constant Reg := Dst_Reg (Map, Inst.Dst);
                  begin
                     Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, L);
                     Read_VReg (Buf, Layout, Map, R_T1, Inst.Src2, R);
                     case Inst.Bin is
                        when Bin_Add => Emit_Inst (Buf, (Op => Op_Addu, Rd => D, Rs => L, Rt => R));
                        when Bin_Sub => Emit_Inst (Buf, (Op => Op_Subu, Rd => D, Rs => L, Rt => R));
                        when Bin_And => Emit_Inst (Buf, (Op => Op_And,  Rd => D, Rs => L, Rt => R));
                        when Bin_Or  => Emit_Inst (Buf, (Op => Op_Or,   Rd => D, Rs => L, Rt => R));
                        when others  => Emit_Inst (Buf, (Op => Op_Xor,  Rd => D, Rs => L, Rt => R));
                     end case;
                     if not Map (Inst.Dst).Is_Pinned then
                        Store_VReg (Buf, Layout, Map, D, Inst.Dst);
                     end if;
                  end;

               when Bin_Mul | Bin_UDiv | Bin_URem =>
                  declare
                     L, R : Reg;
                     D    : constant Reg := Dst_Reg (Map, Inst.Dst);
                  begin
                     Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, L);
                     Read_VReg (Buf, Layout, Map, R_T1, Inst.Src2, R);
                     if Inst.Bin = Bin_Mul then
                        Emit_Inst (Buf, (Op => Op_Multu, M_Rs => L, M_Rt => R));
                     else
                        Emit_Inst (Buf, (Op => Op_Divu, M_Rs => L, M_Rt => R));
                     end if;
                     if Inst.Bin = Bin_URem then
                        Emit_Inst (Buf, (Op => Op_Mfhi, H_Rd => D));
                     else
                        Emit_Inst (Buf, (Op => Op_Mflo, H_Rd => D));
                     end if;
                     if not Map (Inst.Dst).Is_Pinned then
                        Store_VReg (Buf, Layout, Map, D, Inst.Dst);
                     end if;
                  end;

               when Bin_Shl | Bin_Lshr =>
                  declare
                     L, R : Reg;
                     D    : constant Reg := Dst_Reg (Map, Inst.Dst);
                  begin
                     Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, L);
                     Read_VReg (Buf, Layout, Map, R_T1, Inst.Src2, R);
                     if Inst.Bin = Bin_Shl then
                        Emit_Inst (Buf, (Op => Op_Sllv, Rd => D, Rs => R, Rt => L));
                     else
                        Emit_Inst (Buf, (Op => Op_Srlv, Rd => D, Rs => R, Rt => L));
                     end if;
                     if not Map (Inst.Dst).Is_Pinned then
                        Store_VReg (Buf, Layout, Map, D, Inst.Dst);
                     end if;
                  end;

               when Bin_SDiv | Bin_SRem =>
                  Load_VReg (Buf, Layout, Map, R_T0, Inst.Src1);
                  Load_VReg (Buf, Layout, Map, R_T1, Inst.Src2);
                  Emit_Signed_Div_Rem (Buf, Want_Rem => Inst.Bin = Bin_SRem);
                  Store_VReg (Buf, Layout, Map, R_T0, Inst.Dst);

               when Bin_Ashr =>
                  --  Branchless arithmetic shift right using only whitelisted ops.
                  Load_VReg (Buf, Layout, Map, R_T0, Inst.Src1);
                  Load_VReg (Buf, Layout, Map, R_T1, Inst.Src2);
                  Emit_Inst (Buf, (Op => Op_Srlv,  Rd => R_T2, Rs => R_T1, Rt => R_T0));
                  Emit_Inst (Buf, (Op => Op_Srl,   S_Rd => R_T3, S_Rt => R_T0, Shamt => 31));
                  Emit_Inst (Buf, (Op => Op_Subu,  Rd => R_T3, Rs => R_Zero, Rt => R_T3));
                  Emit_Inst (Buf, (Op => Op_Addiu, I_Rt => R_T4, I_Rs => R_Zero, Imm16 => 16#FFFF#));
                  Emit_Inst (Buf, (Op => Op_Srlv,  Rd => R_T4, Rs => R_T1, Rt => R_T4));
                  Emit_Inst (Buf, (Op => Op_Nor,   Rd => R_T4, Rs => R_T4, Rt => R_Zero));
                  Emit_Inst (Buf, (Op => Op_And,   Rd => R_T4, Rs => R_T4, Rt => R_T3));
                  Emit_Inst (Buf, (Op => Op_Or,    Rd => R_T0, Rs => R_T2, Rt => R_T4));
                  Store_VReg (Buf, Layout, Map, R_T0, Inst.Dst);
            end case;

         when Op_Cmp =>
            declare
               L, R : Reg;
               D    : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, L);
               Read_VReg (Buf, Layout, Map, R_T1, Inst.Src2, R);
               case Inst.Pred is
                  when Cmp_Eq =>
                     Emit_Inst (Buf, (Op => Op_Xor,   Rd => D, Rs => L, Rt => R));
                     Emit_Inst (Buf, (Op => Op_Sltiu, I_Rt => D, I_Rs => D, Imm16 => 1));
                  when Cmp_Ne =>
                     Emit_Inst (Buf, (Op => Op_Xor,   Rd => D, Rs => L, Rt => R));
                     Emit_Inst (Buf, (Op => Op_Sltu,  Rd => D, Rs => R_Zero, Rt => D));
                  when Cmp_ULt =>
                     Emit_Inst (Buf, (Op => Op_Sltu,  Rd => D, Rs => L, Rt => R));
                  when Cmp_UGt =>
                     Emit_Inst (Buf, (Op => Op_Sltu,  Rd => D, Rs => R, Rt => L));
                  when Cmp_ULe =>
                     Emit_Inst (Buf, (Op => Op_Sltu,  Rd => D, Rs => R, Rt => L));
                     Emit_Inst (Buf, (Op => Op_Xori,  I_Rt => D, I_Rs => D, Imm16 => 1));
                  when Cmp_UGe =>
                     Emit_Inst (Buf, (Op => Op_Sltu,  Rd => D, Rs => L, Rt => R));
                     Emit_Inst (Buf, (Op => Op_Xori,  I_Rt => D, I_Rs => D, Imm16 => 1));
                  when Cmp_SLt =>
                     Emit_Inst (Buf, (Op => Op_Slt,   Rd => D, Rs => L, Rt => R));
                  when Cmp_SGt =>
                     Emit_Inst (Buf, (Op => Op_Slt,   Rd => D, Rs => R, Rt => L));
                  when Cmp_SLe =>
                     Emit_Inst (Buf, (Op => Op_Slt,   Rd => D, Rs => R, Rt => L));
                     Emit_Inst (Buf, (Op => Op_Xori,  I_Rt => D, I_Rs => D, Imm16 => 1));
                  when Cmp_SGe =>
                     Emit_Inst (Buf, (Op => Op_Slt,   Rd => D, Rs => L, Rt => R));
                     Emit_Inst (Buf, (Op => Op_Xori,  I_Rt => D, I_Rs => D, Imm16 => 1));
               end case;
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Layout, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Cast =>
            declare
               V : Reg;
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, V);
               case Inst.Cast is
                  when Cast_ZExt8 | Cast_Trunc8 =>
                     Emit_Inst (Buf, (Op => Op_Andi, I_Rt => D, I_Rs => V, Imm16 => 16#00FF#));
                  when Cast_ZExt16 | Cast_Trunc16 =>
                     Emit_Inst (Buf, (Op => Op_Andi, I_Rt => D, I_Rs => V, Imm16 => 16#FFFF#));
                  when Cast_SExt8 =>
                     Emit_Inst (Buf, (Op => Op_Andi,  I_Rt => D, I_Rs => V, Imm16 => 16#00FF#));
                     Emit_Inst (Buf, (Op => Op_Xori,  I_Rt => D, I_Rs => D, Imm16 => 16#0080#));
                     Emit_Inst (Buf, (Op => Op_Addiu, I_Rt => D, I_Rs => D, Imm16 => 16#FF80#));
                  when Cast_SExt16 =>
                     Emit_Inst (Buf, (Op => Op_Andi,  I_Rt => D, I_Rs => V, Imm16 => 16#FFFF#));
                     Emit_Inst (Buf, (Op => Op_Xori,  I_Rt => D, I_Rs => D, Imm16 => 16#8000#));
                     Emit_Inst (Buf, (Op => Op_Addiu, I_Rt => D, I_Rs => D, Imm16 => 16#8000#));
                  when Cast_Bitcast32 =>
                     if D /= V then
                        Emit_Inst (Buf, (Op => Op_Addu, Rd => D, Rs => V, Rt => R_Zero));
                     end if;
               end case;
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Layout, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Frame_Addr =>
            declare
               Off_U32 : constant U32 := U32 (Layout.Slot_Offs (Inst.Slot)) + Inst.Imm;
               D       : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Emit_Imm32 (Buf, R_T1, Off_U32);
               Emit_Inst (Buf, (Op => Op_Addu, Rd => D, Rs => R_FP, Rt => R_T1));
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Layout, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Global_Addr =>
            if Map (Inst.Dst).Is_Pinned then
               Emit_Imm32 (Buf, Map (Inst.Dst).Hw_Reg, M.Globals (Inst.Global).Addr + Inst.Imm);
            else
               Emit_Imm32 (Buf, R_T0, M.Globals (Inst.Global).Addr + Inst.Imm);
               Store_VReg (Buf, Layout, Map, R_T0, Inst.Dst);
            end if;

         when Op_Ptr_Add =>
            declare
               L, R : Reg;
               D    : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, L);
               Read_VReg (Buf, Layout, Map, R_T1, Inst.Src2, R);
               Emit_Inst (Buf, (Op => Op_Addu, Rd => D, Rs => L, Rt => R));
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Layout, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Load =>
            declare
               A : Reg;
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Layout, Map, R_T1, Inst.Src1, A);
               case Inst.Width is
                  when Width_8  => Emit_Inst (Buf, (Op => Op_Lbu, I_Rt => D, I_Rs => A, Imm16 => 0));
                  when Width_16 => Emit_Inst (Buf, (Op => Op_Lhu, I_Rt => D, I_Rs => A, Imm16 => 0));
                  when Width_32 => Emit_Inst (Buf, (Op => Op_Lw,  I_Rt => D, I_Rs => A, Imm16 => 0));
               end case;
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Layout, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Store =>
            declare
               A, V : Reg;
            begin
               Read_VReg (Buf, Layout, Map, R_T1, Inst.Src1, A);
               Read_VReg (Buf, Layout, Map, R_T0, Inst.Src2, V);
               case Inst.Width is
                  when Width_8  => Emit_Inst (Buf, (Op => Op_Sb, I_Rt => V, I_Rs => A, Imm16 => 0));
                  when Width_16 => Emit_Inst (Buf, (Op => Op_Sh, I_Rt => V, I_Rs => A, Imm16 => 0));
                  when Width_32 => Emit_Inst (Buf, (Op => Op_Sw, I_Rt => V, I_Rs => A, Imm16 => 0));
               end case;
            end;

         when Op_Call =>
            for K in Param_Index loop
               pragma Loop_Invariant (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
               if K < Inst.Arg_Count then
                  if K < 4 then
                     Load_VReg (Buf, Layout, Map, Reg (Natural (R_A0) + K), Inst.Args (K));
                  else
                     --  Stack parameter K is passed at 16($sp) + 4*(K-4)
                     --  inside the caller's reserved outgoing area.
                     declare
                        V : Reg;
                     begin
                        Read_VReg (Buf, Layout, Map, R_T0, Inst.Args (K), V);
                        Emit_Inst
                          (Buf,
                           (Op => Op_Sw, I_Rt => V, I_Rs => R_SP,
                            Imm16 => U16 (Out_Arg_Offset + 4 * (K - 4))));
                     end;
                  end if;
               end if;
            end loop;
            declare
               Target_Addr : constant U32 :=
                 (if Pass = 2 then Base_Addr + U32 (Func_Offsets (Inst.Callee)) else Base_Addr);
               Target26    : constant U26 := U26 (Shift_Right (Target_Addr, 2) and 16#03FF_FFFF#);
            begin
               Emit_Ctrl_With_Nop (Buf, (Op => Op_Jal, Target => Target26));
            end;
            if Inst.Has_Dst then
               Store_VReg (Buf, Layout, Map, R_V0, Inst.Dst);
            end if;

         when Op_Barrier =>
            if Inst.Barrier = Barrier_MMIO then
               Emit_Inst (Buf, (Op => Op_Sync));
            end if;

         when Op_Sys_Read =>
            declare
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               case Inst.Sys_Reg is
                  when Sys_TX_Status => Emit_Inst (Buf, (Op => Op_Mfc0, C_Rt => D, C_Reg => CP0_Status));
                  when Sys_TX_Cause  => Emit_Inst (Buf, (Op => Op_Mfc0, C_Rt => D, C_Reg => CP0_Cause));
                  when Sys_TX_EPC    => Emit_Inst (Buf, (Op => Op_Mfc0, C_Rt => D, C_Reg => CP0_EPC));
                  when Sys_TX_SSCR   => Emit_Inst (Buf, (Op => Op_Mfc0, C_Rt => D, C_Reg => CP0_SSCR));
                  when Sys_TX_IER    => Emit_Inst (Buf, (Op => Op_Mfc0, C_Rt => D, C_Reg => CP0_IER));
                  when others        => Status := Codegen_Unsupported_Target_Op;
               end case;
               if Status = Codegen_OK and then not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Layout, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Sys_Write =>
            declare
               V : Reg;
            begin
               Read_VReg (Buf, Layout, Map, R_T0, Inst.Src1, V);
               case Inst.Sys_Reg is
                  when Sys_TX_Status => Emit_Mtc0_With_Hazard (Buf, V, CP0_Status);
                  when Sys_TX_Cause  => Emit_Mtc0_With_Hazard (Buf, V, CP0_Cause);
                  when Sys_TX_EPC    => Emit_Mtc0_With_Hazard (Buf, V, CP0_EPC);
                  when Sys_TX_SSCR   =>
                     --  A bank switch can invalidate the active stack frame.
                     Status := Codegen_Unsupported_Target_Op;
                  when Sys_TX_IER    => Emit_Mtc0_With_Hazard (Buf, V, CP0_IER);
                  when others        => Status := Codegen_Unsupported_Target_Op;
               end case;
            end;

         when Op_Sys_Ctrl =>
            case Inst.Cpu_Ctrl is
               when Ctrl_TX_DI   =>
                  Emit_Inst (Buf, (Op => Op_Mfc0,  C_Rt => R_T0, C_Reg => CP0_Status));
                  Emit_Inst (Buf, (Op => Op_Addiu, I_Rt => R_T1, I_Rs => R_Zero, Imm16 => 16#FFFE#));
                  Emit_Inst (Buf, (Op => Op_And,   Rd => R_T0, Rs => R_T0, Rt => R_T1));
                  Emit_Mtc0_With_Hazard (Buf, R_T0, CP0_Status);
               when Ctrl_TX_EI   =>
                  Emit_Inst (Buf, (Op => Op_Mfc0,  C_Rt => R_T0, C_Reg => CP0_Status));
                  Emit_Inst (Buf, (Op => Op_Ori,  I_Rt => R_T0, I_Rs => R_T0, Imm16 => 16#0001#));
                  Emit_Mtc0_With_Hazard (Buf, R_T0, CP0_Status);
               when Ctrl_TX_Eret =>
                  --  An interrupt return needs an entry convention that owns the frame.
                  Status := Codegen_Unsupported_Target_Op;
               when Ctrl_TX_Wait =>
                  Emit_Inst (Buf, (Op => Op_Sync));
                  Emit_Inst (Buf, (Op => Op_Wait));
               when others       => Status := Codegen_Unsupported_Target_Op;
            end case;
      end case;
   end Emit_Instruction;

   procedure Emit_Terminator
     (F             : IR_Function;
      Term          : Terminator;
      Layout        : Frame_Layout;
      Map           : VReg_Map_Array;
      Block_Offsets : Block_Offset_Array;
      Pass          : Positive;
      Buf           : in out Code_Buffer;
      Status        : in out Codegen_Status)
   with
     Pre  => Is_Valid_Terminator (F, Term)
       and then Layout.OK
       and then Layout.Frame_Size >= Arg_Home_Bytes + 8
       and then Layout.Frame_Size <= Max_Frame_Bytes
       and then Arg_Home_Bytes + F.VReg_Count * 4 <= Max_Frame_Bytes
       and then Layout.FP_Save = Layout.Frame_Size - 8
       and then Layout.RA_Save = Layout.Frame_Size - 4
       and then (for all B in Block_Id => Block_Offsets (B) mod 4 = 0)
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      case Term.Kind is
         when Term_Jump =>
            Emit_Branch_Delta
              (Buf, Op_Beq, R_Zero, R_Zero, Pass, Block_Offsets (Term.True_BB), Status);

         when Term_Branch =>
            declare
               C : Reg;
            begin
               Read_VReg (Buf, Layout, Map, R_T0, Term.Cond, C);
               Emit_Branch_Delta
                 (Buf, Op_Bne, C, R_Zero, Pass, Block_Offsets (Term.True_BB), Status);
            end;
            Emit_Branch_Delta
              (Buf, Op_Beq, R_Zero, R_Zero, Pass, Block_Offsets (Term.False_BB), Status);

         when Term_Ret =>
            if Term.Has_Val then
               Load_VReg (Buf, Layout, Map, R_V0, Term.Ret_Val);
            end if;
            --  Restore the callee-saved pinned VRegs after the return value
            --  has been read into $v0.
            for V in VReg_Id loop
               pragma Loop_Invariant
                 (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
               if V < F.VReg_Count and then Map (V).Is_Pinned then
                  Emit_Inst
                    (Buf,
                     (Op    => Op_Lw,
                      I_Rt  => Map (V).Hw_Reg,
                      I_Rs  => R_FP,
                      Imm16 => U16 (Arg_Home_Bytes + V * 4)));
               end if;
            end loop;
            Emit_Inst (Buf, (Op => Op_Lw, I_Rt => R_FP, I_Rs => R_SP, Imm16 => U16 (Layout.FP_Save)));
            Emit_Inst (Buf, (Op => Op_Lw, I_Rt => R_RA, I_Rs => R_SP, Imm16 => U16 (Layout.RA_Save)));
            Emit_Inst (Buf, (Op => Op_Addiu, I_Rt => R_SP, I_Rs => R_SP, Imm16 => U16 (Layout.Frame_Size)));
            Emit_Ctrl_With_Nop (Buf, (Op => Op_Jr, H_Rs => R_RA));
      end case;
   end Emit_Terminator;

   procedure Emit_Function
     (M            : IR_Module;
      Fi           : Func_Id;
      Layout       : Frame_Layout;
      Map          : VReg_Map_Array;
      Base_Addr    : U32;
      Func_Offsets : Func_Offset_Array;
      Block_Offs   : in out Block_Offset_Array;
      Pass         : Positive;
      Buf          : in out Code_Buffer;
      Status       : in out Codegen_Status)
   with
     Pre  => Is_Valid_Module (M)
       and then Fi < M.Func_Count
       and then Layout.OK
       and then Layout.Frame_Size >= Arg_Home_Bytes + 8
       and then Layout.Frame_Size <= Max_Frame_Bytes
       and then Arg_Home_Bytes + M.Funcs (Fi).VReg_Count * 4 <= Max_Frame_Bytes
       and then Layout.FP_Save = Layout.Frame_Size - 8
       and then Layout.RA_Save = Layout.Frame_Size - 4
       and then (for all B in Block_Id => Block_Offs (B) mod 4 = 0)
       and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0
       and then Buf.Len >= Buf.Len'Old
       and then (for all B in Block_Id => Block_Offs (B) mod 4 = 0)
   is
      F : IR_Function renames M.Funcs (Fi);
   begin
      --  Prologue
      Emit_Inst
        (Buf,
         (Op    => Op_Addiu,
          I_Rt  => R_SP,
          I_Rs  => R_SP,
          Imm16 => To_Imm16_Signed (-Layout.Frame_Size)));
      Emit_Inst (Buf, (Op => Op_Sw, I_Rt => R_RA, I_Rs => R_SP, Imm16 => U16 (Layout.RA_Save)));
      Emit_Inst (Buf, (Op => Op_Sw, I_Rt => R_FP, I_Rs => R_SP, Imm16 => U16 (Layout.FP_Save)));
      Emit_Inst (Buf, (Op => Op_Addu, Rd => R_FP, Rs => R_SP, Rt => R_Zero));

      --  Save the incoming values of the pinned callee-saved VRegs into their
      --  (now unused) VReg stack slots before the parameter spill can reuse
      --  those registers.
      for V in VReg_Id loop
         pragma Loop_Invariant (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if V < F.VReg_Count and then Map (V).Is_Pinned then
            Emit_Inst
              (Buf,
               (Op    => Op_Sw,
                I_Rt  => Map (V).Hw_Reg,
                I_Rs  => R_FP,
                Imm16 => U16 (Arg_Home_Bytes + V * 4)));
         end if;
      end loop;

      for P in Param_Index loop
         pragma Loop_Invariant (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if P < F.Param_Count then
            if P < 4 then
               Store_VReg (Buf, Layout, Map, Reg (Natural (R_A0) + P), P);
            else
               --  The caller placed stack parameters at 16(SP_caller).. and
               --  the prologue made $sp == $fp == SP_caller - Frame_Size.
               --  Frame_Size + 28 stays below 2**15 by the layout bound.
               Emit_Inst
                 (Buf,
                  (Op => Op_Lw, I_Rt => R_T0, I_Rs => R_SP,
                   Imm16 => U16 (Layout.Frame_Size + Out_Arg_Offset + 4 * (P - 4))));
               Store_VReg (Buf, Layout, Map, R_T0, P);
            end if;
         end if;
      end loop;

      for Bi in Block_Id loop
         pragma Loop_Invariant (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         pragma Loop_Invariant (for all B in Block_Id => Block_Offs (B) mod 4 = 0);
         if Bi < F.Block_Count then
            if Pass = 1 then
               Block_Offs (Bi) := Buf.Len;
            end if;
            declare
               Blk : Basic_Block renames F.Blocks (Bi);
            begin
               for Off in Inst_Index loop
                  pragma Loop_Invariant (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
                  if Off < Blk.Inst_Count then
                     Lemma_Valid_Block_Instruction (M, Fi, Bi, Off);
                     Emit_Instruction
                       (M, F, F.Insts (Blk.First_Inst + Off),
                        Layout, Map, Base_Addr, Func_Offsets, Pass, Buf, Status);
                  end if;
               end loop;
               Emit_Terminator
                 (F, Blk.Term, Layout, Map, Block_Offs, Pass, Buf, Status);
            end;
         end if;
      end loop;
   end Emit_Function;

   procedure Emit_Bne_Back
     (Buf        : in out Code_Buffer;
      Rs         : Reg;
      Words_Back : Natural)
   with
     Pre  => Words_Back in 1 .. 32_768 and then Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
      Off16 : constant U16 := To_Imm16_Signed (-Integer (Words_Back));
   begin
      Emit_Ctrl_With_Nop
        (Buf, (Op => Op_Bne, B_Rs => Rs, B_Rt => R_Zero, B_Off => Off16));
   end Emit_Bne_Back;

   --  Compact whitelisted startup stub:
   --    1. save $ra in an 8-byte aligned frame,
   --    2. copy each initialized non-volatile global byte-by-byte from the
   --       .rodata/.data load image,
   --    3. zero each non-volatile .bss global (volatile MMIO is untouched),
   --    4. call function 0 (arguments stay in $a0..$a3) and return its $v0.
   procedure Emit_Startup
     (M         : IR_Module;
      L         : Image_Layout;
      Base_Addr : U32;
      Entry_Off : Natural;
      Buf       : in out Code_Buffer)
   with
     Pre  => Is_Valid_Module (M)
       and then Is_Coherent_Layout (M, L)
       and then L.Code_Base = Base_Addr
       and then Entry_Off <= L.Code_Size
       and then Entry_Off mod 4 = 0
       and then Buf.Len mod 4 = 0
       and then not Buf.Overflow,
     Post => Buf.Len mod 4 = Buf.Len'Old mod 4
       and then Buf.Len >= Buf.Len'Old
   is
   begin
      Emit_Inst
        (Buf, (Op => Op_Addiu, I_Rt => R_SP, I_Rs => R_SP, Imm16 => 16#FFF8#));
      Emit_Inst
        (Buf, (Op => Op_Sw, I_Rt => R_RA, I_Rs => R_SP, Imm16 => 0));

      for G in Global_Id loop
         pragma Loop_Invariant
           (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if G < M.Global_Count then
            if Needs_Init_Copy (M.Globals (G)) then
               Emit_Imm32 (Buf, R_T0, Rom_Addr (L, G));
               Emit_Imm32 (Buf, R_T1, M.Globals (G).Addr);
               Emit_Imm32 (Buf, R_T2, U32 (M.Globals (G).Init_Size));
               Emit_Inst
                 (Buf, (Op => Op_Lbu, I_Rt => R_T3, I_Rs => R_T0, Imm16 => 0));
               Emit_Inst
                 (Buf, (Op => Op_Sb, I_Rt => R_T3, I_Rs => R_T1, Imm16 => 0));
               Emit_Inst
                 (Buf, (Op => Op_Addiu, I_Rt => R_T0, I_Rs => R_T0, Imm16 => 1));
               Emit_Inst
                 (Buf, (Op => Op_Addiu, I_Rt => R_T1, I_Rs => R_T1, Imm16 => 1));
               Emit_Inst
                 (Buf, (Op => Op_Addiu, I_Rt => R_T2, I_Rs => R_T2,
                        Imm16 => 16#FFFF#));
               Emit_Bne_Back (Buf, R_T2, 6);
            end if;
            if Needs_Zero (M.Globals (G)) then
               Emit_Imm32 (Buf, R_T1, L.Bss_Addr (G));
               Emit_Imm32 (Buf, R_T2, L.Bss_Size (G));
               Emit_Inst
                 (Buf, (Op => Op_Sb, I_Rt => R_Zero, I_Rs => R_T1, Imm16 => 0));
               Emit_Inst
                 (Buf, (Op => Op_Addiu, I_Rt => R_T1, I_Rs => R_T1, Imm16 => 1));
               Emit_Inst
                 (Buf, (Op => Op_Addiu, I_Rt => R_T2, I_Rs => R_T2,
                        Imm16 => 16#FFFF#));
               Emit_Bne_Back (Buf, R_T2, 4);
            end if;
         end if;
      end loop;

      declare
         Target_Addr : constant U32 := Base_Addr + U32 (Entry_Off);
         Target26    : constant U26 :=
           U26 (Shift_Right (Target_Addr, 2) and 16#03FF_FFFF#);
      begin
         Emit_Ctrl_With_Nop (Buf, (Op => Op_Jal, Target => Target26));
      end;

      Emit_Inst
        (Buf, (Op => Op_Lw, I_Rt => R_RA, I_Rs => R_SP, Imm16 => 0));
      Emit_Inst
        (Buf, (Op => Op_Addiu, I_Rt => R_SP, I_Rs => R_SP, Imm16 => 8));
      Emit_Ctrl_With_Nop (Buf, (Op => Op_Jr, H_Rs => R_RA));
   end Emit_Startup;

   procedure Compile_Module
     (M            : IR_Module;
      Base_Addr    : U32;
      Out_Buf      : out Code_Buffer;
      Func_Offsets : out Func_Offset_Array;
      Status       : out Codegen_Status)
   is
      Block_Offs : Module_Block_Offsets := (others => (others => 0));
      Layouts    : array (Func_Id) of Frame_Layout := (others => <>);
      Maps       : array (Func_Id) of VReg_Map_Array;
      Pass_Buf   : Code_Buffer;
      Verified   : constant Verify_Result := Verify_Module (M);
   begin
      Reset (Out_Buf);
      Func_Offsets := (others => 0);

      if (Base_Addr and 3) /= 0
        or else (Base_Addr and 16#0FFF_FFFF#) > 16#0FFF_FFFF# - U32 (Max_Code_Bytes)
      then
         Status := Codegen_Bad_Base_Addr;
         return;
      end if;

      if not Verified.OK then
         Status := (if Verified.Err = Err_Recursion_Detected
                    then Codegen_Recursive_Call else Codegen_Invalid_Module);
         return;
      end if;
      for G in Global_Id loop
         if G < M.Global_Count and then M.Globals (G).Has_Init then
            Status := Codegen_Initialized_Globals_Unsupported;
            return;
         end if;
      end loop;

      for Fi in Func_Id loop
         pragma Loop_Invariant
           (for all K in Func_Id =>
              (if K < Fi and then K < M.Func_Count then
                 Layouts (K).OK
                 and then Layouts (K).Frame_Size >= Arg_Home_Bytes + 8
                 and then Layouts (K).Frame_Size <= Max_Frame_Bytes
                 and then Arg_Home_Bytes + M.Funcs (K).VReg_Count * 4 <= Max_Frame_Bytes
                 and then Layouts (K).FP_Save = Layouts (K).Frame_Size - 8
                 and then Layouts (K).RA_Save = Layouts (K).Frame_Size - 4));
         if Fi < M.Func_Count then
            Compute_Layout (M.Funcs (Fi), Layouts (Fi));
            if not Layouts (Fi).OK then
               Status := Codegen_Frame_Too_Large;
               return;
            end if;
            Allocate_Regs (M.Funcs (Fi), Maps (Fi));
         end if;
      end loop;

      --  Pass 1: compute function and basic-block byte offsets.
      Reset (Pass_Buf);
      Status := Codegen_OK;
      for Fi in Func_Id loop
         pragma Loop_Invariant (Pass_Buf.Len mod 4 = 0);
         pragma Loop_Invariant
           (for all K in Func_Id =>
              Func_Offsets (K) mod 4 = 0
              and then (for all B in Block_Id => Block_Offs (K) (B) mod 4 = 0));
         if Fi < M.Func_Count then
            Func_Offsets (Fi) := Pass_Buf.Len;
            Emit_Function
              (M, Fi, Layouts (Fi), Maps (Fi), Base_Addr, Func_Offsets,
               Block_Offs (Fi), 1, Pass_Buf, Status);
         end if;
      end loop;
      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;

      --  Pass 2: emit final machine code with resolved branch and call targets.
      Reset (Pass_Buf);
      Status := Codegen_OK;
      for Fi in Func_Id loop
         pragma Loop_Invariant (Pass_Buf.Len mod 4 = 0);
         pragma Loop_Invariant
           (for all K in Func_Id =>
              (if K < Fi and then K < M.Func_Count then
                 Func_Offsets (K) < Pass_Buf.Len));
         if Fi < M.Func_Count then
            Emit_Function
              (M, Fi, Layouts (Fi), Maps (Fi), Base_Addr, Func_Offsets,
               Block_Offs (Fi), 2, Pass_Buf, Status);
            if Func_Offsets (Fi) >= Pass_Buf.Len then
               Status := Codegen_Buffer_Overflow;
               return;
            end if;
         end if;
      end loop;

      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;

      if not Audit_TX19A_Code (Pass_Buf) then
         Status := Codegen_Audit_Failed;
         return;
      end if;

      Out_Buf := Pass_Buf;
   end Compile_Module;

   procedure Compile_Image
     (M            : IR_Module;
      Base_Addr    : U32;
      Out_Buf      : out Code_Buffer;
      Func_Offsets : out Func_Offset_Array;
      Layout       : out Image_Layout;
      Status       : out Codegen_Status)
   is
      Block_Offs : Module_Block_Offsets := (others => (others => 0));
      Layouts    : array (Func_Id) of Frame_Layout := (others => <>);
      Maps       : array (Func_Id) of VReg_Map_Array;
      Size_Layout : Image_Layout;
      Pass_Buf    : Code_Buffer;
      Pass_1_Len  : Natural;
      Verified    : constant Verify_Result := Verify_Module (M);
   begin
      Reset (Out_Buf);
      Func_Offsets := (others => 0);
      Layout := (others => <>);

      if (Base_Addr and 3) /= 0
        or else Base_Addr > U32'Last - U32 (Max_Code_Bytes)
      then
         Status := Codegen_Bad_Base_Addr;
         return;
      end if;

      if not Verified.OK then
         Status := (if Verified.Err = Err_Recursion_Detected
                    then Codegen_Recursive_Call else Codegen_Invalid_Module);
         return;
      end if;

      for Fi in Func_Id loop
         pragma Loop_Invariant
           (for all K in Func_Id =>
              (if K < Fi and then K < M.Func_Count then
                 Layouts (K).OK
                 and then Layouts (K).Frame_Size >= Arg_Home_Bytes + 8
                 and then Layouts (K).Frame_Size <= Max_Frame_Bytes
                 and then Arg_Home_Bytes + M.Funcs (K).VReg_Count * 4 <= Max_Frame_Bytes
                 and then Layouts (K).FP_Save = Layouts (K).Frame_Size - 8
                 and then Layouts (K).RA_Save = Layouts (K).Frame_Size - 4));
         if Fi < M.Func_Count then
            Compute_Layout (M.Funcs (Fi), Layouts (Fi));
            if not Layouts (Fi).OK then
               Status := Codegen_Frame_Too_Large;
               return;
            end if;
            Allocate_Regs (M.Funcs (Fi), Maps (Fi));
         end if;
      end loop;

      --  A sizing layout with no code yet still exposes the exact set of
      --  initialized and zeroed globals, so the pass-1 stub has the final size.
      Compute_Layout (M, Base_Addr, 0, Size_Layout);
      if not Size_Layout.OK then
         Status := Codegen_Image_Too_Large;
         return;
      end if;

      --  Pass 1: compute function and basic-block byte offsets after the stub.
      Reset (Pass_Buf);
      Status := Codegen_OK;
      Emit_Startup (M, Size_Layout, Base_Addr, 0, Pass_Buf);
      for Fi in Func_Id loop
         pragma Loop_Invariant (Pass_Buf.Len mod 4 = 0);
         pragma Loop_Invariant
           (for all K in Func_Id =>
              Func_Offsets (K) mod 4 = 0
              and then (for all B in Block_Id => Block_Offs (K) (B) mod 4 = 0));
         if Fi < M.Func_Count then
            Func_Offsets (Fi) := Pass_Buf.Len;
            Emit_Function
              (M, Fi, Layouts (Fi), Maps (Fi), Base_Addr, Func_Offsets,
               Block_Offs (Fi), 1, Pass_Buf, Status);
         end if;
      end loop;
      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      Pass_1_Len := Pass_Buf.Len;

      Compute_Layout (M, Base_Addr, Pass_1_Len, Layout);
      if not Layout.OK then
         Status := Codegen_Image_Too_Large;
         return;
      end if;
      Layout.Entry_Offset := Func_Offsets (0);

      --  Pass 2: emit the final stub with resolved section addresses and then
      --  the functions with resolved call targets.
      if Layout.Entry_Offset > Layout.Code_Size then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Reset (Pass_Buf);
      Status := Codegen_OK;
      Emit_Startup (M, Layout, Base_Addr, Layout.Entry_Offset, Pass_Buf);
      if Pass_Buf.Len /= Layout.Entry_Offset then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      for Fi in Func_Id loop
         pragma Loop_Invariant (Pass_Buf.Len mod 4 = 0);
         pragma Loop_Invariant
           (for all K in Func_Id =>
              (if K < Fi and then K < M.Func_Count then
                 Func_Offsets (K) < Pass_Buf.Len));
         if Fi < M.Func_Count then
            if Func_Offsets (Fi) /= Pass_Buf.Len then
               Status := Codegen_Audit_Failed;
               return;
            end if;
            Emit_Function
              (M, Fi, Layouts (Fi), Maps (Fi), Base_Addr, Func_Offsets,
               Block_Offs (Fi), 2, Pass_Buf, Status);
            if Status /= Codegen_OK then
               return;
            end if;
            if Func_Offsets (Fi) >= Pass_Buf.Len then
               Status := Codegen_Buffer_Overflow;
               return;
            end if;
         end if;
      end loop;

      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      if Pass_Buf.Len /= Pass_1_Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if not Audit_TX19A_Code (Pass_Buf) then
         Status := Codegen_Audit_Failed;
         return;
      end if;

      Assemble (M, Pass_Buf, Layout, Out_Buf);
      if not Safe_TX19A_Prefix (Out_Buf, Layout.Code_Size) then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Status := Codegen_OK;
   end Compile_Image;

   procedure Emit_ISR_Header (Buf : in out Code_Buffer; Target_Addr : U32)
   with
     Pre  => Buf.Len mod 4 = 0 and then Target_Addr mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
      Target26 : constant U26 :=
        U26 (Shift_Right (Target_Addr, 2) and 16#03FF_FFFF#);
   begin
      Emit_Inst
        (Buf,
         (Op    => Op_Addiu,
          I_Rt  => R_SP,
          I_Rs  => R_SP,
          Imm16 => To_Imm16_Signed (-Save_Bytes)));
      for I in Saved_Index loop
         pragma Loop_Invariant
           (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         Emit_Inst
           (Buf,
            (Op    => Op_Sw,
             I_Rt  => Saved_Regs (I),
             I_Rs  => R_SP,
             Imm16 => U16 (4 * (I - Saved_Index'First))));
      end loop;
      Emit_Ctrl_With_Nop (Buf, (Op => Op_Jal, Target => Target26));
   end Emit_ISR_Header;

   procedure Emit_ISR_Trailer (Buf : in out Code_Buffer)
   with
     Pre  => Buf.Len mod 4 = 0,
     Post => Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      for I in Saved_Index loop
         pragma Loop_Invariant
           (Buf.Len mod 4 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         Emit_Inst
           (Buf,
            (Op    => Op_Lw,
             I_Rt  => Saved_Regs (I),
             I_Rs  => R_SP,
             Imm16 => U16 (4 * (I - Saved_Index'First))));
      end loop;
      Emit_Inst
        (Buf,
         (Op    => Op_Addiu,
          I_Rt  => R_SP,
          I_Rs  => R_SP,
          Imm16 => U16 (Save_Bytes)));
      --  ERET is not a branch and has no delay slot.
      Emit_Inst (Buf, (Op => Op_Eret));
   end Emit_ISR_Trailer;

   procedure Compile_ISR_Wrapper
     (M              : IR_Module;
      Handler        : Func_Id;
      Base_Addr      : U32;
      Out_Buf        : out Code_Buffer;
      Handler_Offset : out Natural;
      Status         : out Codegen_Status)
   is
      Layout       : Frame_Layout;
      Map          : VReg_Map_Array;
      Block_Offs   : Block_Offset_Array := (others => 0);
      Func_Offsets : constant Func_Offset_Array := (others => 0);
      Pass_Buf     : Code_Buffer;
      Header_Len   : Natural;
      Handler_Off  : Natural;
      Pass_1_Len   : Natural;
   begin
      Reset (Out_Buf);
      Handler_Offset := 0;

      if (Base_Addr and 3) /= 0
        or else Base_Addr > U32'Last - U32 (Max_Code_Bytes)
      then
         Status := Codegen_Bad_Base_Addr;
         return;
      end if;
      if not Is_Valid_Module (M) then
         Status := Codegen_Invalid_Module;
         return;
      end if;
      if not Is_ISR_Handler (M, Handler) then
         Status := Codegen_Bad_ISR_Handler;
         return;
      end if;

      Compute_Layout (M.Funcs (Handler), Layout);
      if not Layout.OK then
         Status := Codegen_Frame_Too_Large;
         return;
      end if;
      Allocate_Regs (M.Funcs (Handler), Map);

      --  Pass 1: [saves + JAL][restores + ERET][handler]. The JAL returns to
      --  the trailer because its delay-slot continuation starts there.
      Reset (Pass_Buf);
      Emit_ISR_Header (Pass_Buf, Base_Addr);
      Header_Len := Pass_Buf.Len;
      Emit_ISR_Trailer (Pass_Buf);
      Handler_Off := Pass_Buf.Len;
      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Header_Len /= ISR_Header_Bytes or else Handler_Off /= ISR_Handler_Off then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Status := Codegen_OK;
      Emit_Function
        (M, Handler, Layout, Map, Base_Addr, Func_Offsets,
         Block_Offs, 1, Pass_Buf, Status);
      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      Pass_1_Len := Pass_Buf.Len;

      --  JAL only reaches the current 256 MiB region.
      if (Base_Addr + U32 (Handler_Off)) / 16#1000_0000#
        /= Base_Addr / 16#1000_0000#
      then
         Status := Codegen_Bad_Base_Addr;
         return;
      end if;

      --  Pass 2: resolve the handler target and re-emit the identical layout.
      Reset (Pass_Buf);
      Emit_ISR_Header (Pass_Buf, Base_Addr + U32 (Handler_Off));
      if Pass_Buf.Len /= Header_Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Emit_ISR_Trailer (Pass_Buf);
      if Pass_Buf.Len /= Handler_Off then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Status := Codegen_OK;
      Emit_Function
        (M, Handler, Layout, Map, Base_Addr, Func_Offsets,
         Block_Offs, 2, Pass_Buf, Status);
      if Pass_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      if Pass_Buf.Len /= Pass_1_Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if Pass_Buf.Len <= Handler_Off then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if Block_Offs (0) <= Handler_Off or else Block_Offs (0) >= Pass_Buf.Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if not Audit_TX19A_Code (Pass_Buf) then
         Status := Codegen_Audit_Failed;
         return;
      end if;

      Out_Buf        := Pass_Buf;
      Handler_Offset := Handler_Off;
      Status         := Codegen_OK;
   end Compile_ISR_Wrapper;

end Rujitsu_TX19A_Codegen;
