with Rujitsu_Types; use Rujitsu_Types;

--  Gold-verified encoder and decoder for the Fujitsu FR80 Silicon ISA Whitelist
--  (confirmed in D800 B 1.11 and CM71-00104-3E).
--  Excluded by type construction: FR30/FR60-only ops (LDRES/STRES/COP*),
--  FPU ops, delayed :D branches/calls/rets, and unverified system regs (BP/FCR/ESR/DBR).
package Rujitsu_FR80_ISA with SPARK_Mode, Pure is

   subtype Reg is U4;

   --  System registers confirmed in D800 B 1.11 (codes 0, 1, 3, 4, 5).
   type Sys_Reg is (Sys_TBR, Sys_RP, Sys_USP, Sys_MDH, Sys_MDL);

   type Op_Kind is
     (--  Zero-operand (Format Z)
      Op_Nop, Op_Ret, Op_Reti, Op_Leave, Op_Div3, Op_Div4s,
      --  Immediates (LDI:8, LDI:20, LDI:32)
      Op_Ldi8, Op_Ldi20, Op_Ldi32,
      --  Register-to-register ALU & moves (Format A: Rj, Ri)
      Op_Mov, Op_Add, Op_Addc, Op_Sub, Op_Subc, Op_Cmp,
      Op_Mul, Op_Mulu,
      Op_And, Op_Or, Op_Eor,
      Op_Lsl_Reg, Op_Lsr_Reg, Op_Asr_Reg,
      --  Memory indirect (Format A: @Rj, Ri and @(R13, Rj), Ri)
      Op_Ld, Op_Lduh, Op_Ldub,
      Op_St, Op_Sth, Op_Stb,
      Op_Ld_R13, Op_Lduh_R13, Op_Ldub_R13,
      Op_St_R13, Op_Sth_R13, Op_Stb_R13,
      --  Frame-pointer relative (Format B: @(R14, disp8*scale), Ri)
      Op_Ld_R14, Op_Lduh_R14, Op_Ldub_R14,
      Op_St_R14, Op_Sth_R14, Op_Stb_R14,
      --  Stack-pointer relative & immediate ALU/shift/bit (Format C: u4, Ri)
      Op_Ld_R15, Op_St_R15,
      Op_Add_Imm, Op_Add2_Imm, Op_Cmp_Imm, Op_Cmp2_Imm,
      Op_Lsl_Imm, Op_Lsl2_Imm, Op_Lsr_Imm, Op_Lsr2_Imm, Op_Asr_Imm, Op_Asr2_Imm,
      Op_Btstl, Op_Btsth, Op_Bandl, Op_Bandh, Op_Borl, Op_Borh,
      --  Single-register (Format E: Ri)
      Op_Jmp_Reg, Op_Call_Reg,
      Op_Push_Reg, Op_Pop_Reg,
      Op_Mov_From_PS,
      Op_Div0s, Op_Div0u, Op_Div1, Op_Div2,
      Op_Extsb, Op_Extub, Op_Extsh, Op_Extuh,
      --  System registers
      Op_Mov_To_Sys, Op_Mov_From_Sys, Op_Push_Sys, Op_Pop_Sys,
      --  8-bit immediate / mask / displacement (Format D)
      Op_Enter, Op_Addsp, Op_Int, Op_Orccr, Op_Andccr, Op_Stilm,
      Op_Ldm0, Op_Ldm1, Op_Stm0, Op_Stm1,
      Op_Bra, Op_Beq, Op_Bne, Op_Bc, Op_Bnc,
      Op_Blt, Op_Bge, Op_Ble, Op_Bgt, Op_Bls, Op_Bhi,
      --  11-bit PC-relative call (Format F)
      Op_Call_Rel);

   type Instruction (Op : Op_Kind := Op_Nop) is record
      case Op is
         when Op_Nop | Op_Ret | Op_Reti | Op_Leave | Op_Div3 | Op_Div4s =>
            null;
         when Op_Ldi8 | Op_Ld_R14 | Op_Lduh_R14 | Op_Ldub_R14
            | Op_St_R14 | Op_Sth_R14 | Op_Stb_R14 =>
            B_Ri   : Reg := 0;
            B_Imm8 : U8  := 0;
         when Op_Ldi20 =>
            I20_Ri  : Reg := 0;
            I20_Val : U20 := 0;
         when Op_Ldi32 =>
            I32_Ri  : Reg := 0;
            I32_Val : U32 := 0;
         when Op_Mov | Op_Add | Op_Addc | Op_Sub | Op_Subc | Op_Cmp
            | Op_Mul | Op_Mulu | Op_And | Op_Or | Op_Eor
            | Op_Lsl_Reg | Op_Lsr_Reg | Op_Asr_Reg
            | Op_Ld | Op_Lduh | Op_Ldub | Op_St | Op_Sth | Op_Stb
            | Op_Ld_R13 | Op_Lduh_R13 | Op_Ldub_R13
            | Op_St_R13 | Op_Sth_R13 | Op_Stb_R13 =>
            A_Rj : Reg := 0;
            A_Ri : Reg := 0;
         when Op_Ld_R15 | Op_St_R15
            | Op_Add_Imm | Op_Add2_Imm | Op_Cmp_Imm | Op_Cmp2_Imm
            | Op_Lsl_Imm | Op_Lsl2_Imm | Op_Lsr_Imm | Op_Lsr2_Imm
            | Op_Asr_Imm | Op_Asr2_Imm
            | Op_Btstl | Op_Btsth | Op_Bandl | Op_Bandh | Op_Borl | Op_Borh =>
            C_U4 : U4  := 0;
            C_Ri : Reg := 0;
         when Op_Jmp_Reg | Op_Call_Reg | Op_Push_Reg | Op_Pop_Reg
            | Op_Mov_From_PS | Op_Div0s | Op_Div0u | Op_Div1 | Op_Div2
            | Op_Extsb | Op_Extub | Op_Extsh | Op_Extuh =>
            E_Ri : Reg := 0;
         when Op_Mov_To_Sys | Op_Mov_From_Sys =>
            S_Reg : Sys_Reg := Sys_RP;
            S_Ri  : Reg     := 0;
         when Op_Push_Sys | Op_Pop_Sys =>
            PS_Reg : Sys_Reg := Sys_RP;
         when Op_Enter | Op_Addsp | Op_Int | Op_Orccr | Op_Andccr | Op_Stilm
            | Op_Ldm0 | Op_Ldm1 | Op_Stm0 | Op_Stm1
            | Op_Bra | Op_Beq | Op_Bne | Op_Bc | Op_Bnc
            | Op_Blt | Op_Bge | Op_Ble | Op_Bgt | Op_Bls | Op_Bhi =>
            D_U8 : U8 := 0;
         when Op_Call_Rel =>
            F_Disp11 : U11 := 0;
      end case;
   end record;

   type Encoded_Len is range 1 .. 3;

   type Encoded_Inst is record
      Len : Encoded_Len := 1;
      W0  : U16         := 0;
      W1  : U16         := 0;
      W2  : U16         := 0;
   end record;

   function Instruction_Len (W0 : U16) return Encoded_Len is
     (if Shift_Right (W0, 4) = 16#9F8# then 3
      elsif Shift_Right (W0, 8) = 16#9B# then 2
      else 1);

   function Expected_Len (Inst : Instruction) return Encoded_Len is
     (case Inst.Op is
         when Op_Ldi20 => 2,
         when Op_Ldi32 => 3,
         when others   => 1);

   type Decode_Result (Valid : Boolean := False) is record
      case Valid is
         when True =>
            Inst : Instruction := (Op => Op_Nop);
         when False =>
            null;
      end case;
   end record;

   function Is_Whitelisted (Inst : Instruction) return Boolean is
     (case Inst.Op is
         when Op_Mov_From_Sys => Inst.S_Reg /= Sys_TBR,
         when Op_Push_Sys | Op_Pop_Sys => Inst.PS_Reg /= Sys_TBR,
         when others => True);

   function Decode (Enc : Encoded_Inst) return Decode_Result
   with Post => (if Decode'Result.Valid then
                    Is_Whitelisted (Decode'Result.Inst)
                    and then Enc.Len = Expected_Len (Decode'Result.Inst)
                    and then Enc.Len = Instruction_Len (Enc.W0));

   function Encode (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Is_Whitelisted (Inst),
     Post => Encode'Result.Len = Expected_Len (Inst)
       and then Decode (Encode'Result) = (Valid => True, Inst => Inst);

end Rujitsu_FR80_ISA;
