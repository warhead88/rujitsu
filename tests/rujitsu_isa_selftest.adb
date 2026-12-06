with Ada.Text_IO;
with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_TX19A_ISA;
with Rujitsu_FR80_ISA;

--  Host self-test: verifies Rujitsu TX19A and FR80 encoders/decoders against exact
--  byte sequences observed in stock Nikon D800 A/B 1.11 firmware and rejects
--  hard-excluded opcodes (FR30-only, FPU, LL/SC, TLB, unapproved CP0/sys regs).
procedure Rujitsu_ISA_Selftest is
   package TX renames Rujitsu_TX19A_ISA;
   package FR renames Rujitsu_FR80_ISA;
   use type TX.Instruction;
   use type FR.Instruction;
   use type FR.Encoded_Len;

   Failed : Boolean := False;

   procedure Check_TX (Name : String; Inst : TX.Instruction; Expected : U32) is
      Got : constant U32 := TX.Encode (Inst);
      Dec : constant TX.Decode_Result := TX.Decode (Got);
   begin
      if Got /= Expected or else not Dec.Valid or else Dec.Inst /= Inst then
         Ada.Text_IO.Put_Line ("FAIL TX " & Name);
         Failed := True;
      end if;
   end Check_TX;

   procedure Check_TX_Reject (Name : String; Word : U32) is
      Dec : constant TX.Decode_Result := TX.Decode (Word);
   begin
      if Dec.Valid then
         Ada.Text_IO.Put_Line ("FAIL TX REJECT " & Name);
         Failed := True;
      end if;
   end Check_TX_Reject;

   procedure Check_FR
     (Name : String;
      Inst : FR.Instruction;
      Len  : FR.Encoded_Len;
      W0   : U16;
      W1   : U16 := 0;
      W2   : U16 := 0)
   is
      Got : constant FR.Encoded_Inst := FR.Encode (Inst);
      Dec : constant FR.Decode_Result := FR.Decode (Got);
   begin
      if Got.Len /= Len or else Got.W0 /= W0 or else Got.W1 /= W1 or else Got.W2 /= W2
        or else not Dec.Valid or else Dec.Inst /= Inst
      then
         Ada.Text_IO.Put_Line ("FAIL FR " & Name);
         Failed := True;
      end if;
   end Check_FR;

   procedure Check_FR_Reject (Name : String; W0 : U16) is
      Dec : constant FR.Decode_Result := FR.Decode ((Len => 1, W0 => W0, W1 => 0, W2 => 0));
   begin
      if Dec.Valid then
         Ada.Text_IO.Put_Line ("FAIL FR REJECT " & Name);
         Failed := True;
      end if;
   end Check_FR_Reject;

