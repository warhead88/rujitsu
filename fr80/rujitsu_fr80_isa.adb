package body Rujitsu_FR80_ISA with SPARK_Mode is

   function Enc1 (W0 : U16) return Encoded_Inst is
     ((Len => 1, W0 => W0, W1 => 0, W2 => 0));

   function Enc_A (Hi : U16; Rj, Ri : Reg) return Encoded_Inst
   with
     Pre  => Hi < 256,
     Post => Enc_A'Result.Len = 1
       and then Enc_A'Result.W1 = 0
       and then Enc_A'Result.W2 = 0
       and then Shift_Right (Enc_A'Result.W0, 12) = Shift_Right (Hi, 4)
       and then Shift_Right (Enc_A'Result.W0, 8) = Hi
       and then U4 (Shift_Right (Enc_A'Result.W0, 4) and 16#F#) = Rj
       and then U4 (Enc_A'Result.W0 and 16#F#) = Ri
   is
   begin
      return Enc1 (Shift_Left (Hi, 8) or Shift_Left (U16 (Rj), 4) or U16 (Ri));
   end Enc_A;

   function Enc_B (Hi4 : U16; Imm8 : U8; Ri : Reg) return Encoded_Inst
   with
     Pre  => Hi4 < 16,
     Post => Enc_B'Result.Len = 1
       and then Enc_B'Result.W1 = 0
       and then Enc_B'Result.W2 = 0
       and then Shift_Right (Enc_B'Result.W0, 12) = Hi4
       and then U8 (Shift_Right (Enc_B'Result.W0, 4) and 16#FF#) = Imm8
       and then U4 (Enc_B'Result.W0 and 16#F#) = Ri
   is
   begin
      return Enc1 (Shift_Left (Hi4, 12) or Shift_Left (U16 (Imm8), 4) or U16 (Ri));
   end Enc_B;

   function Enc_C (Hi : U16; Imm4 : U4; Ri : Reg) return Encoded_Inst
   with
     Pre  => Hi < 256,
     Post => Enc_C'Result.Len = 1
       and then Enc_C'Result.W1 = 0
       and then Enc_C'Result.W2 = 0
       and then Shift_Right (Enc_C'Result.W0, 12) = Shift_Right (Hi, 4)
       and then Shift_Right (Enc_C'Result.W0, 8) = Hi
       and then U4 (Shift_Right (Enc_C'Result.W0, 4) and 16#F#) = Imm4
       and then U4 (Enc_C'Result.W0 and 16#F#) = Ri
   is
   begin
      return Enc1 (Shift_Left (Hi, 8) or Shift_Left (U16 (Imm4), 4) or U16 (Ri));
   end Enc_C;

   function Enc_D (Hi : U16; Imm8 : U8) return Encoded_Inst
   with
     Pre  => Hi < 256,
     Post => Enc_D'Result.Len = 1
       and then Enc_D'Result.W1 = 0
       and then Enc_D'Result.W2 = 0
       and then Shift_Right (Enc_D'Result.W0, 12) = Shift_Right (Hi, 4)
       and then Shift_Right (Enc_D'Result.W0, 8) = Hi
       and then U8 (Enc_D'Result.W0 and 16#FF#) = Imm8
   is
   begin
      return Enc1 (Shift_Left (Hi, 8) or U16 (Imm8));
   end Enc_D;

   function Enc_E (Hi12 : U16; Ri : Reg) return Encoded_Inst
   with
     Pre  => Hi12 < 4096,
     Post => Enc_E'Result.Len = 1
       and then Enc_E'Result.W1 = 0
       and then Enc_E'Result.W2 = 0
       and then Shift_Right (Enc_E'Result.W0, 12) = Shift_Right (Hi12, 8)
       and then Shift_Right (Enc_E'Result.W0, 8) = Shift_Right (Hi12, 4)
       and then Shift_Right (Enc_E'Result.W0, 4) = Hi12
       and then U4 (Enc_E'Result.W0 and 16#F#) = Ri
   is
   begin
      return Enc1 (Shift_Left (Hi12, 4) or U16 (Ri));
   end Enc_E;

   function Enc_F (Disp11 : U11) return Encoded_Inst
   with
     Post => Enc_F'Result.Len = 1
       and then Enc_F'Result.W1 = 0
       and then Enc_F'Result.W2 = 0
       and then Shift_Right (Enc_F'Result.W0, 12) = 16#D#
       and then (Enc_F'Result.W0 and 16#0800#) = 0
       and then U11 (Enc_F'Result.W0 and 16#07FF#) = Disp11
   is
   begin
      return Enc1 (16#D000# or U16 (Disp11));
   end Enc_F;

   function Is_Valid_Sys (Code : U4) return Boolean is
     (Code in 0 | 1 | 3 | 4 | 5);

   function To_Sys (Code : U4) return Sys_Reg is
     (case Code is
         when 0      => Sys_TBR,
         when 1      => Sys_RP,
         when 3      => Sys_USP,
         when 4      => Sys_MDH,
         when others => Sys_MDL)
   with Pre => Is_Valid_Sys (Code);

   function Sys_Code (S : Sys_Reg) return U4
   with
     Post => Is_Valid_Sys (Sys_Code'Result)
       and then To_Sys (Sys_Code'Result) = S
   is
   begin
      case S is
         when Sys_TBR => return 0;
         when Sys_RP  => return 1;
         when Sys_USP => return 3;
         when Sys_MDH => return 4;
         when Sys_MDL => return 5;
      end case;
   end Sys_Code;

   function Decode_Nib0 (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#00# => (Valid => True, Inst => (Op => Op_Ld_R13,   A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#01# => (Valid => True, Inst => (Op => Op_Lduh_R13, A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#02# => (Valid => True, Inst => (Op => Op_Ldub_R13, A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#03# => (Valid => True, Inst => (Op => Op_Ld_R15,   C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#04# => (Valid => True, Inst => (Op => Op_Ld,       A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#05# => (Valid => True, Inst => (Op => Op_Lduh,     A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#06# => (Valid => True, Inst => (Op => Op_Ldub,     A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#07# =>
            (if Shift_Right (W0, 4) = 16#070# then
                (Valid => True, Inst => (Op => Op_Pop_Reg, E_Ri => U4 (W0 and 16#F#)))
             elsif Shift_Right (W0, 4) = 16#078# and then Is_Valid_Sys (U4 (W0 and 16#F#))
               and then (W0 and 16#F#) /= 0 then
                (Valid => True, Inst => (Op => Op_Pop_Sys, PS_Reg => To_Sys (U4 (W0 and 16#F#))))
             else (Valid => False)),
         when 16#0F# => (Valid => True, Inst => (Op => Op_Enter,    D_U8 => U8 (W0 and 16#FF#))),
         when others => (Valid => False));

   function Decode_Nib1 (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#10# => (Valid => True, Inst => (Op => Op_St_R13,   A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#11# => (Valid => True, Inst => (Op => Op_Sth_R13,  A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#12# => (Valid => True, Inst => (Op => Op_Stb_R13,  A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#13# => (Valid => True, Inst => (Op => Op_St_R15,   C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#14# => (Valid => True, Inst => (Op => Op_St,       A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#15# => (Valid => True, Inst => (Op => Op_Sth,      A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#16# => (Valid => True, Inst => (Op => Op_Stb,      A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#17# =>
            (if Shift_Right (W0, 4) = 16#170# then
                (Valid => True, Inst => (Op => Op_Push_Reg, E_Ri => U4 (W0 and 16#F#)))
             elsif Shift_Right (W0, 4) = 16#171# then
                (Valid => True, Inst => (Op => Op_Mov_From_PS, E_Ri => U4 (W0 and 16#F#)))
             elsif Shift_Right (W0, 4) = 16#178# and then Is_Valid_Sys (U4 (W0 and 16#F#))
               and then (W0 and 16#F#) /= 0 then
                (Valid => True, Inst => (Op => Op_Push_Sys, PS_Reg => To_Sys (U4 (W0 and 16#F#))))
             else (Valid => False)),
         when 16#1F# => (Valid => True, Inst => (Op => Op_Int,      D_U8 => U8 (W0 and 16#FF#))),
         when others => (Valid => False));

   function Decode_Nib8 (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#80# => (Valid => True, Inst => (Op => Op_Bandl,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#81# => (Valid => True, Inst => (Op => Op_Bandh,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#82# => (Valid => True, Inst => (Op => Op_And,    A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#83# => (Valid => True, Inst => (Op => Op_Andccr, D_U8 => U8 (W0 and 16#FF#))),
         when 16#87# => (Valid => True, Inst => (Op => Op_Stilm,  D_U8 => U8 (W0 and 16#FF#))),
         when 16#88# => (Valid => True, Inst => (Op => Op_Btstl,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#89# => (Valid => True, Inst => (Op => Op_Btsth,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#8B# => (Valid => True, Inst => (Op => Op_Mov,    A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#8C# => (Valid => True, Inst => (Op => Op_Ldm0,   D_U8 => U8 (W0 and 16#FF#))),
         when 16#8D# => (Valid => True, Inst => (Op => Op_Ldm1,   D_U8 => U8 (W0 and 16#FF#))),
         when 16#8E# => (Valid => True, Inst => (Op => Op_Stm0,   D_U8 => U8 (W0 and 16#FF#))),
         when 16#8F# => (Valid => True, Inst => (Op => Op_Stm1,   D_U8 => U8 (W0 and 16#FF#))),
         when others => (Valid => False));

   function Decode_Nib97 (W0 : U16) return Decode_Result is
     (if    W0 = 16#9720# then (Valid => True, Inst => (Op => Op_Ret))
      elsif W0 = 16#9730# then (Valid => True, Inst => (Op => Op_Reti))
      else
        (case Shift_Right (W0, 4) is
            when 16#970# => (Valid => True, Inst => (Op => Op_Jmp_Reg,  E_Ri => U4 (W0 and 16#F#))),
            when 16#971# => (Valid => True, Inst => (Op => Op_Call_Reg, E_Ri => U4 (W0 and 16#F#))),
            when 16#974# => (Valid => True, Inst => (Op => Op_Div0s,    E_Ri => U4 (W0 and 16#F#))),
            when 16#975# => (Valid => True, Inst => (Op => Op_Div0u,    E_Ri => U4 (W0 and 16#F#))),
            when 16#976# => (Valid => True, Inst => (Op => Op_Div1,     E_Ri => U4 (W0 and 16#F#))),
            when 16#977# => (Valid => True, Inst => (Op => Op_Div2,     E_Ri => U4 (W0 and 16#F#))),
            when 16#978# => (Valid => True, Inst => (Op => Op_Extsb,    E_Ri => U4 (W0 and 16#F#))),
            when 16#979# => (Valid => True, Inst => (Op => Op_Extub,    E_Ri => U4 (W0 and 16#F#))),
            when 16#97A# => (Valid => True, Inst => (Op => Op_Extsh,    E_Ri => U4 (W0 and 16#F#))),
            when 16#97B# => (Valid => True, Inst => (Op => Op_Extuh,    E_Ri => U4 (W0 and 16#F#))),
            when others  => (Valid => False)));

   function Decode_Nib9 (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#90# => (Valid => True, Inst => (Op => Op_Borl,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#91# => (Valid => True, Inst => (Op => Op_Borh,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#92# => (Valid => True, Inst => (Op => Op_Or,    A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#93# => (Valid => True, Inst => (Op => Op_Orccr, D_U8 => U8 (W0 and 16#FF#))),
         when 16#97# => Decode_Nib97 (W0),
         when 16#9A# => (Valid => True, Inst => (Op => Op_Eor,   A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#9F# =>
            (if    W0 = 16#9F60# then (Valid => True, Inst => (Op => Op_Div3))
             elsif W0 = 16#9F70# then (Valid => True, Inst => (Op => Op_Div4s))
             elsif W0 = 16#9F90# then (Valid => True, Inst => (Op => Op_Leave))
             elsif W0 = 16#9FA0# then (Valid => True, Inst => (Op => Op_Nop))
             else (Valid => False)),
         when others => (Valid => False));

   function Decode_NibA (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#A3# => (Valid => True, Inst => (Op => Op_Addsp,    D_U8 => U8 (W0 and 16#FF#))),
         when 16#A4# => (Valid => True, Inst => (Op => Op_Add_Imm,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#A5# => (Valid => True, Inst => (Op => Op_Add2_Imm, C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#A6# => (Valid => True, Inst => (Op => Op_Add,      A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#A7# => (Valid => True, Inst => (Op => Op_Addc,     A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#A8# => (Valid => True, Inst => (Op => Op_Cmp_Imm,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#A9# => (Valid => True, Inst => (Op => Op_Cmp2_Imm, C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#AA# => (Valid => True, Inst => (Op => Op_Cmp,      A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#AB# => (Valid => True, Inst => (Op => Op_Mulu,     A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#AC# => (Valid => True, Inst => (Op => Op_Sub,      A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#AD# => (Valid => True, Inst => (Op => Op_Subc,     A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#AF# => (Valid => True, Inst => (Op => Op_Mul,      A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when others => (Valid => False));

   function Decode_NibB (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#B0# => (Valid => True, Inst => (Op => Op_Lsr_Imm,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#B1# => (Valid => True, Inst => (Op => Op_Lsr2_Imm, C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#B2# => (Valid => True, Inst => (Op => Op_Lsr_Reg,  A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#B3# =>
            (if Is_Valid_Sys (U4 (Shift_Right (W0, 4) and 16#F#)) then
                (Valid => True, Inst => (Op => Op_Mov_To_Sys, S_Reg => To_Sys (U4 (Shift_Right (W0, 4) and 16#F#)), S_Ri => U4 (W0 and 16#F#)))
             else (Valid => False)),
         when 16#B4# => (Valid => True, Inst => (Op => Op_Lsl_Imm,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#B5# => (Valid => True, Inst => (Op => Op_Lsl2_Imm, C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#B6# => (Valid => True, Inst => (Op => Op_Lsl_Reg,  A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when 16#B7# =>
            (if Is_Valid_Sys (U4 (Shift_Right (W0, 4) and 16#F#))
               and then (W0 and 16#F0#) /= 0 then
                (Valid => True, Inst => (Op => Op_Mov_From_Sys, S_Reg => To_Sys (U4 (Shift_Right (W0, 4) and 16#F#)), S_Ri => U4 (W0 and 16#F#)))
             else (Valid => False)),
         when 16#B8# => (Valid => True, Inst => (Op => Op_Asr_Imm,  C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#B9# => (Valid => True, Inst => (Op => Op_Asr2_Imm, C_U4 => U4 (Shift_Right (W0, 4) and 16#F#), C_Ri => U4 (W0 and 16#F#))),
         when 16#BA# => (Valid => True, Inst => (Op => Op_Asr_Reg,  A_Rj => U4 (Shift_Right (W0, 4) and 16#F#), A_Ri => U4 (W0 and 16#F#))),
         when others => (Valid => False));

   function Decode_NibE (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 8) is
         when 16#E0# => (Valid => True, Inst => (Op => Op_Bra, D_U8 => U8 (W0 and 16#FF#))),
         when 16#E2# => (Valid => True, Inst => (Op => Op_Beq, D_U8 => U8 (W0 and 16#FF#))),
         when 16#E3# => (Valid => True, Inst => (Op => Op_Bne, D_U8 => U8 (W0 and 16#FF#))),
         when 16#E4# => (Valid => True, Inst => (Op => Op_Bc,  D_U8 => U8 (W0 and 16#FF#))),
         when 16#E5# => (Valid => True, Inst => (Op => Op_Bnc, D_U8 => U8 (W0 and 16#FF#))),
         when 16#EA# => (Valid => True, Inst => (Op => Op_Blt, D_U8 => U8 (W0 and 16#FF#))),
         when 16#EB# => (Valid => True, Inst => (Op => Op_Bge, D_U8 => U8 (W0 and 16#FF#))),
         when 16#EC# => (Valid => True, Inst => (Op => Op_Ble, D_U8 => U8 (W0 and 16#FF#))),
         when 16#ED# => (Valid => True, Inst => (Op => Op_Bgt, D_U8 => U8 (W0 and 16#FF#))),
         when 16#EE# => (Valid => True, Inst => (Op => Op_Bls, D_U8 => U8 (W0 and 16#FF#))),
         when 16#EF# => (Valid => True, Inst => (Op => Op_Bhi, D_U8 => U8 (W0 and 16#FF#))),
         when others => (Valid => False));

   function Decode_Len1 (W0 : U16) return Decode_Result is
     (case Shift_Right (W0, 12) is
         when 16#0# => Decode_Nib0 (W0),
         when 16#1# => Decode_Nib1 (W0),
         when 16#2# => (Valid => True, Inst => (Op => Op_Ld_R14,   B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#3# => (Valid => True, Inst => (Op => Op_St_R14,   B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#4# => (Valid => True, Inst => (Op => Op_Lduh_R14, B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#5# => (Valid => True, Inst => (Op => Op_Sth_R14,  B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#6# => (Valid => True, Inst => (Op => Op_Ldub_R14, B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#7# => (Valid => True, Inst => (Op => Op_Stb_R14,  B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#8# => Decode_Nib8 (W0),
         when 16#9# => Decode_Nib9 (W0),
         when 16#A# => Decode_NibA (W0),
         when 16#B# => Decode_NibB (W0),
         when 16#C# => (Valid => True, Inst => (Op => Op_Ldi8,     B_Ri => U4 (W0 and 16#F#), B_Imm8 => U8 (Shift_Right (W0, 4) and 16#FF#))),
         when 16#D# =>
            (if (W0 and 16#0800#) = 0 then
                (Valid => True, Inst => (Op => Op_Call_Rel, F_Disp11 => U11 (W0 and 16#07FF#)))
             else (Valid => False)),
         when 16#E# => Decode_NibE (W0),
         when others => (Valid => False));

   function Decode (Enc : Encoded_Inst) return Decode_Result is
     (case Enc.Len is
         when 3 =>
            (if Shift_Right (Enc.W0, 4) = 16#9F8# then
                (Valid => True,
                 Inst  => (Op      => Op_Ldi32,
                           I32_Ri  => U4 (Enc.W0 and 16#F#),
                           I32_Val => Shift_Left (U32 (Enc.W1), 16) or U32 (Enc.W2)))
             else (Valid => False)),
         when 2 =>
            (if Shift_Right (Enc.W0, 8) = 16#9B# and then Enc.W2 = 0 then
                (Valid => True,
                 Inst  => (Op      => Op_Ldi20,
                           I20_Ri  => U4 (Enc.W0 and 16#F#),
                           I20_Val => U20 (Shift_Left (U32 (Shift_Right (Enc.W0, 4) and 16#F#), 16) or U32 (Enc.W1))))
             else (Valid => False)),
         when 1 =>
            (if Enc.W1 = 0 and then Enc.W2 = 0 then Decode_Len1 (Enc.W0)
             else (Valid => False)));

   subtype Op_Group_Z_Imm is Op_Kind range Op_Nop .. Op_Ldi32;
   subtype Op_Group_A     is Op_Kind range Op_Mov .. Op_Stb_R13;
   subtype Op_Group_B     is Op_Kind range Op_Ld_R14 .. Op_Stb_R14;
   subtype Op_Group_C     is Op_Kind range Op_Ld_R15 .. Op_Borh;
   subtype Op_Group_E_Sys is Op_Kind range Op_Jmp_Reg .. Op_Pop_Sys;
   subtype Op_Group_D_F   is Op_Kind range Op_Enter .. Op_Call_Rel;

   function Encode_Z_Imm (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Inst.Op in Op_Group_Z_Imm,
     Post => Encode_Z_Imm'Result.Len = Expected_Len (Inst)
       and then Decode (Encode_Z_Imm'Result) = (Valid => True, Inst => Inst)
   is
   begin
      case Op_Group_Z_Imm'(Inst.Op) is
         when Op_Nop   => return Enc1 (16#9FA0#);
         when Op_Ret   => return Enc1 (16#9720#);
         when Op_Reti  => return Enc1 (16#9730#);
         when Op_Leave => return Enc1 (16#9F90#);
         when Op_Div3  => return Enc1 (16#9F60#);
         when Op_Div4s => return Enc1 (16#9F70#);
         when Op_Ldi8  => return Enc_B (16#C#, Inst.B_Imm8, Inst.B_Ri);
         when Op_Ldi20 =>
            return (Len => 2,
                    W0  => 16#9B00# or Shift_Left (U16 (Shift_Right (U32 (Inst.I20_Val), 16)), 4) or U16 (Inst.I20_Ri),
                    W1  => U16 (U32 (Inst.I20_Val) and 16#FFFF#),
                    W2  => 0);
         when Op_Ldi32 =>
            return (Len => 3,
                    W0  => 16#9F80# or U16 (Inst.I32_Ri),
                    W1  => U16 (Shift_Right (Inst.I32_Val, 16)),
                    W2  => U16 (Inst.I32_Val and 16#FFFF#));
      end case;
   end Encode_Z_Imm;

   function Encode_A (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Inst.Op in Op_Group_A,
     Post => Encode_A'Result.Len = Expected_Len (Inst)
       and then Decode (Encode_A'Result) = (Valid => True, Inst => Inst)
   is
   begin
      case Op_Group_A'(Inst.Op) is
         when Op_Mov      => return Enc_A (16#8B#, Inst.A_Rj, Inst.A_Ri);
         when Op_Add      => return Enc_A (16#A6#, Inst.A_Rj, Inst.A_Ri);
         when Op_Addc     => return Enc_A (16#A7#, Inst.A_Rj, Inst.A_Ri);
         when Op_Sub      => return Enc_A (16#AC#, Inst.A_Rj, Inst.A_Ri);
         when Op_Subc     => return Enc_A (16#AD#, Inst.A_Rj, Inst.A_Ri);
         when Op_Cmp      => return Enc_A (16#AA#, Inst.A_Rj, Inst.A_Ri);
         when Op_Mul      => return Enc_A (16#AF#, Inst.A_Rj, Inst.A_Ri);
         when Op_Mulu     => return Enc_A (16#AB#, Inst.A_Rj, Inst.A_Ri);
         when Op_And      => return Enc_A (16#82#, Inst.A_Rj, Inst.A_Ri);
         when Op_Or       => return Enc_A (16#92#, Inst.A_Rj, Inst.A_Ri);
         when Op_Eor      => return Enc_A (16#9A#, Inst.A_Rj, Inst.A_Ri);
         when Op_Lsl_Reg  => return Enc_A (16#B6#, Inst.A_Rj, Inst.A_Ri);
         when Op_Lsr_Reg  => return Enc_A (16#B2#, Inst.A_Rj, Inst.A_Ri);
         when Op_Asr_Reg  => return Enc_A (16#BA#, Inst.A_Rj, Inst.A_Ri);
         when Op_Ld       => return Enc_A (16#04#, Inst.A_Rj, Inst.A_Ri);
         when Op_Lduh     => return Enc_A (16#05#, Inst.A_Rj, Inst.A_Ri);
         when Op_Ldub     => return Enc_A (16#06#, Inst.A_Rj, Inst.A_Ri);
         when Op_St       => return Enc_A (16#14#, Inst.A_Rj, Inst.A_Ri);
         when Op_Sth      => return Enc_A (16#15#, Inst.A_Rj, Inst.A_Ri);
         when Op_Stb      => return Enc_A (16#16#, Inst.A_Rj, Inst.A_Ri);
         when Op_Ld_R13   => return Enc_A (16#00#, Inst.A_Rj, Inst.A_Ri);
         when Op_Lduh_R13 => return Enc_A (16#01#, Inst.A_Rj, Inst.A_Ri);
         when Op_Ldub_R13 => return Enc_A (16#02#, Inst.A_Rj, Inst.A_Ri);
         when Op_St_R13   => return Enc_A (16#10#, Inst.A_Rj, Inst.A_Ri);
         when Op_Sth_R13  => return Enc_A (16#11#, Inst.A_Rj, Inst.A_Ri);
         when Op_Stb_R13  => return Enc_A (16#12#, Inst.A_Rj, Inst.A_Ri);
      end case;
   end Encode_A;

   function Encode_B (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Inst.Op in Op_Group_B,
     Post => Encode_B'Result.Len = Expected_Len (Inst)
       and then Decode (Encode_B'Result) = (Valid => True, Inst => Inst)
   is
   begin
      case Op_Group_B'(Inst.Op) is
         when Op_Ld_R14   => return Enc_B (16#2#, Inst.B_Imm8, Inst.B_Ri);
         when Op_Lduh_R14 => return Enc_B (16#4#, Inst.B_Imm8, Inst.B_Ri);
         when Op_Ldub_R14 => return Enc_B (16#6#, Inst.B_Imm8, Inst.B_Ri);
         when Op_St_R14   => return Enc_B (16#3#, Inst.B_Imm8, Inst.B_Ri);
         when Op_Sth_R14  => return Enc_B (16#5#, Inst.B_Imm8, Inst.B_Ri);
         when Op_Stb_R14  => return Enc_B (16#7#, Inst.B_Imm8, Inst.B_Ri);
      end case;
   end Encode_B;

   function Encode_C (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Inst.Op in Op_Group_C,
     Post => Encode_C'Result.Len = Expected_Len (Inst)
       and then Decode (Encode_C'Result) = (Valid => True, Inst => Inst)
   is
   begin
      case Op_Group_C'(Inst.Op) is
         when Op_Ld_R15   => return Enc_C (16#03#, Inst.C_U4, Inst.C_Ri);
         when Op_St_R15   => return Enc_C (16#13#, Inst.C_U4, Inst.C_Ri);
         when Op_Add_Imm  => return Enc_C (16#A4#, Inst.C_U4, Inst.C_Ri);
         when Op_Add2_Imm => return Enc_C (16#A5#, Inst.C_U4, Inst.C_Ri);
         when Op_Cmp_Imm  => return Enc_C (16#A8#, Inst.C_U4, Inst.C_Ri);
         when Op_Cmp2_Imm => return Enc_C (16#A9#, Inst.C_U4, Inst.C_Ri);
         when Op_Lsl_Imm  => return Enc_C (16#B4#, Inst.C_U4, Inst.C_Ri);
         when Op_Lsl2_Imm => return Enc_C (16#B5#, Inst.C_U4, Inst.C_Ri);
         when Op_Lsr_Imm  => return Enc_C (16#B0#, Inst.C_U4, Inst.C_Ri);
         when Op_Lsr2_Imm => return Enc_C (16#B1#, Inst.C_U4, Inst.C_Ri);
         when Op_Asr_Imm  => return Enc_C (16#B8#, Inst.C_U4, Inst.C_Ri);
         when Op_Asr2_Imm => return Enc_C (16#B9#, Inst.C_U4, Inst.C_Ri);
         when Op_Btstl    => return Enc_C (16#88#, Inst.C_U4, Inst.C_Ri);
         when Op_Btsth    => return Enc_C (16#89#, Inst.C_U4, Inst.C_Ri);
         when Op_Bandl    => return Enc_C (16#80#, Inst.C_U4, Inst.C_Ri);
         when Op_Bandh    => return Enc_C (16#81#, Inst.C_U4, Inst.C_Ri);
         when Op_Borl     => return Enc_C (16#90#, Inst.C_U4, Inst.C_Ri);
         when Op_Borh     => return Enc_C (16#91#, Inst.C_U4, Inst.C_Ri);
      end case;
   end Encode_C;

   function Encode_E_Sys (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Inst.Op in Op_Group_E_Sys and then Is_Whitelisted (Inst),
     Post => Encode_E_Sys'Result.Len = Expected_Len (Inst)
       and then Decode (Encode_E_Sys'Result) = (Valid => True, Inst => Inst)
   is
   begin
      case Op_Group_E_Sys'(Inst.Op) is
         when Op_Jmp_Reg      => return Enc_E (16#970#, Inst.E_Ri);
         when Op_Call_Reg     => return Enc_E (16#971#, Inst.E_Ri);
         when Op_Push_Reg     => return Enc_E (16#170#, Inst.E_Ri);
         when Op_Pop_Reg      => return Enc_E (16#070#, Inst.E_Ri);
         when Op_Mov_From_PS  => return Enc_E (16#171#, Inst.E_Ri);
         when Op_Div0s        => return Enc_E (16#974#, Inst.E_Ri);
         when Op_Div0u        => return Enc_E (16#975#, Inst.E_Ri);
         when Op_Div1         => return Enc_E (16#976#, Inst.E_Ri);
         when Op_Div2         => return Enc_E (16#977#, Inst.E_Ri);
         when Op_Extsb        => return Enc_E (16#978#, Inst.E_Ri);
         when Op_Extub        => return Enc_E (16#979#, Inst.E_Ri);
         when Op_Extsh        => return Enc_E (16#97A#, Inst.E_Ri);
         when Op_Extuh        => return Enc_E (16#97B#, Inst.E_Ri);
         when Op_Mov_To_Sys   => return Enc_A (16#B3#, Sys_Code (Inst.S_Reg), Inst.S_Ri);
         when Op_Mov_From_Sys => return Enc_A (16#B7#, Sys_Code (Inst.S_Reg), Inst.S_Ri);
         when Op_Push_Sys     => return Enc_E (16#178#, Sys_Code (Inst.PS_Reg));
         when Op_Pop_Sys      => return Enc_E (16#078#, Sys_Code (Inst.PS_Reg));
      end case;
   end Encode_E_Sys;

   function Encode_D_F (Inst : Instruction) return Encoded_Inst
   with
     Pre  => Inst.Op in Op_Group_D_F,
     Post => Encode_D_F'Result.Len = Expected_Len (Inst)
       and then Decode (Encode_D_F'Result) = (Valid => True, Inst => Inst)
   is
   begin
      case Op_Group_D_F'(Inst.Op) is
         when Op_Enter    => return Enc_D (16#0F#, Inst.D_U8);
         when Op_Addsp    => return Enc_D (16#A3#, Inst.D_U8);
         when Op_Int      => return Enc_D (16#1F#, Inst.D_U8);
         when Op_Orccr    => return Enc_D (16#93#, Inst.D_U8);
         when Op_Andccr   => return Enc_D (16#83#, Inst.D_U8);
         when Op_Stilm    => return Enc_D (16#87#, Inst.D_U8);
         when Op_Ldm0     => return Enc_D (16#8C#, Inst.D_U8);
         when Op_Ldm1     => return Enc_D (16#8D#, Inst.D_U8);
         when Op_Stm0     => return Enc_D (16#8E#, Inst.D_U8);
         when Op_Stm1     => return Enc_D (16#8F#, Inst.D_U8);
         when Op_Bra      => return Enc_D (16#E0#, Inst.D_U8);
         when Op_Beq      => return Enc_D (16#E2#, Inst.D_U8);
         when Op_Bne      => return Enc_D (16#E3#, Inst.D_U8);
         when Op_Bc       => return Enc_D (16#E4#, Inst.D_U8);
         when Op_Bnc      => return Enc_D (16#E5#, Inst.D_U8);
         when Op_Blt      => return Enc_D (16#EA#, Inst.D_U8);
         when Op_Bge      => return Enc_D (16#EB#, Inst.D_U8);
         when Op_Ble      => return Enc_D (16#EC#, Inst.D_U8);
         when Op_Bgt      => return Enc_D (16#ED#, Inst.D_U8);
         when Op_Bls      => return Enc_D (16#EE#, Inst.D_U8);
         when Op_Bhi      => return Enc_D (16#EF#, Inst.D_U8);
         when Op_Call_Rel => return Enc_F (Inst.F_Disp11);
      end case;
   end Encode_D_F;

   function Encode (Inst : Instruction) return Encoded_Inst is
   begin
      case Inst.Op is
         when Op_Group_Z_Imm => return Encode_Z_Imm (Inst);
         when Op_Group_A     => return Encode_A (Inst);
         when Op_Group_B     => return Encode_B (Inst);
         when Op_Group_C     => return Encode_C (Inst);
         when Op_Group_E_Sys => return Encode_E_Sys (Inst);
         when Op_Group_D_F   => return Encode_D_F (Inst);
      end case;
   end Encode;

end Rujitsu_FR80_ISA;
