with Rujitsu_Types; use Rujitsu_Types;

--  Gold-verified encoder and decoder for the Toshiba TX19A Silicon ISA Whitelist
--  (49 MIPS32 big-endian instructions and 5 CP0 registers confirmed in D800 A 1.11).
--  Excluded by type construction: COP1/FPU, COP2/3, TLB, LL/SC, unaligned ld/st,
--  64-bit ops, MIPS16e, and unverified CP0 registers.
package Rujitsu_TX19A_ISA with SPARK_Mode, Pure is

   subtype Reg is U5;

   --  Strictly the 5 CP0 registers confirmed in D800 A 1.11.
   type CP0_Reg is
     (CP0_Status,  --  rd=12, sel=0
      CP0_Cause,   --  rd=13, sel=0
      CP0_EPC,     --  rd=14, sel=0
      CP0_SSCR,    --  rd=22, sel=0 (TX19A shadow register set control)
      CP0_IER);    --  rd=9,  sel=7 (TX19A interrupt enable)

   type Op_Kind is
     (Op_Nop,
      --  R-type ALU (rd, rs, rt)
      Op_Addu, Op_Subu, Op_And, Op_Or, Op_Xor, Op_Nor, Op_Slt, Op_Sltu,
      --  R-type variable shifts (rd, rt, rs)
      Op_Sllv, Op_Srlv,
      --  R-type immediate shifts (rd, rt, shamt)
      Op_Sll, Op_Srl,
      --  Multiply / divide & HI/LO
      Op_Mult, Op_Multu, Op_Divu,
      Op_Mfhi, Op_Mflo, Op_Mthi, Op_Mtlo,
      --  Register jumps
      Op_Jr, Op_Jalr,
      --  I-type ALU (rt, rs, imm16)
      Op_Addiu, Op_Slti, Op_Sltiu, Op_Andi, Op_Ori, Op_Xori,
      --  LUI (rt, imm16)
      Op_Lui,
      --  Loads & stores (rt, base=rs, offset=imm16)
      Op_Lw, Op_Lh, Op_Lhu, Op_Lb, Op_Lbu,
      Op_Sw, Op_Sh, Op_Sb,
      --  Branches
      Op_Beq, Op_Bne,
      Op_Blez, Op_Bgtz, Op_Bltz,
      --  J-type jumps (target26)
      Op_J, Op_Jal,
      --  CP0 (whitelisted 5 registers only) & system
      Op_Mfc0, Op_Mtc0, Op_Sync, Op_Eret, Op_Wait);

   type Instruction (Op : Op_Kind := Op_Nop) is record
      case Op is
         when Op_Nop | Op_Sync | Op_Eret | Op_Wait =>
            null;
         when Op_Addu | Op_Subu | Op_And | Op_Or | Op_Xor | Op_Nor
            | Op_Slt | Op_Sltu | Op_Sllv | Op_Srlv =>
            Rd : Reg := 0;
            Rs : Reg := 0;
            Rt : Reg := 0;
         when Op_Sll | Op_Srl =>
            S_Rd    : Reg := 0;
            S_Rt    : Reg := 0;
            Shamt   : U5  := 0;
         when Op_Mult | Op_Multu | Op_Divu =>
            M_Rs : Reg := 0;
            M_Rt : Reg := 0;
         when Op_Mfhi | Op_Mflo =>
            H_Rd : Reg := 0;
         when Op_Mthi | Op_Mtlo | Op_Jr =>
            H_Rs : Reg := 0;
         when Op_Jalr =>
            JR_Rd : Reg := 31;
            JR_Rs : Reg := 0;
         when Op_Addiu | Op_Slti | Op_Sltiu | Op_Andi | Op_Ori | Op_Xori
            | Op_Lw | Op_Lh | Op_Lhu | Op_Lb | Op_Lbu
            | Op_Sw | Op_Sh | Op_Sb =>
            I_Rt  : Reg := 0;
            I_Rs  : Reg := 0;
            Imm16 : U16 := 0;
         when Op_Lui =>
            L_Rt    : Reg := 0;
            L_Imm16 : U16 := 0;
         when Op_Beq | Op_Bne =>
            B_Rs   : Reg := 0;
            B_Rt   : Reg := 0;
            B_Off  : U16 := 0;
         when Op_Blez | Op_Bgtz | Op_Bltz =>
            BZ_Rs  : Reg := 0;
            BZ_Off : U16 := 0;
         when Op_J | Op_Jal =>
            Target : U26 := 0;
         when Op_Mfc0 | Op_Mtc0 =>
            C_Rt  : Reg     := 0;
            C_Reg : CP0_Reg := CP0_Status;
      end case;
   end record;

   --  Canonical representation: word 0x00000000 is Op_Nop, not Op_Sll(0, 0, 0).
   function Is_Canonical (Inst : Instruction) return Boolean is
     (case Inst.Op is
         when Op_Sll => Inst.S_Rd /= 0 or else Inst.S_Rt /= 0 or else Inst.Shamt /= 0,
         when others => True);

   type Decode_Result (Valid : Boolean := False) is record
      case Valid is
         when True =>
            Inst : Instruction := (Op => Op_Nop);
         when False =>
            null;
      end case;
   end record;

   function Decode (Word : U32) return Decode_Result;

   function Encode (Inst : Instruction) return U32
   with
     Pre  => Is_Canonical (Inst),
     Post => Decode (Encode'Result) = (Valid => True, Inst => Inst);

   --  Minimum NOP hazard cycles required after MTC0 (verified at D800 A 0xBFC005E8).
   Mtc0_Hazard_Nops : constant := 2;

end Rujitsu_TX19A_ISA;
