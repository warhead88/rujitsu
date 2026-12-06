with Interfaces;
use type Interfaces.Integer_64;

with Rujitsu_FR80_ISA; use Rujitsu_FR80_ISA;

package body Rujitsu_FR80_Codegen with SPARK_Mode is

   R0  : constant Reg := 0;
   R1  : constant Reg := 1;
   R2  : constant Reg := 2;
   R3  : constant Reg := 3;
   R4  : constant Reg := 4;
   R8  : constant Reg := 8;
   R9  : constant Reg := 9;
   R10 : constant Reg := 10;
   R12 : constant Reg := 12;
   R13 : constant Reg := 13;
   R14 : constant Reg := 14;
   R15 : constant Reg := 15;

   type Slot_Offset_Array is array (Slot_Id) of Natural;
   type Block_Offset_Array is array (Block_Id) of Natural;
   type Module_Block_Offsets is array (Func_Id) of Block_Offset_Array;

   --  Stage A outgoing argument area at 0($sp)..12($sp): it sits below the
   --  local area so a call never overlaps live slots or virtual registers.
   Out_Arg_Bytes : constant := 4 * (Max_Params - 4);

   --  Caller-saved registers saved by the Stage A interrupt entry.
   subtype Saved_Index is Natural range 1 .. 10;
   type Saved_Reg_Array is array (Saved_Index) of Reg;
   Saved_Regs : constant Saved_Reg_Array := (0, 1, 2, 3, 4, 5, 6, 7, 12, 13);
   Save_Reserve : constant := 11;  --  10 registers + one alignment word

   --  Deterministic Stage A vector layout: [save + CALL][restore + RETI][handler].
   ISR_Header_Bytes  : constant := 2 + 2 + 2 * Saved_Regs'Length + 6 + 2;
   ISR_Trailer_Bytes : constant := 2 * Saved_Regs'Length + 2 + 2 + 2;
   ISR_Handler_Off   : constant := ISR_Header_Bytes + ISR_Trailer_Bytes;

   type Frame_Layout is record
      OK           : Boolean           := False;
      Body_Bytes   : Natural           := 0;
      Locals_Bytes : Natural           := 0;
      Slot_Offs    : Slot_Offset_Array := (others => 0);
   end record;

   --  Stage B hot-VReg allocation. The four FR80 caller-saved-scratch but
   --  callee-saved ABI registers r8..r11 hold the hottest virtual registers.
   --  Their incoming values are saved in the (otherwise unused) stack slots
   --  of the pinned VRegs, so Body_Bytes and every stack-argument offset are
   --  unchanged.
   Max_Pinned : constant := 4;
   --  Pinning costs one callee-saved save and one restore; only VRegs that
   --  are touched at least this often can shrink the code.
   Min_Pin_Weight : constant := 3;
   --  Worst-case hotness: Max_Insts instructions with at most 8 call args
   --  plus one destination, one parameter point and one terminator point.
   Weight_Bound : constant := 4_096;
   subtype Pin_Index is Natural range 1 .. Max_Pinned;

   function Pin_Reg (Ix : Pin_Index) return Reg is (Reg (7 + Ix));

   type VReg_Map is record
      Is_Pinned : Boolean := False;
      Hw_Reg    : Reg     := Pin_Reg (1);
   end record;

   type VReg_Map_Array is array (VReg_Id) of VReg_Map;

   --  Compact-branch relaxation sites: two per basic block (taken transfer
   --  and fallthrough transfer). Offsets are byte offsets in the function.
   Max_Branch_Sites : constant := 2 * Max_Blocks;
   subtype Branch_Site is Natural range 0 .. Max_Branch_Sites - 1;
   type Branch_Flag_Array is array (Branch_Site) of Boolean;
   type Branch_Offset_Array is array (Branch_Site) of Natural;
   type Module_Branch_Flags is array (Func_Id) of Branch_Flag_Array;

   function Site_Taken (B : Block_Id) return Branch_Site is (2 * B);
   function Site_False (B : Block_Id) return Branch_Site is (2 * B + 1);

   --  A BRA/BEQ/BNE displacement is a signed 8-bit field in halfwords,
   --  relative to the address of the instruction plus two.
   function Byte_Disp (Branch_Off, Target_Off : Natural) return Interfaces.Integer_64 is
     (Interfaces.Integer_64 (Target_Off) - Interfaces.Integer_64 (Branch_Off) - 2);

   function Fits_Compact (Branch_Off, Target_Off : Natural) return Boolean is
     (Byte_Disp (Branch_Off, Target_Off) in -256 .. 254
      and then Byte_Disp (Branch_Off, Target_Off) mod 2 = 0);

   --  Absolute function offset. A validated layout keeps the sum inside the
   --  code buffer; saturation makes the arithmetic overflow-free for SPARK.
   function Abs_Off (Start_Off, Rel_Off : Natural) return Natural is
     (if Rel_Off <= Max_Code_Bytes and then Start_Off <= Max_Code_Bytes - Rel_Off
      then Start_Off + Rel_Off
      else Max_Code_Bytes);

   function To_Disp8 (Byte_Offset : Interfaces.Integer_64) return U8
   with Pre => Byte_Offset in -256 .. 254 and then Byte_Offset mod 2 = 0
   is
      Half : constant Integer := Integer (Byte_Offset / 2);
   begin
      if Half >= 0 then
         return U8 (Half);
      else
         return U8 (256 + Half);
      end if;
   end To_Disp8;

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

   Stack_Flag : constant U8 := 16#20#;

   --  These controls need a startup or interrupt entry convention. The raw
   --  ISA still recognizes them because they are present in stock code.
   --  Allow_Interrupt_Return enables RETI only for the explicit Stage A
   --  interrupt vector wrapper; ordinary framed functions keep rejecting it.
   function Supports_Callable_Code
     (Inst : Rujitsu_FR80_ISA.Instruction; Allow_Interrupt_Return : Boolean) return Boolean is
     (case Inst.Op is
         when Op_Orccr  => (Inst.D_U8 and Stack_Flag) = 0,
         when Op_Andccr => (Inst.D_U8 and Stack_Flag) /= 0,
         when Op_Mov_To_Sys => Inst.S_Reg not in Sys_RP | Sys_USP,
         when Op_Push_Sys | Op_Pop_Sys => Inst.PS_Reg /= Sys_USP,
         when Op_Int | Op_Call_Rel => False,
         when Op_Reti => Allow_Interrupt_Return,
         when others => True);

   function Supports_Framed_Code (Inst : Rujitsu_FR80_ISA.Instruction) return Boolean is
     (Supports_Callable_Code (Inst, Allow_Interrupt_Return => False));

   function Audit_FR80_Prefix
     (Buf : Code_Buffer;
      Code_Len : Natural;
      Base_Addr : U32;
      Allow_Interrupt_Return : Boolean) return Boolean
   is
      subtype Halfword_Index is Natural range 0 .. Max_Code_Bytes / 2 - 1;
      type Offset_Map is array (Halfword_Index) of Boolean;

      Starts         : Offset_Map := (others => False);
      Targets        : Offset_Map := (others => False);
      Off            : Natural := 0;
      Has_Target_Ldi : Boolean := False;
      Target_Addr    : U32 := 0;
   begin
      if Buf.Overflow or else Code_Len mod 2 /= 0 or else Code_Len > Buf.Len
        or else Base_Addr mod 2 /= 0
        or else Base_Addr > U32'Last - U32 (Code_Len)
      then
         return False;
      end if;

      while Off < Code_Len loop
         pragma Loop_Invariant (Off mod 2 = 0 and then Off <= Code_Len);
         pragma Loop_Variant (Increases => Off);
         declare
            W0    : constant U16 := Read_U16 (Buf, Off);
            Words : constant Encoded_Len := Instruction_Len (W0);
            Next  : constant Natural := Off + 2 * Natural (Words);
            Enc   : Encoded_Inst := (Len => Words, W0 => W0, W1 => 0, W2 => 0);
            Dec   : Decode_Result;
         begin
            if Next > Code_Len then
               return False;
            end if;
            if Words >= 2 then
               Enc.W1 := Read_U16 (Buf, Off + 2);
            end if;
            if Words = 3 then
               Enc.W2 := Read_U16 (Buf, Off + 4);
            end if;

            Dec := Decode (Enc);
            if not Dec.Valid
              or else not Supports_Callable_Code (Dec.Inst, Allow_Interrupt_Return)
            then
               return False;
            end if;

            if Dec.Inst.Op in Op_Jmp_Reg | Op_Call_Reg then
               --  The backend emits transfers through R12 immediately after
               --  loading a resolved absolute address. These transfers cannot
               --  be entry points because that would bypass the load.
               if not Has_Target_Ldi or else Dec.Inst.E_Ri /= R12
                 or else Target_Addr < Base_Addr
                 or else Target_Addr mod 2 /= 0
               then
                  return False;
               end if;
               declare
                  Target_Word : constant U32 := (Target_Addr - Base_Addr) / 2;
               begin
                  if Target_Word >= U32 (Code_Len / 2) then
                     return False;
                  end if;
                  Targets (Natural (Target_Word)) := True;
               end;
               if Dec.Inst.Op = Op_Call_Reg then
                  if Next = Code_Len then
                     return False;
                  end if;
                  Targets (Next / 2) := True;
               end if;
            else
               Starts (Off / 2) := True;
               if Dec.Inst.Op in Op_Bra .. Op_Bhi then
                  declare
                     Imm    : constant Integer := Integer (Dec.Inst.D_U8);
                     Disp   : constant Integer := (if Imm < 128 then Imm else Imm - 256);
                     Target : constant Integer := Next + 2 * Disp;
                  begin
                     if Target < 0 or else Target >= Buf.Len then
                        return False;
                     end if;
                     Targets (Target / 2) := True;
                  end;
               end if;
            end if;

            Has_Target_Ldi := Dec.Inst.Op = Op_Ldi32 and then Dec.Inst.I32_Ri = R12;
            if Has_Target_Ldi then
               Target_Addr := Dec.Inst.I32_Val;
            end if;
            Off := Next;
         end;
      end loop;

      return (for all W in Halfword_Index => (not Targets (W) or else Starts (W)));
   end Audit_FR80_Prefix;

   function Safe_FR80_Prefix
     (Buf : Code_Buffer; Code_Len : Natural; Base_Addr : U32 := 0) return Boolean is
     (Audit_FR80_Prefix (Buf, Code_Len, Base_Addr, Allow_Interrupt_Return => False));

   function Safe_FR80_ISR_Prefix
     (Buf : Code_Buffer; Code_Len : Natural; Base_Addr : U32 := 0) return Boolean is
     (Audit_FR80_Prefix (Buf, Code_Len, Base_Addr, Allow_Interrupt_Return => True));

   procedure Emit_Inst (Buf : in out Code_Buffer; Inst : Rujitsu_FR80_ISA.Instruction)
   with
     Pre  => Is_Whitelisted (Inst),
     Post => Buf.Len mod 2 = Buf.Len'Old mod 2 and then Buf.Len >= Buf.Len'Old
   is
      Enc   : constant Encoded_Inst := Encode (Inst);
      Bytes : constant Natural      := Natural (Enc.Len) * 2;
   begin
      if Buf.Overflow or else Buf.Len > Max_Code_Bytes - Bytes then
         Buf.Overflow := True;
         return;
      end if;
      Emit_U16 (Buf, Enc.W0);
      if Enc.Len >= 2 then
         Emit_U16 (Buf, Enc.W1);
      end if;
      if Enc.Len = 3 then
         Emit_U16 (Buf, Enc.W2);
      end if;
   end Emit_Inst;

   pragma Compile_Time_Error
     (Max_VRegs > 128, "FR80 virtual registers must fit the signed word displacement");

   --  VReg V is stored at R14 - 4 * (V + 1). The word-scaled displacement
   --  -(V + 1) spans -128 .. -1 and fits the signed 8-bit B_Imm8 field.
   function VReg_Disp8 (V : VReg_Id) return U8 is
     (U8 (256 - (V + 1)));

   procedure Load_VReg
     (Buf : in out Code_Buffer; Map : VReg_Map_Array; Dst : Reg; V : VReg_Id)
   with Post => Buf.Len mod 2 = Buf.Len'Old mod 2 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Map (V).Is_Pinned then
         if Map (V).Hw_Reg /= Dst then
            Emit_Inst (Buf, (Op => Op_Mov, A_Rj => Map (V).Hw_Reg, A_Ri => Dst));
         end if;
      else
         Emit_Inst (Buf, (Op => Op_Ld_R14, B_Ri => Dst, B_Imm8 => VReg_Disp8 (V)));
      end if;
   end Load_VReg;

   procedure Store_VReg
     (Buf : in out Code_Buffer; Map : VReg_Map_Array; Src : Reg; V : VReg_Id)
   with Post => Buf.Len mod 2 = Buf.Len'Old mod 2 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Map (V).Is_Pinned then
         if Map (V).Hw_Reg /= Src then
            Emit_Inst (Buf, (Op => Op_Mov, A_Rj => Src, A_Ri => Map (V).Hw_Reg));
         end if;
      else
         Emit_Inst (Buf, (Op => Op_St_R14, B_Ri => Src, B_Imm8 => VReg_Disp8 (V)));
      end if;
   end Store_VReg;

   procedure Compute_Layout (F : IR_Function; Layout : out Frame_Layout)
   with
     Pre  => (for all S in Slot_Id =>
                (if S < F.Slot_Count then Is_Valid_Slot_Desc (F.Slots (S)))),
     Post =>
       (if Layout.OK then
          Layout.Locals_Bytes mod 4 = 0
          and then Layout.Locals_Bytes <= 65_536
          and then Layout.Body_Bytes = Out_Arg_Bytes + Layout.Locals_Bytes
          and then Layout.Body_Bytes <= 65_536)
   is
      VReg_Bytes : constant Natural := F.VReg_Count * 4;
      Cur        : Natural := 0;
   begin
      Layout := (others => <>);

      for S in Slot_Id loop
         pragma Loop_Invariant (Cur <= 65_536);
         if S < F.Slot_Count then
            declare
               Align : constant Natural := Natural (F.Slots (S).Align_Bytes);
               Rem_A : constant Natural := Cur mod Align;
               Pad   : constant Natural := (if Rem_A = 0 then 0 else Align - Rem_A);
               Size  : constant Natural := Natural (F.Slots (S).Size_Bytes);
            begin
               if Cur + Pad + Size > 65_536 - VReg_Bytes then
                  Layout.OK := False;
                  return;
               end if;
               Cur := Cur + Pad;
               Layout.Slot_Offs (S) := Cur;
               Cur := Cur + Size;
            end;
         end if;
      end loop;

      declare
         Rem4   : constant Natural := Cur mod 4;
         Pad4   : constant Natural := (if Rem4 = 0 then 0 else 4 - Rem4);
         Locals : constant Natural := VReg_Bytes + Cur + Pad4;
         Total  : constant Natural := Out_Arg_Bytes + Locals;
      begin
         if Total > 65_536 then
            Layout.OK := False;
            return;
         end if;
         Layout.Locals_Bytes := Locals;
         Layout.Body_Bytes   := Total;
         Layout.OK           := True;
      end;
   end Compute_Layout;

   --  Inputs: R0 = unsigned dividend, R1 = unsigned divisor (nonzero).
   --  Outputs: R2 = quotient, R3 = remainder. Preserves R0, R1, R12, R13.
   procedure Emit_UDiv_URem (Buf : in out Code_Buffer)
   with
     Pre  => Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      --  If R1 < 0x80000000 (signed >= 0), use 32-step DIV0U/DIV1 hardware loop;
      --  otherwise (R1 >= 0x80000000), quotient is 0 or 1 via single compare/sub.
      Emit_Inst (Buf, (Op => Op_Cmp_Imm, C_U4 => 0, C_Ri => R1));      -- +0
      Emit_Inst (Buf, (Op => Op_Bge, D_U8 => 7));                     -- +2 -> +18
      --  Fast path for divisor >= 0x80000000:
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R2, B_Imm8 => 0));      -- +4  q := 0
      Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R0, A_Ri => R3));        -- +6  r := ua
      Emit_Inst (Buf, (Op => Op_Cmp, A_Rj => R1, A_Ri => R0));        -- +8  ua - ub
      Emit_Inst (Buf, (Op => Op_Bc, D_U8 => 11));                     -- +10 -> +34 (if ua < ub)
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R2, B_Imm8 => 1));      -- +12 q := 1
      Emit_Inst (Buf, (Op => Op_Sub, A_Rj => R1, A_Ri => R3));        -- +14 r := ua - ub
      Emit_Inst (Buf, (Op => Op_Bra, D_U8 => 8));                     -- +16 -> +34
      --  Hardware 32-bit unsigned division loop (+18):
      Emit_Inst (Buf, (Op => Op_Mov_To_Sys, S_Reg => Sys_MDL, S_Ri => R0)); -- +18
      Emit_Inst (Buf, (Op => Op_Div0u, E_Ri => R1));                  -- +20
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R2, B_Imm8 => 32));     -- +22
      Emit_Inst (Buf, (Op => Op_Div1, E_Ri => R1));                   -- +24 (loop)
      Emit_Inst (Buf, (Op => Op_Add2_Imm, C_U4 => 15, C_Ri => R2));   -- +26 r2 -= 1
      Emit_Inst (Buf, (Op => Op_Bne, D_U8 => 16#FD#));                -- +28 -> +24 (-3)
      Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_MDL, S_Ri => R2)); -- +30 q
      Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_MDH, S_Ri => R3)); -- +32 r
      --  Done (+34)
   end Emit_UDiv_URem;

   --  Sets Flag_Reg := (Val_Reg <s 0) ? 1 : 0 and replaces Val_Reg with |Val_Reg| (mod 2^32).
   procedure Emit_Abs_And_Sign (Buf : in out Code_Buffer; Val_Reg, Flag_Reg : Reg)
   with
     Pre  => Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => Flag_Reg, B_Imm8 => 0)); -- +0
      Emit_Inst (Buf, (Op => Op_Cmp_Imm, C_U4 => 0, C_Ri => Val_Reg)); -- +2
      Emit_Inst (Buf, (Op => Op_Bge, D_U8 => 4));                      -- +4 -> +14
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => Flag_Reg, B_Imm8 => 1)); -- +6
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R2, B_Imm8 => 0));       -- +8
      Emit_Inst (Buf, (Op => Op_Sub, A_Rj => Val_Reg, A_Ri => R2));    -- +10 r2 := 0 - val
      Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R2, A_Ri => Val_Reg));    -- +12 val := r2
      --  Done (+14)
   end Emit_Abs_And_Sign;

   procedure Emit_Signed_Div_Rem (Buf : in out Code_Buffer; Want_Rem : Boolean)
   with
     Pre  => Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      Emit_Abs_And_Sign (Buf, R0, R12);
      Emit_Abs_And_Sign (Buf, R1, R13);
      Emit_UDiv_URem (Buf);
      if Want_Rem then
         Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R3, A_Ri => R0));
         Emit_Inst (Buf, (Op => Op_Cmp_Imm, C_U4 => 0, C_Ri => R12));
      else
         Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R2, A_Ri => R0));
         Emit_Inst (Buf, (Op => Op_Eor, A_Rj => R13, A_Ri => R12));
      end if;
      --  Negate R0 iff Z = 0 (sign flag was 1).
      Emit_Inst (Buf, (Op => Op_Beq, D_U8 => 3));                      -- +0 -> +8
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R1, B_Imm8 => 0));       -- +2
      Emit_Inst (Buf, (Op => Op_Sub, A_Rj => R0, A_Ri => R1));         -- +4 r1 := 0 - r0
      Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R1, A_Ri => R0));         -- +6 r0 := r1
      --  Done (+8)
   end Emit_Signed_Div_Rem;

   procedure Emit_Branch8 (Buf : in out Code_Buffer; Op : Op_Kind; Disp : U8)
   with
     Pre  => Op in Op_Bra | Op_Beq | Op_Bne,
     Post => Buf.Len mod 2 = Buf.Len'Old mod 2 and then Buf.Len >= Buf.Len'Old
   is
   begin
      case Op is
         when Op_Bra => Emit_Inst (Buf, (Op => Op_Bra, D_U8 => Disp));
         when Op_Beq => Emit_Inst (Buf, (Op => Op_Beq, D_U8 => Disp));
         when others => Emit_Inst (Buf, (Op => Op_Bne, D_U8 => Disp));
      end case;
   end Emit_Branch8;

   --  Emit one intra-function transfer: a 2-byte non-delayed BRA/BEQ/BNE when
   --  the relaxed displacement fits, otherwise the LDI:32 R12 + JMP @R12 pair.
   procedure Emit_Transfer
     (Buf        : in out Code_Buffer;
      Op         : Op_Kind;
      Target_Off : Natural;
      Compact    : Boolean;
      Layout_Only : Boolean;
      Pass       : Positive;
      Base_Addr  : U32;
      Status     : in out Codegen_Status)
   with
     Pre => Op in Op_Bra | Op_Beq | Op_Bne and then Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = Buf.Len'Old mod 2 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Compact then
         if Fits_Compact (Buf.Len, Target_Off) then
            Emit_Branch8 (Buf, Op, To_Disp8 (Byte_Disp (Buf.Len, Target_Off)));
         elsif Layout_Only then
            --  Sizing pass with a stale target guess: the length still matches
            --  the relaxed decision, the displacement is re-emitted exactly in
            --  the final layout pass.
            Emit_Branch8 (Buf, Op, 0);
         else
            Status := Codegen_Audit_Failed;
         end if;
      else
         Emit_Inst
           (Buf,
            (Op      => Op_Ldi32,
             I32_Ri  => R12,
             I32_Val => (if Pass = 2 then Base_Addr + U32 (Target_Off) else Base_Addr)));
         Emit_Inst (Buf, (Op => Op_Jmp_Reg, E_Ri => R12));
      end if;
   end Emit_Transfer;

   --  Register holding V for an operand read: the pinned GPR itself (no
   --  code at all) or Scratch after one frame load.
   procedure Read_VReg
     (Buf     : in out Code_Buffer;
      Map     : VReg_Map_Array;
      Scratch : Reg;
      V       : VReg_Id;
      R       : out Reg)
   with Post => Buf.Len mod 2 = Buf.Len'Old mod 2 and then Buf.Len >= Buf.Len'Old
   is
   begin
      if Map (V).Is_Pinned then
         R := Map (V).Hw_Reg;
      else
         Emit_Inst (Buf, (Op => Op_Ld_R14, B_Ri => Scratch, B_Imm8 => VReg_Disp8 (V)));
         R := Scratch;
      end if;
   end Read_VReg;

   --  Destination home: the pinned GPR or the R0 accumulator.
   function Dst_Reg (Map : VReg_Map_Array; V : VReg_Id) return Reg is
     (if Map (V).Is_Pinned then Map (V).Hw_Reg else R0);

   function Is_Commutative (B : BinOp_Kind) return Boolean is
     (B in Bin_Add | Bin_And | Bin_Or | Bin_Xor);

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
       and then Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      case Inst.Kind is
         when Op_Const_U32 =>
            if Map (Inst.Dst).Is_Pinned then
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => Map (Inst.Dst).Hw_Reg, I32_Val => Inst.Imm));
            else
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R0, I32_Val => Inst.Imm));
               Store_VReg (Buf, Map, R0, Inst.Dst);
            end if;

         when Op_Copy =>
            declare
               L : Reg;
            begin
               Read_VReg (Buf, Map, R0, Inst.Src1, L);
               if Map (Inst.Dst).Is_Pinned then
                  if Map (Inst.Dst).Hw_Reg /= L then
                     Emit_Inst
                       (Buf, (Op => Op_Mov, A_Rj => L, A_Ri => Map (Inst.Dst).Hw_Reg));
                  end if;
               else
                  Store_VReg (Buf, Map, L, Inst.Dst);
               end if;
            end;

         when Op_BinOp =>
            case Inst.Bin is
               when Bin_Add | Bin_Sub | Bin_And | Bin_Or | Bin_Xor =>
                  declare
                     L, R : Reg;
                     D    : Reg := Dst_Reg (Map, Inst.Dst);
                  begin
                     Read_VReg (Buf, Map, R0, Inst.Src1, L);
                     Read_VReg (Buf, Map, R1, Inst.Src2, R);
                     if Map (Inst.Dst).Is_Pinned then
                        if D = L then
                           null;
                        elsif D = R and then Is_Commutative (Inst.Bin) then
                           --  Two-address form: Ri is the destination and the
                           --  second operand, so Rj must carry the first one.
                           R := L;
                        else
                           Emit_Inst (Buf, (Op => Op_Mov, A_Rj => L, A_Ri => D));
                        end if;
                     else
                        D := R0;
                        if L /= R0 then
                           Emit_Inst (Buf, (Op => Op_Mov, A_Rj => L, A_Ri => R0));
                        end if;
                     end if;
                     case Inst.Bin is
                        when Bin_Add => Emit_Inst (Buf, (Op => Op_Add, A_Rj => R, A_Ri => D));
                        when Bin_Sub => Emit_Inst (Buf, (Op => Op_Sub, A_Rj => R, A_Ri => D));
                        when Bin_And => Emit_Inst (Buf, (Op => Op_And, A_Rj => R, A_Ri => D));
                        when Bin_Or  => Emit_Inst (Buf, (Op => Op_Or,  A_Rj => R, A_Ri => D));
                        when others  => Emit_Inst (Buf, (Op => Op_Eor, A_Rj => R, A_Ri => D));
                     end case;
                     if not Map (Inst.Dst).Is_Pinned then
                        Store_VReg (Buf, Map, D, Inst.Dst);
                     end if;
                  end;

               when Bin_Mul =>
                  declare
                     L, R : Reg;
                     D    : constant Reg := Dst_Reg (Map, Inst.Dst);
                  begin
                     Read_VReg (Buf, Map, R0, Inst.Src1, L);
                     Read_VReg (Buf, Map, R1, Inst.Src2, R);
                     --  MULU writes only MDL, so both operands may be pinned.
                     Emit_Inst (Buf, (Op => Op_Mulu, A_Rj => R, A_Ri => L));
                     Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_MDL, S_Ri => D));
                     if not Map (Inst.Dst).Is_Pinned then
                        Store_VReg (Buf, Map, D, Inst.Dst);
                     end if;
                  end;

               when Bin_Shl | Bin_Lshr | Bin_Ashr =>
                  declare
                     L, R : Reg;
                     D    : constant Reg := Dst_Reg (Map, Inst.Dst);
                  begin
                     Read_VReg (Buf, Map, R0, Inst.Src1, L);
                     Read_VReg (Buf, Map, R1, Inst.Src2, R);
                     if D /= L then
                        Emit_Inst (Buf, (Op => Op_Mov, A_Rj => L, A_Ri => D));
                     end if;
                     case Inst.Bin is
                        when Bin_Shl  => Emit_Inst (Buf, (Op => Op_Lsl_Reg, A_Rj => R, A_Ri => D));
                        when Bin_Lshr => Emit_Inst (Buf, (Op => Op_Lsr_Reg, A_Rj => R, A_Ri => D));
                        when others   => Emit_Inst (Buf, (Op => Op_Asr_Reg, A_Rj => R, A_Ri => D));
                     end case;
                     if not Map (Inst.Dst).Is_Pinned then
                        Store_VReg (Buf, Map, D, Inst.Dst);
                     end if;
                  end;

               when Bin_UDiv | Bin_URem | Bin_SDiv | Bin_SRem =>
                  Load_VReg (Buf, Map, R0, Inst.Src1);
                  Load_VReg (Buf, Map, R1, Inst.Src2);
                  case Inst.Bin is
                     when Bin_UDiv | Bin_URem =>
                        Emit_UDiv_URem (Buf);
                        if Inst.Bin = Bin_UDiv then
                           Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R2, A_Ri => R0));
                        else
                           Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R3, A_Ri => R0));
                        end if;
                     when Bin_SDiv =>
                        Emit_Signed_Div_Rem (Buf, Want_Rem => False);
                     when others =>
                        Emit_Signed_Div_Rem (Buf, Want_Rem => True);
                  end case;
                  Store_VReg (Buf, Map, R0, Inst.Dst);
            end case;

         when Op_Cmp =>
            declare
               L, R : Reg;
               D    : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Map, R0, Inst.Src1, L);
               Read_VReg (Buf, Map, R1, Inst.Src2, R);
               --  CMP compares Ri - Rj without writing either operand.
               Emit_Inst (Buf, (Op => Op_Cmp, A_Rj => R, A_Ri => L));
               Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => D, B_Imm8 => 1));
               case Inst.Pred is
                  when Cmp_Eq  => Emit_Inst (Buf, (Op => Op_Beq, D_U8 => 1));
                  when Cmp_Ne  => Emit_Inst (Buf, (Op => Op_Bne, D_U8 => 1));
                  when Cmp_ULt => Emit_Inst (Buf, (Op => Op_Bc,  D_U8 => 1));
                  when Cmp_ULe => Emit_Inst (Buf, (Op => Op_Bls, D_U8 => 1));
                  when Cmp_UGt => Emit_Inst (Buf, (Op => Op_Bhi, D_U8 => 1));
                  when Cmp_UGe => Emit_Inst (Buf, (Op => Op_Bnc, D_U8 => 1));
                  when Cmp_SLt => Emit_Inst (Buf, (Op => Op_Blt, D_U8 => 1));
                  when Cmp_SLe => Emit_Inst (Buf, (Op => Op_Ble, D_U8 => 1));
                  when Cmp_SGt => Emit_Inst (Buf, (Op => Op_Bgt, D_U8 => 1));
                  when Cmp_SGe => Emit_Inst (Buf, (Op => Op_Bge, D_U8 => 1));
               end case;
               Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => D, B_Imm8 => 0));
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Cast =>
            declare
               V : Reg;
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Map, R0, Inst.Src1, V);
               if D /= V then
                  Emit_Inst (Buf, (Op => Op_Mov, A_Rj => V, A_Ri => D));
               end if;
               case Inst.Cast is
                  when Cast_ZExt8 | Cast_Trunc8   => Emit_Inst (Buf, (Op => Op_Extub, E_Ri => D));
                  when Cast_ZExt16 | Cast_Trunc16 => Emit_Inst (Buf, (Op => Op_Extuh, E_Ri => D));
                  when Cast_SExt8                 => Emit_Inst (Buf, (Op => Op_Extsb, E_Ri => D));
                  when Cast_SExt16                => Emit_Inst (Buf, (Op => Op_Extsh, E_Ri => D));
                  when Cast_Bitcast32             => null;
               end case;
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Frame_Addr =>
            declare
               Rel_U32 : constant U32 :=
                 U32 (Layout.Slot_Offs (Inst.Slot)) + Inst.Imm - U32 (Layout.Locals_Bytes);
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R14, A_Ri => D));
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R1, I32_Val => Rel_U32));
               Emit_Inst (Buf, (Op => Op_Add, A_Rj => R1, A_Ri => D));
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Global_Addr =>
            if Map (Inst.Dst).Is_Pinned then
               Emit_Inst
                 (Buf, (Op => Op_Ldi32, I32_Ri => Map (Inst.Dst).Hw_Reg,
                        I32_Val => M.Globals (Inst.Global).Addr + Inst.Imm));
            else
               Emit_Inst
                 (Buf, (Op => Op_Ldi32, I32_Ri => R0,
                        I32_Val => M.Globals (Inst.Global).Addr + Inst.Imm));
               Store_VReg (Buf, Map, R0, Inst.Dst);
            end if;

         when Op_Ptr_Add =>
            declare
               L, R : Reg;
               D    : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Map, R0, Inst.Src1, L);
               Read_VReg (Buf, Map, R1, Inst.Src2, R);
               if Map (Inst.Dst).Is_Pinned then
                  if D = L then
                     null;
                  elsif D = R then
                     R := L;
                  else
                     Emit_Inst (Buf, (Op => Op_Mov, A_Rj => L, A_Ri => D));
                  end if;
               else
                  if L /= R0 then
                     Emit_Inst (Buf, (Op => Op_Mov, A_Rj => L, A_Ri => R0));
                  end if;
               end if;
               Emit_Inst (Buf, (Op => Op_Add, A_Rj => R, A_Ri => D));
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Load =>
            declare
               A : Reg;
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               Read_VReg (Buf, Map, R1, Inst.Src1, A);
               case Inst.Width is
                  when Width_8  => Emit_Inst (Buf, (Op => Op_Ldub, A_Rj => A, A_Ri => D));
                  when Width_16 => Emit_Inst (Buf, (Op => Op_Lduh, A_Rj => A, A_Ri => D));
                  when Width_32 => Emit_Inst (Buf, (Op => Op_Ld,   A_Rj => A, A_Ri => D));
               end case;
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Store =>
            declare
               A, V : Reg;
            begin
               Read_VReg (Buf, Map, R1, Inst.Src1, A);
               Read_VReg (Buf, Map, R0, Inst.Src2, V);
               case Inst.Width is
                  when Width_8  => Emit_Inst (Buf, (Op => Op_Stb, A_Rj => A, A_Ri => V));
                  when Width_16 => Emit_Inst (Buf, (Op => Op_Sth, A_Rj => A, A_Ri => V));
                  when Width_32 => Emit_Inst (Buf, (Op => Op_St,  A_Rj => A, A_Ri => V));
               end case;
            end;

         when Op_Call =>
            for K in Param_Index loop
               pragma Loop_Invariant (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
               if K < Inst.Arg_Count then
                  if K < 4 then
                     Load_VReg (Buf, Map, Reg (Natural (R4) + K), Inst.Args (K));
                  else
                     declare
                        V : Reg;
                     begin
                        Read_VReg (Buf, Map, R0, Inst.Args (K), V);
                        Emit_Inst
                          (Buf,
                           (Op   => Op_St_R15,
                            C_U4 => U4 (K - 4),
                            C_Ri => V));
                     end;
                  end if;
               end if;
            end loop;
            declare
               Target_Addr : constant U32 :=
                 (if Pass = 2 then Base_Addr + U32 (Func_Offsets (Inst.Callee)) else Base_Addr);
            begin
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R12, I32_Val => Target_Addr));
               Emit_Inst (Buf, (Op => Op_Call_Reg, E_Ri => R12));
            end;
            if Inst.Has_Dst then
               Store_VReg (Buf, Map, R4, Inst.Dst);
            end if;

         when Op_Barrier =>
            if Inst.Barrier = Barrier_MMIO then
               Emit_Inst (Buf, (Op => Op_Nop));
            end if;

         when Op_Sys_Read =>
            declare
               D : constant Reg := Dst_Reg (Map, Inst.Dst);
            begin
               case Inst.Sys_Reg is
                  when Sys_FR_RP  => Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_RP,  S_Ri => D));
                  when Sys_FR_USP => Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_USP, S_Ri => D));
                  when Sys_FR_MDH => Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_MDH, S_Ri => D));
                  when Sys_FR_MDL => Emit_Inst (Buf, (Op => Op_Mov_From_Sys, S_Reg => Sys_MDL, S_Ri => D));
                  when Sys_FR_PS  => Emit_Inst (Buf, (Op => Op_Mov_From_PS,  E_Ri  => D));
                  when others     =>
                     Status := Codegen_Unsupported_Target_Op;
                     return;
               end case;
               if not Map (Inst.Dst).Is_Pinned then
                  Store_VReg (Buf, Map, D, Inst.Dst);
               end if;
            end;

         when Op_Sys_Write =>
            if Inst.Sys_Reg not in Sys_FR_TBR | Sys_FR_MDH | Sys_FR_MDL then
               --  RP belongs to the epilogue and USP may alias the active SP.
               Status := Codegen_Unsupported_Target_Op;
               return;
            end if;
            declare
               V : Reg;
            begin
               Read_VReg (Buf, Map, R0, Inst.Src1, V);
               case Inst.Sys_Reg is
                  when Sys_FR_TBR => Emit_Inst (Buf, (Op => Op_Mov_To_Sys, S_Reg => Sys_TBR, S_Ri => V));
                  when Sys_FR_MDH => Emit_Inst (Buf, (Op => Op_Mov_To_Sys, S_Reg => Sys_MDH, S_Ri => V));
                  when Sys_FR_MDL => Emit_Inst (Buf, (Op => Op_Mov_To_Sys, S_Reg => Sys_MDL, S_Ri => V));
                  when others     => null;
               end case;
            end;

         when Op_Sys_Ctrl =>
            case Inst.Cpu_Ctrl is
               when Ctrl_FR_Stilm  => Emit_Inst (Buf, (Op => Op_Stilm,  D_U8 => U8 (Inst.Imm)));
               when Ctrl_FR_Orccr | Ctrl_FR_Andccr =>
                  declare
                     Control : constant Rujitsu_FR80_ISA.Instruction :=
                       (if Inst.Cpu_Ctrl = Ctrl_FR_Orccr
                        then (Op => Op_Orccr, D_U8 => U8 (Inst.Imm))
                        else (Op => Op_Andccr, D_U8 => U8 (Inst.Imm)));
                  begin
                     if Supports_Framed_Code (Control) then
                        Emit_Inst (Buf, Control);
                     else
                        Status := Codegen_Unsupported_Target_Op;
                     end if;
                  end;
               when Ctrl_FR_Int | Ctrl_FR_Reti =>
                  --  Software interrupts need an entry convention that owns the frame.
                  Status := Codegen_Unsupported_Target_Op;
               when others         => Status := Codegen_Unsupported_Target_Op;
            end case;
      end case;
   end Emit_Instruction;

   procedure Emit_Terminator
     (F           : IR_Function;
      Bi          : Block_Id;
      Term        : Terminator;
      Base_Addr   : U32;
      Map         : VReg_Map_Array;
      Start_Off   : Natural;
      Layout_Offs : Block_Offset_Array;
      Compact     : Branch_Flag_Array;
      Layout_Only : Boolean;
      Pass        : Positive;
      Site_Offs   : in out Branch_Offset_Array;
      Buf         : in out Code_Buffer;
      Status      : in out Codegen_Status)
   with
     Pre  => Is_Valid_Terminator (F, Term)
       and then Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      case Term.Kind is
         when Term_Jump =>
            Site_Offs (Site_Taken (Bi)) := Buf.Len;
            Emit_Transfer
              (Buf, Op_Bra, Abs_Off (Start_Off, Layout_Offs (Term.True_BB)),
               Compact (Site_Taken (Bi)), Layout_Only, Pass, Base_Addr, Status);

         when Term_Branch =>
            declare
               C : Reg;
            begin
               Read_VReg (Buf, Map, R0, Term.Cond, C);
               Emit_Inst (Buf, (Op => Op_Cmp_Imm, C_U4 => 0, C_Ri => C));
            end;
            if Compact (Site_Taken (Bi)) then
               --  BNE skips the false path, which follows the taken transfer.
               Site_Offs (Site_Taken (Bi)) := Buf.Len;
               Emit_Transfer
                 (Buf, Op_Bne, Abs_Off (Start_Off, Layout_Offs (Term.True_BB)), True,
                  Layout_Only, Pass, Base_Addr, Status);
            else
               --  BEQ over LDI:32 (6B) + JMP @R12 (2B) = 8B = 4 halfwords.
               Emit_Inst (Buf, (Op => Op_Beq, D_U8 => 4));
               Site_Offs (Site_Taken (Bi)) := Buf.Len;
               Emit_Transfer
                 (Buf, Op_Bra, Abs_Off (Start_Off, Layout_Offs (Term.True_BB)), False,
                  Layout_Only, Pass, Base_Addr, Status);
            end if;
            Site_Offs (Site_False (Bi)) := Buf.Len;
            Emit_Transfer
              (Buf, Op_Bra, Abs_Off (Start_Off, Layout_Offs (Term.False_BB)),
               Compact (Site_False (Bi)), Layout_Only, Pass, Base_Addr, Status);

         when Term_Ret =>
            if Term.Has_Val then
               Load_VReg (Buf, Map, R4, Term.Ret_Val);
            end if;
            --  Restore the callee-saved pinned VRegs from their unused slots
            --  after the return value has been read.
            for V in VReg_Id loop
               pragma Loop_Invariant
                 (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
               if V < F.VReg_Count and then Map (V).Is_Pinned then
                  Emit_Inst
                    (Buf,
                     (Op => Op_Ld_R14, B_Ri => Map (V).Hw_Reg, B_Imm8 => VReg_Disp8 (V)));
               end if;
            end loop;
            Emit_Inst (Buf, (Op => Op_Leave));
            Emit_Inst (Buf, (Op => Op_Pop_Sys, PS_Reg => Sys_RP));
            Emit_Inst (Buf, (Op => Op_Ret));
      end case;
   end Emit_Terminator;

   procedure Emit_Function
     (M            : IR_Module;
      Fi           : Func_Id;
      Layout       : Frame_Layout;
      Base_Addr    : U32;
      Func_Offsets : Func_Offset_Array;
      Map          : VReg_Map_Array;
      Start_Off    : Natural;
      Layout_Offs  : Block_Offset_Array;
      Compact      : Branch_Flag_Array;
      Block_Offs   : out Block_Offset_Array;
      Site_Offs    : out Branch_Offset_Array;
      Layout_Only  : Boolean;
      Pass         : Positive;
      Buf          : in out Code_Buffer;
      Status       : in out Codegen_Status)
   with
     Pre  => Is_Valid_Module (M)
       and then Fi < M.Func_Count
       and then Layout.OK
       and then Layout.Locals_Bytes mod 4 = 0
       and then Layout.Locals_Bytes <= 65_536
       and then Layout.Body_Bytes = Out_Arg_Bytes + Layout.Locals_Bytes
       and then Layout.Body_Bytes <= 65_536
       and then Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0
       and then Buf.Len >= Buf.Len'Old
   is
      F : IR_Function renames M.Funcs (Fi);
   begin
      Block_Offs := (others => 0);
      Site_Offs := (others => 0);
      --  Prologue: push RP, ENTER frame, save the pinned callee-saved VRegs
      --  into their (now unused) stack slots, spill ABI params r4..r7 and load
      --  stack params 4..7 from Body_Bytes + 8 + 4*(P-4).
      Emit_Inst (Buf, (Op => Op_Push_Sys, PS_Reg => Sys_RP));
      if Layout.Body_Bytes <= 1016 then
         Emit_Inst (Buf, (Op => Op_Enter, D_U8 => U8 (1 + Layout.Body_Bytes / 4)));
      else
         Emit_Inst (Buf, (Op => Op_Enter, D_U8 => 1));
         Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R12, I32_Val => U32 (Layout.Body_Bytes)));
         Emit_Inst (Buf, (Op => Op_Sub, A_Rj => R12, A_Ri => R15));
      end if;

      for V in VReg_Id loop
         pragma Loop_Invariant (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if V < F.VReg_Count and then Map (V).Is_Pinned then
            Emit_Inst
              (Buf, (Op => Op_St_R14, B_Ri => Map (V).Hw_Reg, B_Imm8 => VReg_Disp8 (V)));
         end if;
      end loop;

      for P in Param_Index loop
         pragma Loop_Invariant (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if P < F.Param_Count then
            if P < 4 then
               Store_VReg (Buf, Map, Reg (Natural (R4) + P), P);
            else
               --  The caller placed stack parameter P at 0(SP_caller) + 4*(P-4).
               --  After PUSH RP and ENTER the callee has SP = SP_caller - 8 -
               --  Body_Bytes, so read through a computed address.
               Emit_Inst
                 (Buf,
                  (Op      => Op_Ldi32,
                   I32_Ri  => R12,
                   I32_Val => U32 (Layout.Body_Bytes + 8 + 4 * (P - 4))));
               Emit_Inst (Buf, (Op => Op_Mov, A_Rj => R15, A_Ri => R0));
               Emit_Inst (Buf, (Op => Op_Add, A_Rj => R12, A_Ri => R0));
               Emit_Inst (Buf, (Op => Op_Ld, A_Rj => R0, A_Ri => R0));
               Store_VReg (Buf, Map, R0, P);
            end if;
         end if;
      end loop;

      for Bi in Block_Id loop
         pragma Loop_Invariant (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if Bi < F.Block_Count then
            Block_Offs (Bi) := Buf.Len;
            declare
               Blk : Basic_Block renames F.Blocks (Bi);
            begin
               for Off in Inst_Index loop
                  pragma Loop_Invariant (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
                  if Off < Blk.Inst_Count then
                     Lemma_Valid_Block_Instruction (M, Fi, Bi, Off);
                     Emit_Instruction
                       (M, F, F.Insts (Blk.First_Inst + Off),
                        Layout, Map, Base_Addr, Func_Offsets, Pass, Buf, Status);
                  end if;
               end loop;
               Emit_Terminator
                 (F, Bi, Blk.Term, Base_Addr, Map, Start_Off, Layout_Offs,
                  Compact, Layout_Only, Pass, Site_Offs, Buf, Status);
            end;
         end if;
      end loop;

      if not Layout_Only then
         for Bi in Block_Id loop
            pragma Loop_Invariant (True);
            if Bi < F.Block_Count
              and then Block_Offs (Bi) /= Abs_Off (Start_Off, Layout_Offs (Bi))
            then
               Status := Codegen_Audit_Failed;
               return;
            end if;
         end loop;
      end if;
   end Emit_Function;

   --  Structural audit of the offsets reported by the final emission pass:
   --  every basic-block start and every branch/patch site must lie inside the
   --  buffer that now holds the function. Keeping this check in one place
   --  also guarantees the reported maps are consumed, not just produced.
   function Block_Map_In_Range
     (Block_Offs : Block_Offset_Array;
      Sites      : Branch_Offset_Array;
      Buf_Len    : Natural) return Boolean
   is
     (Buf_Len > 0
      and then (for all B in Block_Id => Block_Offs (B) <= Buf_Len)
      and then (for all S in Branch_Site => Sites (S) < Buf_Len));

   --  Grow-only compact-branch relaxation. A decision is only ever gained:
   --  shrinking code between a transfer and its target can only reduce the
   --  displacement magnitude, so the fixed point has at most one decision per
   --  site and a final self-consistent emission proves every displacement.
   procedure Relax_Function
     (M      : IR_Module;
      Fi     : Func_Id;
      Layout : Frame_Layout;
      Map    : VReg_Map_Array;
      Base_Addr : U32;
      Flags  : out Branch_Flag_Array;
      Offs   : out Block_Offset_Array;
      OK     : out Boolean;
      Status : out Codegen_Status)
   with
     Pre  => Is_Valid_Module (M)
       and then Fi < M.Func_Count
       and then Layout.OK
       and then Layout.Locals_Bytes mod 4 = 0
       and then Layout.Locals_Bytes <= 65_536
       and then Layout.Body_Bytes = Out_Arg_Bytes + Layout.Locals_Bytes
       and then Layout.Body_Bytes <= 65_536,
     Post => (Status = Codegen_OK) = OK
   is
      F         : IR_Function renames M.Funcs (Fi);
      Scratch   : Code_Buffer;
      Guess     : Block_Offset_Array := (others => 0);
      Actual    : Block_Offset_Array;
      Sites     : Branch_Offset_Array;
      No_Offs   : constant Func_Offset_Array := (others => 0);
      St        : Codegen_Status;
      New_Flags : Branch_Flag_Array;
      Changed   : Boolean;
   begin
      Flags  := (others => False);
      Offs   := (others => 0);
      OK     := False;
      Status := Codegen_OK;
      for Iteration in 1 .. Max_Branch_Sites + 2 loop
         pragma Unreferenced (Iteration);
         pragma Loop_Invariant (Status = Codegen_OK);
         Reset (Scratch);
         St     := Codegen_OK;
         Emit_Function
           (M, Fi, Layout, Base_Addr, No_Offs, Map, 0, Guess, Flags, Actual, Sites,
            Layout_Only => True, Pass => 1, Buf => Scratch, Status => St);
         if Scratch.Overflow then
            Status := Codegen_Buffer_Overflow;
            return;
         end if;
         if St /= Codegen_OK then
            Status := St;
            return;
         end if;
         New_Flags := Flags;
         Changed   := False;
         for B in Block_Id loop
            pragma Loop_Invariant (True);
            if B < F.Block_Count then
               case F.Blocks (B).Term.Kind is
                  when Term_Jump =>
                     if not Flags (Site_Taken (B))
                       and then Fits_Compact
                         (Sites (Site_Taken (B)),
                          Actual (F.Blocks (B).Term.True_BB))
                     then
                        New_Flags (Site_Taken (B)) := True;
                        Changed := True;
                     end if;
                  when Term_Branch =>
                     if not Flags (Site_Taken (B))
                       and then Fits_Compact
                         (Sites (Site_Taken (B)),
                          Actual (F.Blocks (B).Term.True_BB))
                     then
                        New_Flags (Site_Taken (B)) := True;
                        Changed := True;
                     end if;
                     if not Flags (Site_False (B))
                       and then Fits_Compact
                         (Sites (Site_False (B)),
                          Actual (F.Blocks (B).Term.False_BB))
                     then
                        New_Flags (Site_False (B)) := True;
                        Changed := True;
                     end if;
                  when Term_Ret =>
                     null;
               end case;
            end if;
         end loop;
         if not Changed then
            Flags := New_Flags;
            Offs  := Actual;
            OK    := True;
            return;
         end if;
         Flags := New_Flags;
         Guess := Actual;
      end loop;
      Status := Codegen_Audit_Failed;
   end Relax_Function;

   --  Compact whitelisted startup stub:
   --    1. save RP on the current stack bank,
   --    2. copy each initialized non-volatile global byte-by-byte from the
   --       .rodata/.data load image (R8 = byte, R9 = 0, R10 = 1),
   --    3. zero each non-volatile .bss global (volatile MMIO is untouched),
   --    4. call function 0 (arguments stay in R4..R7) and return its R4.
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
       and then Entry_Off mod 2 = 0
       and then Buf.Len mod 2 = 0
       and then not Buf.Overflow,
     Post => Buf.Len mod 2 = Buf.Len'Old mod 2
       and then Buf.Len >= Buf.Len'Old
   is
   begin
      Emit_Inst (Buf, (Op => Op_Push_Sys, PS_Reg => Sys_RP));
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R9, B_Imm8 => 0));
      Emit_Inst (Buf, (Op => Op_Ldi8, B_Ri => R10, B_Imm8 => 1));

      for G in Global_Id loop
         pragma Loop_Invariant
           (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         if G < M.Global_Count then
            if Needs_Init_Copy (M.Globals (G)) then
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R0, I32_Val => Rom_Addr (L, G)));
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R1,
                                I32_Val => M.Globals (G).Addr));
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R2,
                                I32_Val => U32 (M.Globals (G).Init_Size)));
               Emit_Inst (Buf, (Op => Op_Ldub, A_Rj => R0, A_Ri => R8));
               Emit_Inst (Buf, (Op => Op_Stb,  A_Rj => R1, A_Ri => R8));
               Emit_Inst (Buf, (Op => Op_Add,  A_Rj => R10, A_Ri => R0));
               Emit_Inst (Buf, (Op => Op_Add,  A_Rj => R10, A_Ri => R1));
               Emit_Inst (Buf, (Op => Op_Sub,  A_Rj => R10, A_Ri => R2));
               Emit_Inst (Buf, (Op => Op_Cmp,  A_Rj => R9, A_Ri => R2));
               --  BNE back 7 halfwords: LDUB/@R0 .. CMP occupies 12 bytes.
               Emit_Inst (Buf, (Op => Op_Bne, D_U8 => 16#F9#));
            end if;
            if Needs_Zero (M.Globals (G)) then
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R1,
                                I32_Val => L.Bss_Addr (G)));
               Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R2,
                                I32_Val => L.Bss_Size (G)));
               Emit_Inst (Buf, (Op => Op_Stb, A_Rj => R1, A_Ri => R9));
               Emit_Inst (Buf, (Op => Op_Add, A_Rj => R10, A_Ri => R1));
               Emit_Inst (Buf, (Op => Op_Sub, A_Rj => R10, A_Ri => R2));
               Emit_Inst (Buf, (Op => Op_Cmp, A_Rj => R9, A_Ri => R2));
               --  BNE back 5 halfwords: STB .. CMP occupies 8 bytes.
               Emit_Inst (Buf, (Op => Op_Bne, D_U8 => 16#FB#));
            end if;
         end if;
      end loop;

      Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R12,
                       I32_Val => Base_Addr + U32 (Entry_Off)));
      Emit_Inst (Buf, (Op => Op_Call_Reg, E_Ri => R12));
      Emit_Inst (Buf, (Op => Op_Pop_Sys, PS_Reg => Sys_RP));
      Emit_Inst (Buf, (Op => Op_Ret));
   end Emit_Startup;

   procedure Compile_Module
     (M            : IR_Module;
      Base_Addr    : U32;
      Out_Buf      : out Code_Buffer;
      Func_Offsets : out Func_Offset_Array;
      Status       : out Codegen_Status)
   is
      Block_Offs  : Module_Block_Offsets := (others => (others => 0));
      Layouts     : array (Func_Id) of Frame_Layout := (others => <>);
      Maps        : array (Func_Id) of VReg_Map_Array;
      Relax_Flags : Module_Branch_Flags := (others => (others => False));
      Relax_Offs  : Module_Block_Offsets := (others => (others => 0));
      Sites       : Branch_Offset_Array;
      Pass_1_Len  : Natural;
      Relax_OK    : Boolean;
      Verified    : constant Verify_Result := Verify_Module (M);
   begin
      Reset (Out_Buf);
      Func_Offsets := (others => 0);

      if (Base_Addr and 1) /= 0 or else Base_Addr > U32'Last - U32 (Max_Code_Bytes) then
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
                 and then Layouts (K).Locals_Bytes mod 4 = 0
                 and then Layouts (K).Locals_Bytes <= 65_536
                 and then Layouts (K).Body_Bytes =
                   Out_Arg_Bytes + Layouts (K).Locals_Bytes
                 and then Layouts (K).Body_Bytes <= 65_536));
         if Fi < M.Func_Count then
            Compute_Layout (M.Funcs (Fi), Layouts (Fi));
            if not Layouts (Fi).OK then
               Status := Codegen_Frame_Too_Large;
               return;
            end if;
            Allocate_Regs (M.Funcs (Fi), Maps (Fi));
            Relax_Function
              (M, Fi, Layouts (Fi), Maps (Fi), Base_Addr,
               Relax_Flags (Fi), Relax_Offs (Fi), Relax_OK, Status);
            if not Relax_OK then
               return;
            end if;
         end if;
      end loop;

      --  Pass 1: compute function and basic-block byte offsets.
      Reset (Out_Buf);
      Status := Codegen_OK;
      for Fi in Func_Id loop
         pragma Loop_Invariant (Out_Buf.Len mod 2 = 0);
         pragma Loop_Invariant (for all K in Func_Id => Func_Offsets (K) mod 2 = 0);
         if Fi < M.Func_Count then
            Func_Offsets (Fi) := Out_Buf.Len;
            Emit_Function
              (M, Fi, Layouts (Fi), Base_Addr, Func_Offsets, Maps (Fi),
               Func_Offsets (Fi), Relax_Offs (Fi), Relax_Flags (Fi),
               Block_Offs (Fi), Sites,
               Layout_Only => False, Pass => 1, Buf => Out_Buf, Status => Status);
            if not Block_Map_In_Range (Block_Offs (Fi), Sites, Out_Buf.Len) then
               Status := Codegen_Audit_Failed;
               return;
            end if;
         end if;
      end loop;
      if Out_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      Pass_1_Len := Out_Buf.Len;

      --  Pass 2: emit final machine code with resolved jump and call targets.
      Reset (Out_Buf);
      Status := Codegen_OK;
      for Fi in Func_Id loop
         pragma Loop_Invariant (Out_Buf.Len mod 2 = 0);
         pragma Loop_Invariant
           (for all K in Func_Id =>
              (if K < Fi and then K < M.Func_Count then
                 Func_Offsets (K) < Out_Buf.Len));
         if Fi < M.Func_Count then
            if Func_Offsets (Fi) /= Out_Buf.Len then
               Status := Codegen_Audit_Failed;
               return;
            end if;
            Emit_Function
              (M, Fi, Layouts (Fi), Base_Addr, Func_Offsets, Maps (Fi),
               Func_Offsets (Fi), Relax_Offs (Fi), Relax_Flags (Fi),
               Block_Offs (Fi), Sites,
               Layout_Only => False, Pass => 2, Buf => Out_Buf, Status => Status);
            if Status /= Codegen_OK then
               return;
            end if;
            if not Block_Map_In_Range (Block_Offs (Fi), Sites, Out_Buf.Len) then
               Status := Codegen_Audit_Failed;
               return;
            end if;
            if Func_Offsets (Fi) >= Out_Buf.Len then
               Status := Codegen_Buffer_Overflow;
               return;
            end if;
         end if;
      end loop;

      if Out_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      if Out_Buf.Len /= Pass_1_Len or else not Safe_FR80_Code (Out_Buf, Base_Addr) then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Status  := Codegen_OK;
   end Compile_Module;

   procedure Compile_Image
     (M            : IR_Module;
      Base_Addr    : U32;
      Out_Buf      : out Code_Buffer;
      Func_Offsets : out Func_Offset_Array;
      Layout       : out Image_Layout;
      Status       : out Codegen_Status)
   is
      Block_Offs  : Module_Block_Offsets := (others => (others => 0));
      Layouts     : array (Func_Id) of Frame_Layout := (others => <>);
      Maps        : array (Func_Id) of VReg_Map_Array;
      Relax_Flags : Module_Branch_Flags := (others => (others => False));
      Relax_Offs  : Module_Block_Offsets := (others => (others => 0));
      Sites       : Branch_Offset_Array;
      Size_Layout : Image_Layout;
      Pass_Buf    : Code_Buffer;
      Pass_1_Len  : Natural;
      Entry_Offset : Natural;
      Relax_OK    : Boolean;
      Verified    : constant Verify_Result := Verify_Module (M);
   begin
      Reset (Out_Buf);
      Func_Offsets := (others => 0);
      Layout := (others => <>);

      if (Base_Addr and 1) /= 0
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
                 and then Layouts (K).Locals_Bytes mod 4 = 0
                 and then Layouts (K).Locals_Bytes <= 65_536
                 and then Layouts (K).Body_Bytes =
                   Out_Arg_Bytes + Layouts (K).Locals_Bytes
                 and then Layouts (K).Body_Bytes <= 65_536));
         if Fi < M.Func_Count then
            Compute_Layout (M.Funcs (Fi), Layouts (Fi));
            if not Layouts (Fi).OK then
               Status := Codegen_Frame_Too_Large;
               return;
            end if;
            Allocate_Regs (M.Funcs (Fi), Maps (Fi));
            Relax_Function
              (M, Fi, Layouts (Fi), Maps (Fi), Base_Addr,
               Relax_Flags (Fi), Relax_Offs (Fi), Relax_OK, Status);
            if not Relax_OK then
               return;
            end if;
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
         pragma Loop_Invariant (Pass_Buf.Len mod 2 = 0);
         pragma Loop_Invariant (for all K in Func_Id => Func_Offsets (K) mod 2 = 0);
         if Fi < M.Func_Count then
            Func_Offsets (Fi) := Pass_Buf.Len;
            Emit_Function
              (M, Fi, Layouts (Fi), Base_Addr, Func_Offsets, Maps (Fi),
               Func_Offsets (Fi), Relax_Offs (Fi), Relax_Flags (Fi),
               Block_Offs (Fi), Sites,
               Layout_Only => False, Pass => 1, Buf => Pass_Buf, Status => Status);
            if not Block_Map_In_Range (Block_Offs (Fi), Sites, Pass_Buf.Len) then
               Status := Codegen_Audit_Failed;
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
      Pass_1_Len := Pass_Buf.Len;

      Compute_Layout (M, Base_Addr, Pass_1_Len, Layout);
      if not Layout.OK then
         Status := Codegen_Image_Too_Large;
         return;
      end if;
      Entry_Offset := Func_Offsets (0);

      --  Pass 2: emit the final stub with resolved section addresses and then
      --  the functions with resolved call targets.
      if Entry_Offset > Layout.Code_Size then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Reset (Pass_Buf);
      Status := Codegen_OK;
      Emit_Startup (M, Layout, Base_Addr, Entry_Offset, Pass_Buf);
      if Pass_Buf.Len /= Entry_Offset then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      for Fi in Func_Id loop
         pragma Loop_Invariant (Pass_Buf.Len mod 2 = 0);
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
              (M, Fi, Layouts (Fi), Base_Addr, Func_Offsets, Maps (Fi),
               Func_Offsets (Fi), Relax_Offs (Fi), Relax_Flags (Fi),
               Block_Offs (Fi), Sites,
               Layout_Only => False, Pass => 2, Buf => Pass_Buf, Status => Status);
            if Status /= Codegen_OK then
               return;
            end if;
            if not Block_Map_In_Range (Block_Offs (Fi), Sites, Pass_Buf.Len) then
               Status := Codegen_Audit_Failed;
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
      if not Safe_FR80_Prefix (Pass_Buf, Pass_Buf.Len, Base_Addr) then
         Status := Codegen_Audit_Failed;
         return;
      end if;

      Assemble (M, Pass_Buf, Layout, Out_Buf);
      if not Safe_FR80_Prefix (Out_Buf, Layout.Code_Size, Base_Addr) then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Layout.Entry_Offset := Entry_Offset;
      pragma Assert (Layout.OK);
      Status := Codegen_OK;
   end Compile_Image;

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

   procedure Emit_ISR_Header (Buf : in out Code_Buffer; Target_Addr : U32)
   with
     Pre  => Buf.Len mod 2 = 0 and then Target_Addr mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      --  Save the interrupted RP, reserve 44 bytes for R0..R7,R12,R13 and
      --  call the handler. PUSH RP + 44 bytes keeps SP 8-byte aligned.
      Emit_Inst (Buf, (Op => Op_Push_Sys, PS_Reg => Sys_RP));
      Emit_Inst (Buf, (Op => Op_Addsp, D_U8 => U8 (256 - Save_Reserve)));
      for I in Saved_Index loop
         pragma Loop_Invariant
           (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         Emit_Inst
           (Buf,
            (Op    => Op_St_R15,
             C_U4  => U4 (I - Saved_Index'First),
             C_Ri  => Saved_Regs (I)));
      end loop;
      Emit_Inst (Buf, (Op => Op_Ldi32, I32_Ri => R12, I32_Val => Target_Addr));
      Emit_Inst (Buf, (Op => Op_Call_Reg, E_Ri => R12));
   end Emit_ISR_Header;

   procedure Emit_ISR_Trailer (Buf : in out Code_Buffer)
   with
     Pre  => Buf.Len mod 2 = 0,
     Post => Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Old
   is
   begin
      for I in Saved_Index loop
         pragma Loop_Invariant
           (Buf.Len mod 2 = 0 and then Buf.Len >= Buf.Len'Loop_Entry);
         Emit_Inst
           (Buf,
            (Op    => Op_Ld_R15,
             C_U4  => U4 (I - Saved_Index'First),
             C_Ri  => Saved_Regs (I)));
      end loop;
      Emit_Inst (Buf, (Op => Op_Addsp, D_U8 => U8 (Save_Reserve)));
      Emit_Inst (Buf, (Op => Op_Pop_Sys, PS_Reg => Sys_RP));
      Emit_Inst (Buf, (Op => Op_Reti));
   end Emit_ISR_Trailer;

   procedure Compile_ISR_Wrapper
     (M              : IR_Module;
      Handler        : Func_Id;
      Base_Addr      : U32;
      Out_Buf        : out Code_Buffer;
      Handler_Offset : out Natural;
      Status         : out Codegen_Status)
   is
      Layout        : Frame_Layout;
      Map           : VReg_Map_Array;
      Block_Offs    : Block_Offset_Array;
      Func_Offsets  : constant Func_Offset_Array := (others => 0);
      Relax_Flags   : Branch_Flag_Array;
      Relax_Offs    : Block_Offset_Array;
      Sites         : Branch_Offset_Array;
      Header_Len    : Natural;
      Handler_Off   : Natural;
      Pass_1_Len    : Natural;
      Relax_OK      : Boolean;
   begin
      Reset (Out_Buf);
      Handler_Offset := 0;

      if (Base_Addr and 1) /= 0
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
      --  Relax with function-relative offsets; the vector prefix shifts the
      --  handler and all of its blocks by the same constant.
      Relax_Function
        (M, Handler, Layout, Map, Base_Addr, Relax_Flags, Relax_Offs, Relax_OK, Status);
      if not Relax_OK then
         return;
      end if;

      --  Pass 1: [saves + CALL][restores + RETI][handler]. The CALL's
      --  continuation is the first trailer instruction.
      Reset (Out_Buf);
      Emit_ISR_Header (Out_Buf, Base_Addr);
      Header_Len := Out_Buf.Len;
      Emit_ISR_Trailer (Out_Buf);
      Handler_Off := Out_Buf.Len;
      if Out_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Header_Len /= ISR_Header_Bytes or else Handler_Off /= ISR_Handler_Off then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Status := Codegen_OK;
      Emit_Function
        (M, Handler, Layout, Base_Addr, Func_Offsets, Map, Handler_Off,
         Relax_Offs, Relax_Flags, Block_Offs, Sites,
         Layout_Only => False, Pass => 1, Buf => Out_Buf, Status => Status);
      if not Block_Map_In_Range (Block_Offs, Sites, Out_Buf.Len) then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if Out_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      Pass_1_Len := Out_Buf.Len;

      --  Pass 2: resolve the handler target and re-emit the identical layout.
      Reset (Out_Buf);
      Emit_ISR_Header (Out_Buf, Base_Addr + U32 (Handler_Off));
      if Out_Buf.Len /= Header_Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Emit_ISR_Trailer (Out_Buf);
      if Out_Buf.Len /= Handler_Off then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Status := Codegen_OK;
      Emit_Function
        (M, Handler, Layout, Base_Addr, Func_Offsets, Map, Handler_Off,
         Relax_Offs, Relax_Flags, Block_Offs, Sites,
         Layout_Only => False, Pass => 2, Buf => Out_Buf, Status => Status);
      if not Block_Map_In_Range (Block_Offs, Sites, Out_Buf.Len) then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if Out_Buf.Overflow then
         Status := Codegen_Buffer_Overflow;
         return;
      end if;
      if Status /= Codegen_OK then
         return;
      end if;
      if Out_Buf.Len /= Pass_1_Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if Out_Buf.Len <= Handler_Off then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      if Block_Offs (0) <= Handler_Off or else Block_Offs (0) >= Out_Buf.Len then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      Handler_Offset := Handler_Off;
      if not Safe_FR80_ISR_Prefix (Out_Buf, Out_Buf.Len, Base_Addr) then
         Status := Codegen_Audit_Failed;
         return;
      end if;
      pragma Assert (Handler_Offset < Out_Buf.Len);
      Status         := Codegen_OK;
   end Compile_ISR_Wrapper;

end Rujitsu_FR80_Codegen;