begin
   --  Stock D800 A 1.11 bytes (reset vector 0xBFC00000 & 0xBFC005AC..0xBFC005F8):
   Check_TX ("lui k0, 0xBFC0",   (Op => TX.Op_Lui,   L_Rt => 26, L_Imm16 => 16#BFC0#), 16#3C1A_BFC0#);
   Check_TX ("addiu k0, k0, 0x500", (Op => TX.Op_Addiu, I_Rt => 26, I_Rs => 26, Imm16 => 16#0500#), 16#275A_0500#);
   Check_TX ("jr k0",            (Op => TX.Op_Jr,    H_Rs => 26), 16#0340_0008#);
   Check_TX ("nop",              (Op => TX.Op_Nop), 16#0000_0000#);
   Check_TX ("mfc0 k1, Status",  (Op => TX.Op_Mfc0,  C_Rt => 27, C_Reg => TX.CP0_Status), 16#401B_6000#);
   Check_TX ("mtc0 t0, Status",  (Op => TX.Op_Mtc0,  C_Rt => 8,  C_Reg => TX.CP0_Status), 16#4088_6000#);
   Check_TX ("mtc0 t0, Cause",   (Op => TX.Op_Mtc0,  C_Rt => 8,  C_Reg => TX.CP0_Cause),  16#4088_6800#);
   Check_TX ("mtc0 t0, SSCR",    (Op => TX.Op_Mtc0,  C_Rt => 8,  C_Reg => TX.CP0_SSCR),   16#4088_B000#);
   Check_TX ("mtc0 zero, IER",   (Op => TX.Op_Mtc0,  C_Rt => 0,  C_Reg => TX.CP0_IER),    16#4080_4807#);
   Check_TX ("eret",             (Op => TX.Op_Eret), 16#4200_0018#);
   Check_TX ("sync at 0xBFC004BC", (Op => TX.Op_Sync), 16#0000_000F#);
   Check_TX ("wait",             (Op => TX.Op_Wait), 16#4200_0020#);
   Check_TX ("sb k1, 0x1913(k0)", (Op => TX.Op_Sb,   I_Rt => 27, I_Rs => 26, Imm16 => 16#1913#), 16#A35B_1913#);
   Check_TX ("sw k1, 0x110C(k0)", (Op => TX.Op_Sw,   I_Rt => 27, I_Rs => 26, Imm16 => 16#110C#), 16#AF5B_110C#);
   Check_TX ("sltu a0, a2, a0",  (Op => TX.Op_Sltu,  Rd => 4, Rs => 6, Rt => 4), 16#00C4_202B#);

   --  Hard-excluded TX19A opcodes must be rejected by Decode:
   Check_TX_Reject ("COP1 cvt.s.w",     16#4680_1020#);
   Check_TX_Reject ("COP1 lwc1",        16#C7BE_0040#);
   Check_TX_Reject ("unconfirmed SYNC stype", 16#0000_004F#);
   Check_TX_Reject ("TLB tlbwi",        16#4200_0002#);
   Check_TX_Reject ("LL",               16#C046_6461#);
   Check_TX_Reject ("SC",               16#E098_F6A0#);
   Check_TX_Reject ("LWL",              16#88B8_5654#);
   Check_TX_Reject ("unapproved CP0 Count", 16#4008_4800#);

   --  Stock D800 B 1.11 bytes (reset 0x00040000..0x000409D8 & flash writer):
   Check_FR ("ldi:32 0x50000000,r0", (Op => FR.Op_Ldi32, I32_Ri => 0, I32_Val => 16#5000_0000#), 3, 16#9F80#, 16#5000#, 16#0000#);
   Check_FR ("ldi:8 0x01,r1",        (Op => FR.Op_Ldi8,  B_Ri => 1, B_Imm8 => 16#01#), 1, 16#C011#);
   Check_FR ("sth r1,@r0",           (Op => FR.Op_Sth,   A_Rj => 0, A_Ri => 1), 1, 16#1501#);
   Check_FR ("mov rp,r1",            (Op => FR.Op_Mov_From_Sys, S_Reg => FR.Sys_RP, S_Ri => 1), 1, 16#B711#);
   Check_FR ("mov r0,tbr",           (Op => FR.Op_Mov_To_Sys,   S_Reg => FR.Sys_TBR, S_Ri => 0), 1, 16#B300#);
   Check_FR ("orccr 0x20",           (Op => FR.Op_Orccr,  D_U8 => 16#20#), 1, 16#9320#);
   Check_FR ("andccr 0xDF",          (Op => FR.Op_Andccr, D_U8 => 16#DF#), 1, 16#83DF#);
   Check_FR ("stilm 0x10",           (Op => FR.Op_Stilm,  D_U8 => 16#10#), 1, 16#8710#);
   Check_FR ("ldi:20 0x40185,r1",    (Op => FR.Op_Ldi20,  I20_Ri => 1, I20_Val => 16#40185#), 2, 16#9B41#, 16#0185#);
   Check_FR ("btstl 0x1,@r0",        (Op => FR.Op_Btstl,  C_U4 => 1, C_Ri => 0), 1, 16#8810#);
   Check_FR ("bandl 0xE,@r0",        (Op => FR.Op_Bandl,  C_U4 => 16#E#, C_Ri => 0), 1, 16#80E0#);
   Check_FR ("mov ps,r4",            (Op => FR.Op_Mov_From_PS, E_Ri => 4), 1, 16#1714#);
   Check_FR ("st rp,@-r15",          (Op => FR.Op_Push_Sys, PS_Reg => FR.Sys_RP), 1, 16#1781#);
   Check_FR ("ld @r15+,rp",          (Op => FR.Op_Pop_Sys,  PS_Reg => FR.Sys_RP), 1, 16#0781#);
   Check_FR ("int 0x40",             (Op => FR.Op_Int, D_U8 => 16#40#), 1, 16#1F40#);
   Check_FR ("ret",                  (Op => FR.Op_Ret), 1, 16#9720#);
   Check_FR ("reti",                 (Op => FR.Op_Reti), 1, 16#9730#);
   Check_FR ("nop",                  (Op => FR.Op_Nop), 1, 16#9FA0#);
   Check_FR ("ld @(r14,-20),r4",     (Op => FR.Op_Ld_R14, B_Ri => 4, B_Imm8 => 16#FB#), 1, 16#2FB4#);
   Check_FR ("enter 0xC",            (Op => FR.Op_Enter, D_U8 => 3), 1, 16#0F03#);

   --  Hard-excluded FR80 opcodes must be rejected by Decode:
   Check_FR_Reject ("FR30-only LDRES",  16#BC00#);
   Check_FR_Reject ("FR30-only STRES",  16#BD00#);
   Check_FR_Reject ("FR30-only COPOP",  16#9FC0#);
   Check_FR_Reject ("delayed RET:D",    16#9F20#);
   Check_FR_Reject ("delayed BRA:D",    16#F000#);
   Check_FR_Reject ("unapproved DMOV",  16#0800#);
   Check_FR_Reject ("unapproved SRCH0", 16#97C0#);
   Check_FR_Reject ("unconfirmed mov tbr,r0", 16#B700#);
   Check_FR_Reject ("unconfirmed push tbr",   16#1780#);
   Check_FR_Reject ("unconfirmed pop tbr",    16#0780#);
   Check_FR_Reject ("unapproved sys BP", 16#B360#);

   if Failed then
      raise Program_Error with "Rujitsu ISA selftest failed";
   end if;
   Ada.Text_IO.Put_Line ("Rujitsu ISA selftest passed (TX19A + FR80 stock bytes & exclusions)");
end Rujitsu_ISA_Selftest;
