package body Rujitsu_TX19A_ISA with SPARK_Mode is

   function Encode_R (Rs, Rt, Rd, Shamt : U5; Funct : U32) return U32 is
     (Shift_Left (U32 (Rs), 21)
      or Shift_Left (U32 (Rt), 16)
      or Shift_Left (U32 (Rd), 11)
      or Shift_Left (U32 (Shamt), 6)
      or Funct)
   with Pre => Funct < 64;

   function Encode_I (Opcode : U32; Rs, Rt : U5; Imm : U16) return U32 is
     (Shift_Left (Opcode, 26)
      or Shift_Left (U32 (Rs), 21)
      or Shift_Left (U32 (Rt), 16)
      or U32 (Imm))
   with Pre => Opcode < 64;

   function Encode_J (Opcode : U32; Target : U26) return U32 is
     (Shift_Left (Opcode, 26) or U32 (Target))
   with Pre => Opcode < 64;

   function CP0_Rd (R : CP0_Reg) return U5 is
     (case R is
         when CP0_Status => 12,
         when CP0_Cause  => 13,
         when CP0_EPC    => 14,
         when CP0_SSCR   => 22,
         when CP0_IER    => 9);

   function CP0_Sel (R : CP0_Reg) return U32 is
     (case R is
         when CP0_IER => 7,
         when others  => 0);

   function Decode_Special (Word : U32) return Decode_Result is
     (case (Word and 16#3F#) is
         when 16#00# =>
            (if (Shift_Right (Word, 21) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op    => Op_Sll,
                           S_Rd  => U5 (Shift_Right (Word, 11) and 16#1F#),
                           S_Rt  => U5 (Shift_Right (Word, 16) and 16#1F#),
                           Shamt => U5 (Shift_Right (Word, 6) and 16#1F#)))
             else (Valid => False)),
         when 16#02# =>
            (if (Shift_Right (Word, 21) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op    => Op_Srl,
                           S_Rd  => U5 (Shift_Right (Word, 11) and 16#1F#),
                           S_Rt  => U5 (Shift_Right (Word, 16) and 16#1F#),
                           Shamt => U5 (Shift_Right (Word, 6) and 16#1F#)))
             else (Valid => False)),
         when 16#04# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Sllv,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#06# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Srlv,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#08# =>
            (if (Word and 16#001F_FFC0#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Jr, H_Rs => U5 (Shift_Right (Word, 21) and 16#1F#)))
             else (Valid => False)),
         when 16#09# =>
            (if (Word and 16#001F_07C0#) = 0 then
                (Valid => True,
                 Inst  => (Op    => Op_Jalr,
                           JR_Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           JR_Rs => U5 (Shift_Right (Word, 21) and 16#1F#)))
             else (Valid => False)),
         when 16#10# =>
            (if (Word and 16#03FF_07C0#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Mfhi, H_Rd => U5 (Shift_Right (Word, 11) and 16#1F#)))
             else (Valid => False)),
         when 16#11# =>
            (if (Word and 16#001F_FFC0#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Mthi, H_Rs => U5 (Shift_Right (Word, 21) and 16#1F#)))
             else (Valid => False)),
         when 16#12# =>
            (if (Word and 16#03FF_07C0#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Mflo, H_Rd => U5 (Shift_Right (Word, 11) and 16#1F#)))
             else (Valid => False)),
         when 16#13# =>
            (if (Word and 16#001F_FFC0#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Mtlo, H_Rs => U5 (Shift_Right (Word, 21) and 16#1F#)))
             else (Valid => False)),
         when 16#18# =>
            (if (Word and 16#0000_FFC0#) = 0 then
                (Valid => True,
                 Inst  => (Op   => Op_Mult,
                           M_Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           M_Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#19# =>
            (if (Word and 16#0000_FFC0#) = 0 then
                (Valid => True,
                 Inst  => (Op   => Op_Multu,
                           M_Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           M_Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#1B# =>
            (if (Word and 16#0000_FFC0#) = 0 then
                (Valid => True,
                 Inst  => (Op   => Op_Divu,
                           M_Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           M_Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#21# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Addu,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#23# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Subu,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#24# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_And,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#25# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Or,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#26# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Xor,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#27# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Nor,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#2A# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Slt,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when 16#2B# =>
            (if (Shift_Right (Word, 6) and 16#1F#) = 0 then
                (Valid => True,
                 Inst  => (Op => Op_Sltu,
                           Rd => U5 (Shift_Right (Word, 11) and 16#1F#),
                           Rs => U5 (Shift_Right (Word, 21) and 16#1F#),
                           Rt => U5 (Shift_Right (Word, 16) and 16#1F#)))
             else (Valid => False)),
         when others => (Valid => False));

   function Decode_CP0 (Word : U32) return Decode_Result is
     (if Word = 16#4200_0018# then (Valid => True, Inst => (Op => Op_Eret))
      elsif Word = 16#4200_0020# then (Valid => True, Inst => (Op => Op_Wait))
      elsif (Word and 16#0000_07F8#) = 0
        and then ((Shift_Right (Word, 21) and 16#1F#) = 0
                  or else (Shift_Right (Word, 21) and 16#1F#) = 4)
      then
        (if (Word and 16#0000_F807#) = 16#0000_6000# then
            (Valid => True,
             Inst  => (if (Shift_Right (Word, 21) and 16#1F#) = 0
                       then (Op => Op_Mfc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_Status)
                       else (Op => Op_Mtc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_Status)))
         elsif (Word and 16#0000_F807#) = 16#0000_6800# then
            (Valid => True,
             Inst  => (if (Shift_Right (Word, 21) and 16#1F#) = 0
                       then (Op => Op_Mfc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_Cause)
                       else (Op => Op_Mtc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_Cause)))
         elsif (Word and 16#0000_F807#) = 16#0000_7000# then
            (Valid => True,
             Inst  => (if (Shift_Right (Word, 21) and 16#1F#) = 0
                       then (Op => Op_Mfc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_EPC)
                       else (Op => Op_Mtc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_EPC)))
         elsif (Word and 16#0000_F807#) = 16#0000_B000# then
            (Valid => True,
             Inst  => (if (Shift_Right (Word, 21) and 16#1F#) = 0
                       then (Op => Op_Mfc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_SSCR)
                       else (Op => Op_Mtc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_SSCR)))
         elsif (Word and 16#0000_F807#) = 16#0000_4807# then
            (Valid => True,
             Inst  => (if (Shift_Right (Word, 21) and 16#1F#) = 0
                       then (Op => Op_Mfc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_IER)
                       else (Op => Op_Mtc0, C_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), C_Reg => CP0_IER)))
         else (Valid => False))
      else (Valid => False));

   function Decode (Word : U32) return Decode_Result is
     (if Word = 0 then (Valid => True, Inst => (Op => Op_Nop))
      elsif Word = 16#0000_000F# then (Valid => True, Inst => (Op => Op_Sync))
      else
        (case Shift_Right (Word, 26) is
            when 16#00# => Decode_Special (Word),
            when 16#01# =>
               (if (Shift_Right (Word, 16) and 16#1F#) = 0 then
                   (Valid => True,
                    Inst  => (Op => Op_Bltz, BZ_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), BZ_Off => U16 (Word and 16#FFFF#)))
                else (Valid => False)),
            when 16#02# => (Valid => True, Inst => (Op => Op_J,   Target => U26 (Word and 16#03FF_FFFF#))),
            when 16#03# => (Valid => True, Inst => (Op => Op_Jal, Target => U26 (Word and 16#03FF_FFFF#))),
            when 16#04# =>
               (Valid => True,
                Inst  => (Op => Op_Beq, B_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), B_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), B_Off => U16 (Word and 16#FFFF#))),
            when 16#05# =>
               (Valid => True,
                Inst  => (Op => Op_Bne, B_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), B_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), B_Off => U16 (Word and 16#FFFF#))),
            when 16#06# =>
               (if (Shift_Right (Word, 16) and 16#1F#) = 0 then
                   (Valid => True,
                    Inst  => (Op => Op_Blez, BZ_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), BZ_Off => U16 (Word and 16#FFFF#)))
                else (Valid => False)),
            when 16#07# =>
               (if (Shift_Right (Word, 16) and 16#1F#) = 0 then
                   (Valid => True,
                    Inst  => (Op => Op_Bgtz, BZ_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), BZ_Off => U16 (Word and 16#FFFF#)))
                else (Valid => False)),
            when 16#09# =>
               (Valid => True, Inst => (Op => Op_Addiu, I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#0A# =>
               (Valid => True, Inst => (Op => Op_Slti,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#0B# =>
               (Valid => True, Inst => (Op => Op_Sltiu, I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#0C# =>
               (Valid => True, Inst => (Op => Op_Andi,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#0D# =>
               (Valid => True, Inst => (Op => Op_Ori,   I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#0E# =>
               (Valid => True, Inst => (Op => Op_Xori,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#0F# =>
               (if (Shift_Right (Word, 21) and 16#1F#) = 0 then
                   (Valid => True, Inst => (Op => Op_Lui, L_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), L_Imm16 => U16 (Word and 16#FFFF#)))
                else (Valid => False)),
            when 16#10# => Decode_CP0 (Word),
            when 16#20# =>
               (Valid => True, Inst => (Op => Op_Lb,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#21# =>
               (Valid => True, Inst => (Op => Op_Lh,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#23# =>
               (Valid => True, Inst => (Op => Op_Lw,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#24# =>
               (Valid => True, Inst => (Op => Op_Lbu, I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#25# =>
               (Valid => True, Inst => (Op => Op_Lhu, I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#28# =>
               (Valid => True, Inst => (Op => Op_Sb,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#29# =>
               (Valid => True, Inst => (Op => Op_Sh,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when 16#2B# =>
               (Valid => True, Inst => (Op => Op_Sw,  I_Rt => U5 (Shift_Right (Word, 16) and 16#1F#), I_Rs => U5 (Shift_Right (Word, 21) and 16#1F#), Imm16 => U16 (Word and 16#FFFF#))),
            when others => (Valid => False)));

   function Encode (Inst : Instruction) return U32 is
   begin
      case Inst.Op is
         when Op_Nop   => return 16#0000_0000#;
         when Op_Sync  => return 16#0000_000F#;
         when Op_Eret  => return 16#4200_0018#;
         when Op_Wait  => return 16#4200_0020#;

         when Op_Addu  => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#21#);
         when Op_Subu  => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#23#);
         when Op_And   => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#24#);
         when Op_Or    => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#25#);
         when Op_Xor   => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#26#);
         when Op_Nor   => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#27#);
         when Op_Slt   => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#2A#);
         when Op_Sltu  => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#2B#);

         when Op_Sllv  => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#04#);
         when Op_Srlv  => return Encode_R (Inst.Rs, Inst.Rt, Inst.Rd, 0, 16#06#);

         when Op_Sll   => return Encode_R (0, Inst.S_Rt, Inst.S_Rd, Inst.Shamt, 16#00#);
         when Op_Srl   => return Encode_R (0, Inst.S_Rt, Inst.S_Rd, Inst.Shamt, 16#02#);

         when Op_Mult  => return Encode_R (Inst.M_Rs, Inst.M_Rt, 0, 0, 16#18#);
         when Op_Multu => return Encode_R (Inst.M_Rs, Inst.M_Rt, 0, 0, 16#19#);
         when Op_Divu  => return Encode_R (Inst.M_Rs, Inst.M_Rt, 0, 0, 16#1B#);

         when Op_Mfhi  => return Encode_R (0, 0, Inst.H_Rd, 0, 16#10#);
         when Op_Mflo  => return Encode_R (0, 0, Inst.H_Rd, 0, 16#12#);
         when Op_Mthi  => return Encode_R (Inst.H_Rs, 0, 0, 0, 16#11#);
         when Op_Mtlo  => return Encode_R (Inst.H_Rs, 0, 0, 0, 16#13#);

         when Op_Jr    => return Encode_R (Inst.H_Rs, 0, 0, 0, 16#08#);
         when Op_Jalr  => return Encode_R (Inst.JR_Rs, 0, Inst.JR_Rd, 0, 16#09#);

         when Op_Addiu => return Encode_I (16#09#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Slti  => return Encode_I (16#0A#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Sltiu => return Encode_I (16#0B#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Andi  => return Encode_I (16#0C#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Ori   => return Encode_I (16#0D#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Xori  => return Encode_I (16#0E#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Lui   => return Encode_I (16#0F#, 0, Inst.L_Rt, Inst.L_Imm16);

         when Op_Lb    => return Encode_I (16#20#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Lh    => return Encode_I (16#21#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Lw    => return Encode_I (16#23#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Lbu   => return Encode_I (16#24#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Lhu   => return Encode_I (16#25#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Sb    => return Encode_I (16#28#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Sh    => return Encode_I (16#29#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);
         when Op_Sw    => return Encode_I (16#2B#, Inst.I_Rs, Inst.I_Rt, Inst.Imm16);

         when Op_Beq   => return Encode_I (16#04#, Inst.B_Rs, Inst.B_Rt, Inst.B_Off);
         when Op_Bne   => return Encode_I (16#05#, Inst.B_Rs, Inst.B_Rt, Inst.B_Off);
         when Op_Blez  => return Encode_I (16#06#, Inst.BZ_Rs, 0, Inst.BZ_Off);
         when Op_Bgtz  => return Encode_I (16#07#, Inst.BZ_Rs, 0, Inst.BZ_Off);
         when Op_Bltz  => return Encode_I (16#01#, Inst.BZ_Rs, 0, Inst.BZ_Off);

         when Op_J     => return Encode_J (16#02#, Inst.Target);
         when Op_Jal   => return Encode_J (16#03#, Inst.Target);

         when Op_Mfc0  =>
            return Shift_Left (16#10#, 26)
              or Shift_Left (U32 (Inst.C_Rt), 16)
              or Shift_Left (U32 (CP0_Rd (Inst.C_Reg)), 11)
              or CP0_Sel (Inst.C_Reg);
         when Op_Mtc0  =>
            return Shift_Left (16#10#, 26)
              or Shift_Left (16#04#, 21)
              or Shift_Left (U32 (Inst.C_Rt), 16)
              or Shift_Left (U32 (CP0_Rd (Inst.C_Reg)), 11)
              or CP0_Sel (Inst.C_Reg);
      end case;
   end Encode;

end Rujitsu_TX19A_ISA;
