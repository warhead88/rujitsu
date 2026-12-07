with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Rujitsu_Types;         use Rujitsu_Types;
with Rujitsu_Code_Buf;      use Rujitsu_Code_Buf;
with Rujitsu_IR;            use Rujitsu_IR;
with Rujitsu_IR_Verify;     use Rujitsu_IR_Verify;
with Rujitsu_IR_Interp;     use Rujitsu_IR_Interp;
with Rujitsu_TX19A_ISA;
with Rujitsu_TX19A_Codegen;
with Rujitsu_FR80_ISA;
with Rujitsu_FR80_Codegen;
with Rujitsu_Image;

--  Host self-test and differential artifact generator for D800-IR, its verifier,
--  its reference interpreter, and both TX19A & FR80 code generators.
--
--  Usage:
--    ./rujitsu/bin/rujitsu_codegen_selftest              (in-process checks only)
--    ./rujitsu/bin/rujitsu_codegen_selftest <emit_dir>   (also writes TX/FR .bin + cases.tsv)
procedure Rujitsu_Codegen_Selftest is
   procedure Run_Main is
   package TX_ISA renames Rujitsu_TX19A_ISA;
   package TX_CG  renames Rujitsu_TX19A_Codegen;
   package FR_ISA renames Rujitsu_FR80_ISA;
   package FR_CG  renames Rujitsu_FR80_Codegen;
   use type TX_ISA.Op_Kind;
   use type TX_CG.Codegen_Status;
   use type FR_CG.Codegen_Status;

   Base_Addr : constant U32 := 16#0001_0000#;
   Failed    : Boolean := False;
   Emit_Mode : constant Boolean := Ada.Command_Line.Argument_Count >= 1;
   Emit_Dir  : constant String :=
     (if Emit_Mode then Ada.Command_Line.Argument (1) else "");
   Cases_File    : Ada.Text_IO.File_Type;
   Sections_File : Ada.Text_IO.File_Type;
   Isr_File      : Ada.Text_IO.File_Type;

   procedure Fail (Msg : String) is
   begin
      Ada.Text_IO.Put_Line ("FAIL: " & Msg);
      Failed := True;
   end Fail;

   function Hex_U32 (V : U32) return String is
      Digits_Str : constant String := "0123456789ABCDEF";
      Res        : String (1 .. 10) := "0x00000000";
      Tmp        : U32 := V;
   begin
      for I in reverse 3 .. 10 loop
         Res (I) := Digits_Str (Natural (Tmp and 16#F#) + 1);
         Tmp := Shift_Right (Tmp, 4);
      end loop;
      return Res;
   end Hex_U32;

   --  Tiny IR builder helpers
   procedure Add_Inst (F : in out IR_Function; B : Block_Id; Inst : Rujitsu_IR.Instruction) is
      Idx : constant Inst_Index := F.Inst_Count;
   begin
      if F.Blocks (B).Inst_Count = 0 then
         F.Blocks (B).First_Inst := Idx;
      end if;
      F.Insts (Idx) := Inst;
      F.Inst_Count := F.Inst_Count + 1;
      F.Blocks (B).Inst_Count := F.Blocks (B).Inst_Count + 1;
   end Add_Inst;

   --  Verify every byte of emitted TX19A code decodes via Gold TX19A decoder
   --  and obeys the explicit NOP delay-slot rule after every branch/jump.
   procedure Audit_TX19A_Binary (Name : String; Buf : Code_Buffer) is
      Off       : Natural := 0;
      Prev_Ctrl : Boolean := False;
   begin
      if Buf.Overflow or else Buf.Len = 0 or else Buf.Len mod 4 /= 0 then
         Fail (Name & " TX19A invalid buffer length");
         return;
      end if;
      while Off < Buf.Len loop
         declare
            Word : constant U32 := Read_U32 (Buf, Off);
            Dec  : constant TX_ISA.Decode_Result := TX_ISA.Decode (Word);
         begin
            if not Dec.Valid then
               Fail (Name & " TX19A non-whitelisted word " & Hex_U32 (Word) & " at" & Off'Image);
               return;
            end if;
            if Prev_Ctrl and then Dec.Inst.Op /= TX_ISA.Op_Nop then
               Fail (Name & " TX19A missing NOP delay slot at" & Off'Image);
               return;
            end if;
            Prev_Ctrl := Dec.Inst.Op in
              TX_ISA.Op_Beq | TX_ISA.Op_Bne | TX_ISA.Op_Blez | TX_ISA.Op_Bgtz | TX_ISA.Op_Bltz
              | TX_ISA.Op_J | TX_ISA.Op_Jal | TX_ISA.Op_Jr | TX_ISA.Op_Jalr;
         end;
         Off := Off + 4;
      end loop;
      if Prev_Ctrl then
         Fail (Name & " TX19A trailing branch/jump without NOP");
      end if;
   end Audit_TX19A_Binary;

   --  Verify every byte of emitted FR80 code decodes cleanly via Gold FR80 decoder.
   procedure Audit_FR80_Binary (Name : String; Buf : Code_Buffer) is
      Off : Natural := 0;
   begin
      if Buf.Overflow or else Buf.Len = 0 or else Buf.Len mod 2 /= 0 then
         Fail (Name & " FR80 invalid buffer length");
         return;
      end if;
      while Off < Buf.Len loop
         declare
            W0  : constant U16 := Read_U16 (Buf, Off);
            Enc : FR_ISA.Encoded_Inst := (Len => 1, W0 => W0, W1 => 0, W2 => 0);
            Dec : FR_ISA.Decode_Result;
         begin
            if Shift_Right (W0, 4) = 16#9F8# then
               if Off + 6 > Buf.Len then
                  Fail (Name & " FR80 truncated LDI:32 at" & Off'Image);
                  return;
               end if;
               Enc := (Len => 3, W0 => W0, W1 => Read_U16 (Buf, Off + 2), W2 => Read_U16 (Buf, Off + 4));
               Off := Off + 6;
            elsif Shift_Right (W0, 8) = 16#9B# then
               if Off + 4 > Buf.Len then
                  Fail (Name & " FR80 truncated LDI:20 at" & Off'Image);
                  return;
               end if;
               Enc := (Len => 2, W0 => W0, W1 => Read_U16 (Buf, Off + 2), W2 => 0);
               Off := Off + 4;
            else
               Off := Off + 2;
            end if;
            Dec := FR_ISA.Decode (Enc);
            if not Dec.Valid then
               Fail (Name & " FR80 non-whitelisted op at" & Off'Image);
               return;
            end if;
         end;
      end loop;
   end Audit_FR80_Binary;

   procedure Write_Binary (Path : String; Buf : Code_Buffer) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
      S : Stream_Access;
   begin
      Create (F, Out_File, Path);
      S := Stream (F);
      for I in 0 .. Buf.Len - 1 loop
         U8'Write (S, Buf.Data (I));
      end loop;
      Close (F);
   end Write_Binary;

   procedure Record_Case
     (Mod_Name : String;
      Case_Tag : String;
      TX_Off   : Natural;
      FR_Off   : Natural;
      A0, A1, A2, A3 : U32;
      Expected : U32)
   is
   begin
      if Emit_Mode then
         Ada.Text_IO.Put_Line
           (Cases_File,
            Mod_Name & ASCII.HT & Case_Tag & ASCII.HT
            & Hex_U32 (Base_Addr + U32 (TX_Off)) & ASCII.HT
            & Hex_U32 (Base_Addr + U32 (FR_Off)) & ASCII.HT
            & Hex_U32 (A0) & ASCII.HT & Hex_U32 (A1) & ASCII.HT
            & Hex_U32 (A2) & ASCII.HT & Hex_U32 (A3) & ASCII.HT
            & Hex_U32 (Expected));
      end if;
   end Record_Case;

   procedure Run_Interp_Case
     (Name     : String;
      M        : IR_Module;
      Func     : Func_Id;
      TX_Off   : Natural;
      FR_Off   : Natural;
      Mod_Name : String;
      A0       : U32 := 0;
      A1       : U32 := 0;
      A2       : U32 := 0;
      A3       : U32 := 0;
      Expected : U32)
   is
      Mem : Machine_Memory;
      Res : Exec_Result;
   begin
      Init_Memory (Mem);
      Execute_Function (M, Func, (0 => A0, 1 => A1, 2 => A2, 3 => A3, others => 0), Mem, 100_000, Res);
      if Res.Status /= Status_OK or else not Res.Has_Return or else Res.Return_Val /= Expected then
         Fail (Mod_Name & "/" & Name & " interp status=" & Res.Status'Image
               & " got=" & Hex_U32 (Res.Return_Val) & " expected=" & Hex_U32 (Expected));
      else
         Record_Case (Mod_Name, Name, TX_Off, FR_Off, A0, A1, A2, A3, Expected);
      end if;
   end Run_Interp_Case;

   procedure Compile_And_Audit
     (Mod_Name : String;
      M        : IR_Module;
      TX_Offs  : out TX_CG.Func_Offset_Array;
      FR_Offs  : out FR_CG.Func_Offset_Array)
   is
      VRes  : constant Verify_Result := Verify_Module (M);
      TX_B  : Code_Buffer;
      FR_B  : Code_Buffer;
      TX_St : TX_CG.Codegen_Status;
      FR_St : FR_CG.Codegen_Status;
   begin
      TX_Offs := (others => 0);
      FR_Offs := (others => 0);
      if not VRes.OK then
         Fail (Mod_Name & " Verify_Module failed: " & VRes.Err'Image);
         return;
      end if;

      TX_CG.Compile_Module (M, Base_Addr, TX_B, TX_Offs, TX_St);
      if TX_St /= TX_CG.Codegen_OK then
         Fail (Mod_Name & " TX19A compile failed: " & TX_St'Image);
         return;
      end if;
      Audit_TX19A_Binary (Mod_Name, TX_B);

      FR_CG.Compile_Module (M, Base_Addr, FR_B, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_OK then
         Fail (Mod_Name & " FR80 compile failed: " & FR_St'Image);
         return;
      end if;
      Audit_FR80_Binary (Mod_Name, FR_B);

      if Emit_Mode then
         Write_Binary (Emit_Dir & "/" & Mod_Name & "_tx.bin", TX_B);
         Write_Binary (Emit_Dir & "/" & Mod_Name & "_fr.bin", FR_B);
      end if;
   end Compile_And_Audit;

   --  0. Negative IR Verifier checks
   procedure Test_Negative_Verifier is
      M : IR_Module;
      R : Verify_Result;
   begin
      --  Empty module
      R := Verify_Module (M);
      if R.OK or else R.Err /= Err_No_Functions then
         Fail ("neg empty module");
      end if;

      --  0 blocks
      M.Func_Count := 1;
      R := Verify_Module (M);
      if R.OK or else R.Err /= Err_No_Blocks then
         Fail ("neg no blocks");
      end if;

      --  Type mismatch in BinOp (Ty_U32 + Ty_I32)
      M.Funcs (0).Block_Count := 1;
      M.Funcs (0).VReg_Count  := 3;
      M.Funcs (0).VReg_Types (0) := Ty_U32;
      M.Funcs (0).VReg_Types (1) := Ty_I32;
      M.Funcs (0).VReg_Types (2) := Ty_U32;
      Add_Inst (M.Funcs (0), 0, Make_BinOp (2, Bin_Add, 0, 1));
      M.Funcs (0).Blocks (0).Term := Make_Ret_Void;
      R := Verify_Module (M);
      if R.OK or else R.Err /= Err_Invalid_Inst then
         Fail ("neg binop type mismatch");
      end if;

      --  Invalid jump target
      M.Funcs (0).Inst_Count := 0;
      M.Funcs (0).Blocks (0).Inst_Count := 0;
      M.Funcs (0).Blocks (0).Term := Make_Jump (5);
      R := Verify_Module (M);
      if R.OK or else R.Err /= Err_Invalid_Terminator then
         Fail ("neg invalid jump target");
      end if;

      --  Return value mismatch
      M.Funcs (0).Has_Return := True;
      M.Funcs (0).Return_Type := Ty_U32;
      M.Funcs (0).Blocks (0).Term := Make_Ret_Val (1); -- Ty_I32 != Ty_U32
      R := Verify_Module (M);
      if R.OK or else R.Err /= Err_Invalid_Terminator then
         Fail ("neg return type mismatch");
      end if;
   end Test_Negative_Verifier;

   --  0b. Call-order verification: direct/mutual recursion must be rejected,
   --      while a strictly acyclic call DAG must be accepted with decreasing ranks.
   procedure Test_Call_Order_Verifier is
      R       : Verify_Result;
      No_Args : constant Call_Arg_Array := (others => 0);
   begin
      --  Direct recursion: func 0 calls itself.
      declare
         M : IR_Module;
      begin
         M.Func_Count := 1;
         M.Funcs (0).Block_Count := 1;
         Add_Inst (M.Funcs (0), 0, Make_Call (False, 0, 0, 0, No_Args));
         M.Funcs (0).Blocks (0).Term := Make_Ret_Void;
         R := Verify_Module (M);
         if R.OK or else R.Err /= Err_Recursion_Detected then
            Fail ("recursion direct: OK=" & Boolean'Image (R.OK) & " err=" & R.Err'Image);
         end if;
      end;

      --  Mutual recursion: func 0 calls 1 and func 1 calls 0.
      declare
         M : IR_Module;
      begin
         M.Func_Count := 2;
         M.Funcs (0).Block_Count := 1;
         Add_Inst (M.Funcs (0), 0, Make_Call (False, 0, 1, 0, No_Args));
         M.Funcs (0).Blocks (0).Term := Make_Ret_Void;
         M.Funcs (1).Block_Count := 1;
         Add_Inst (M.Funcs (1), 0, Make_Call (False, 0, 0, 0, No_Args));
         M.Funcs (1).Blocks (0).Term := Make_Ret_Void;
         R := Verify_Module (M);
         if R.OK or else R.Err /= Err_Recursion_Detected then
            Fail ("recursion mutual: OK=" & Boolean'Image (R.OK) & " err=" & R.Err'Image);
         end if;
      end;

      --  Acyclic DAG with forward calls (0 -> {1, 2}, 1 -> 2). Forward
      --  targets force rank propagation across several fixpoint rounds.
      declare
         M : IR_Module;
      begin
         M.Func_Count := 3;
         M.Funcs (0).Block_Count := 1;
         Add_Inst (M.Funcs (0), 0, Make_Call (False, 0, 1, 0, No_Args));
         Add_Inst (M.Funcs (0), 0, Make_Call (False, 0, 2, 0, No_Args));
         M.Funcs (0).Blocks (0).Term := Make_Ret_Void;
         M.Funcs (1).Block_Count := 1;
         Add_Inst (M.Funcs (1), 0, Make_Call (False, 0, 2, 0, No_Args));
         M.Funcs (1).Blocks (0).Term := Make_Ret_Void;
         M.Funcs (2).Block_Count := 1;
         M.Funcs (2).Blocks (0).Term := Make_Ret_Void;
         R := Verify_Module (M);
         if not R.OK or else R.Err /= Err_None then
            Fail ("recursion acyclic rejected: OK=" & Boolean'Image (R.OK) & " err=" & R.Err'Image);
         elsif not Is_Valid_Call_Order (M, R.Call_Ranks) then
            Fail ("recursion acyclic: returned Call_Ranks violate Is_Valid_Call_Order");
         elsif not (R.Call_Ranks (0) > R.Call_Ranks (1)
                    and then R.Call_Ranks (1) > R.Call_Ranks (2))
         then
            Fail ("recursion acyclic: ranks not strictly decreasing 0>1>2:"
                  & R.Call_Ranks (0)'Image & R.Call_Ranks (1)'Image
                  & R.Call_Ranks (2)'Image);
         end if;
      end;
   end Test_Call_Order_Verifier;

   --  0c. Global initializer metadata: malformed descriptors must be rejected
   --      with Err_Invalid_Global_Desc; valid Rodata/Data initializers accepted.
   procedure Test_Global_Init_Metadata is
      M : IR_Module;
      R : Verify_Result;

      function Descriptor
        (Section     : Section_Kind;
         Has_Init    : Boolean;
         Init_Offset : Init_Len_T;
         Init_Size   : Init_Len_T) return Global_Desc
      is
        ((Section     => Section,
          Addr        => 16#0002_0100#,
          Size_Bytes  => 4,
          Align_Bytes => 4,
          Has_Init    => Has_Init,
          Init_Offset => Init_Offset,
          Init_Size   => Init_Size,
          Is_Volatile => False));

      procedure Expect_Rejected (Name : String; G : Global_Desc) is
      begin
         M.Globals (0) := G;
         R := Verify_Module (M);
         if R.OK or else R.Err /= Err_Invalid_Global_Desc then
            Fail ("global init " & Name & ": OK=" & Boolean'Image (R.OK)
                  & " err=" & R.Err'Image);
         end if;
      end Expect_Rejected;
   begin
      --  Minimal valid function: only global metadata drives the result.
      M.Func_Count := 1;
      M.Funcs (0).Block_Count := 1;
      M.Funcs (0).Blocks (0).Term := Make_Ret_Void;

      M.Global_Count := 1;
      M.Init_Len := 4;
      M.Init_Pool (0 .. 3) := (16#DE#, 16#AD#, 16#BE#, 16#EF#);

      --  Baseline: fully initialized Sec_Rodata global is accepted.
      M.Globals (0) := Descriptor (Sec_Rodata, True, 0, 4);
      R := Verify_Module (M);
      if not R.OK or else R.Err /= Err_None then
         Fail ("global init valid baseline rejected: OK=" & Boolean'Image (R.OK)
               & " err=" & R.Err'Image);
      end if;

      declare
         G : Global_Desc := M.Globals (0);
      begin
         G.Addr := G.Addr + 1;
         Expect_Rejected ("misaligned address", G);
         G.Addr := U32'Last - 3;
         G.Align_Bytes := 4;
         G.Has_Init := False;
         G.Init_Size := 0;
         G.Size_Bytes := 8;
         Expect_Rejected ("wrapping address", G);
         G.Size_Bytes := 4;
         if not Is_Valid_Global_Desc (G, M.Init_Len) then
            Fail ("aligned global ending at the last address must be valid");
         end if;
         M.Globals (0) := G;
         M.Funcs (0).VReg_Count := 1;
         M.Funcs (0).VReg_Types (0) := Ty_Addr32;
         if Is_Valid_Inst (M, M.Funcs (0), Make_Global_Addr (0, 0, 4)) then
            Fail ("one-past address that would wrap to zero must be rejected");
         end if;
      end;

      --  Initialized data belongs in Rodata/Data, never BSS.
      Expect_Rejected ("bss section", Descriptor (Sec_Bss, True, 0, 4));

      --  Init_Size must match the full global size.
      Expect_Rejected ("size mismatch", Descriptor (Sec_Data, True, 0, 2));

      --  Init_Offset + Init_Size must stay inside Init_Len.
      Expect_Rejected ("offset overrun", Descriptor (Sec_Data, True, 2, 4));

      --  A descriptor without Has_Init must not claim initializer bytes.
      Expect_Rejected ("bytes without flag", Descriptor (Sec_Data, False, 0, 4));

      --  Truncated initializer pool is rejected.
      M.Init_Len := 3;
      Expect_Rejected ("pool too short", Descriptor (Sec_Rodata, True, 0, 4));

      --  Sec_Data initializer at a nonzero pool offset is accepted.
      M.Init_Len := 8;
      M.Init_Pool (4 .. 7) := (16#01#, 16#02#, 16#03#, 16#04#);
      M.Globals (0) := Descriptor (Sec_Data, True, 4, 4);
      R := Verify_Module (M);
      if not R.OK or else R.Err /= Err_None then
         Fail ("global init valid offset rejected: OK=" & Boolean'Image (R.OK)
               & " err=" & R.Err'Image);
      end if;
   end Test_Global_Init_Metadata;

   --  0d. Interpreter applies initialized global bytes before execution.
   procedure Test_Interp_Init_Globals is
      M    : IR_Module;
      F    : IR_Function;
      Mem  : Machine_Memory;
      Res  : Exec_Result;
      OK   : Boolean;
   begin
      M.Global_Count := 1;
      M.Init_Len := 4;
      M.Init_Pool (0 .. 3) := (16#DE#, 16#AD#, 16#BE#, 16#EF#);
      M.Globals (0) :=
        (Section     => Sec_Rodata,
         Addr        => 16#0002_0100#,
         Size_Bytes  => 4,
         Align_Bytes => 4,
         Has_Init    => True,
         Init_Offset => 0,
         Init_Size   => 4,
         Is_Volatile => False);

      --  return u32 loaded from global[0].
      F.Has_Return := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count := 2;
      F.VReg_Types (0) := Ty_Addr32;
      F.VReg_Types (1) := Ty_U32;
      F.Block_Count := 1;
      Add_Inst (F, 0, Make_Global_Addr (0, 0, 0));
      Add_Inst (F, 0, Make_Load (1, Width_32, 0));
      F.Blocks (0).Term := Make_Ret_Val (1);

      M.Func_Count := 1;
      M.Funcs (0) := F;

      Init_Memory (Mem);
      Load_Module_Globals (M, Mem, OK);
      if not OK then
         Fail ("interp init globals: Load_Module_Globals failed");
         return;
      end if;

      Execute_Function (M, 0, (others => 0), Mem, 1000, Res);
      if Res.Status /= Status_OK
        or else not Res.Has_Return
        or else Res.Return_Val /= 16#DEAD_BEEF#
      then
         Fail ("interp init globals: status=" & Res.Status'Image
               & " has_return=" & Boolean'Image (Res.Has_Return)
               & " got=" & Hex_U32 (Res.Return_Val));
      end if;
   end Test_Interp_Init_Globals;

   procedure Test_Backend_Boundaries is
      M       : IR_Module;
      Buf     : Code_Buffer;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
      TX_St   : TX_CG.Codegen_Status;
      FR_St   : FR_CG.Codegen_Status;
   begin
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      if TX_St /= TX_CG.Codegen_Invalid_Module or else Buf.Len /= 0 then
         Fail ("TX19A did not reject invalid IR");
      end if;
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Invalid_Module or else Buf.Len /= 0 then
         Fail ("FR80 did not reject invalid IR");
      end if;

      M.Func_Count := 1;
      M.Funcs (0).Block_Count := 1;
      M.Funcs (0).Blocks (0).Term := Make_Ret_Void;
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if TX_St /= TX_CG.Codegen_OK or else FR_St /= FR_CG.Codegen_OK then
         Fail ("a void leaf with no virtual registers must compile");
      end if;

      Add_Inst (M.Funcs (0), 0, Make_Call (False, 0, 0, 0, (others => 0)));
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      if TX_St /= TX_CG.Codegen_Recursive_Call or else Buf.Len /= 0 then
         Fail ("recursive IR bypassed the TX19A frontend guard");
      end if;
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Recursive_Call or else Buf.Len /= 0 then
         Fail ("recursive IR bypassed the FR80 frontend guard");
      end if;

      M.Funcs (0).Insts (0) := Make_Sys_Ctrl (Ctrl_TX_Eret);
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      if TX_St /= TX_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
         Fail ("TX19A accepted an exception return in an ordinary frame");
      end if;
      M.Funcs (0).Insts (0) := Make_Sys_Ctrl (Ctrl_FR_Reti);
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
         Fail ("FR80 accepted an interrupt return in an ordinary frame");
      end if;
      M.Funcs (0).Insts (0) := Make_Sys_Ctrl (Ctrl_FR_Int);
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
         Fail ("FR80 accepted a software interrupt without an interrupt ABI");
      end if;

      for C in Ctrl_FR_Orccr .. Ctrl_FR_Andccr loop
         M.Funcs (0).Insts (0) := Make_Sys_Ctrl
           (C, (if C = Ctrl_FR_Orccr then 16#20# else 16#DF#));
         FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
         if FR_St /= FR_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
            Fail ("FR80 accepted a CCR mask that can switch the active stack");
         end if;
         M.Funcs (0).Insts (0) := Make_Sys_Ctrl
           (C, (if C = Ctrl_FR_Orccr then 16#10# else 16#EF#));
         FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
         if FR_St /= FR_CG.Codegen_OK then
            Fail ("FR80 rejected a CCR mask that preserves the active stack");
         end if;
      end loop;

      M.Funcs (0).VReg_Count := 1;
      M.Funcs (0).VReg_Types (0) := Ty_U32;
      M.Funcs (0).Insts (0) := Make_Sys_Read (0, Sys_FR_TBR);
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Invalid_Module or else Buf.Len /= 0 then
         Fail ("FR80 accepted an unconfirmed TBR read");
      end if;
      M.Funcs (0).Insts (0) := Make_Sys_Read (0, Sys_TX_Status);
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
         Fail ("FR80 accepted a TX19A status register read");
      end if;

      M.Funcs (0).Insts (0) := Make_Const (0, 0);
      Add_Inst (M.Funcs (0), 0, Make_Sys_Write (Sys_TX_SSCR, 0));
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      if TX_St /= TX_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
         Fail ("TX19A accepted an SSCR write in an ordinary frame");
      end if;
      for R in Sys_FR_RP .. Sys_FR_USP loop
         M.Funcs (0).Insts (1) := Make_Sys_Write (R, 0);
         FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
         if FR_St /= FR_CG.Codegen_Unsupported_Target_Op or else Buf.Len /= 0 then
            Fail ("FR80 accepted a write to a register owned by its frame");
         end if;
      end loop;

      M.Funcs (0).Insts (0) := Make_Barrier (Barrier_MMIO);
      M.Funcs (0).Insts (1) := Make_Sys_Ctrl (Ctrl_TX_Wait);
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      declare
         Found : Boolean := False;
      begin
         for W in 0 .. Buf.Len / 4 - 3 loop
            if Read_U32 (Buf, W * 4) = 16#0000_000F#
              and then Read_U32 (Buf, (W + 1) * 4) = 16#0000_000F#
              and then Read_U32 (Buf, (W + 2) * 4) = 16#4200_0020#
            then
               Found := True;
               exit;
            end if;
         end loop;
         if TX_St /= TX_CG.Codegen_OK or else not Found then
            Fail ("TX19A must emit SYNC for the barrier and SYNC; WAIT for standby");
         end if;
      end;

      M.Funcs (0).Insts (1) := Make_Barrier (Barrier_Compiler);
      M.Global_Count := 1;
      M.Init_Len := 4;
      M.Globals (0) :=
        (Section => Sec_Data, Addr => 16#0002_0100#, Has_Init => True, Init_Size => 4, others => <>);
      TX_CG.Compile_Module (M, Base_Addr, Buf, TX_Offs, TX_St);
      if TX_St /= TX_CG.Codegen_Initialized_Globals_Unsupported or else Buf.Len /= 0 then
         Fail ("TX19A silently dropped initialized data");
      end if;
      FR_CG.Compile_Module (M, Base_Addr, Buf, FR_Offs, FR_St);
      if FR_St /= FR_CG.Codegen_Initialized_Globals_Unsupported or else Buf.Len /= 0 then
         Fail ("FR80 silently dropped initialized data");
      end if;

      Reset (Buf);
      if not TX_CG.Audit_TX19A_Code (Buf) or else not FR_CG.Safe_FR80_Code (Buf) then
         Fail ("an empty buffer is a valid instruction stream");
      end if;
      Emit_U16 (Buf, 0);
      if TX_CG.Audit_TX19A_Code (Buf) then
         Fail ("TX19A audit accepted a non-word length");
      end if;
      Reset (Buf);
      Emit_U32 (Buf, 16#4200_0020#);
      if TX_CG.Audit_TX19A_Code (Buf) then
         Fail ("TX19A audit accepted WAIT without SYNC");
      end if;

      Reset (Buf);
      Emit_U32 (Buf, TX_ISA.Encode ((Op => TX_ISA.Op_J, Target => 0)));
      if TX_CG.Audit_TX19A_Code (Buf) then
         Fail ("TX19A audit accepted a missing delay slot");
      end if;
      Emit_U32 (Buf, 0);
      if not TX_CG.Audit_TX19A_Code (Buf) then
         Fail ("TX19A audit rejected a jump with a NOP delay slot");
      end if;

      Reset (Buf);
      Emit_U32
        (Buf, TX_ISA.Encode ((Op => TX_ISA.Op_Mtc0, C_Rt => 2, C_Reg => TX_ISA.CP0_Status)));
      Emit_U32 (Buf, 0);
      if TX_CG.Audit_TX19A_Code (Buf) then
         Fail ("TX19A audit accepted a truncated MTC0 hazard sequence");
      end if;
      Emit_U32 (Buf, 0);
      if not TX_CG.Audit_TX19A_Code (Buf) then
         Fail ("TX19A audit rejected two MTC0 hazard NOPs");
      end if;

      Reset (Buf);
      Emit_U16 (Buf, 16#9F80#);
      Emit_U16 (Buf, 0);
      if FR_CG.Safe_FR80_Code (Buf) then
         Fail ("FR80 audit accepted a truncated LDI:32");
      end if;
      Emit_U16 (Buf, 0);
      if not FR_CG.Safe_FR80_Code (Buf) then
         Fail ("FR80 audit rejected a complete LDI:32");
      end if;
   end Test_Backend_Boundaries;

   procedure Test_FR80_Transfers is
      M      : IR_Module;
      Buf    : Code_Buffer;
      Offs   : FR_CG.Func_Offset_Array;
      Status : FR_CG.Codegen_Status;
   begin
      Reset (Buf);
      Emit_U16 (Buf, 16#9F8C#);  -- LDI:32 target,R12
      Emit_U32 (Buf, Base_Addr);
      Emit_U16 (Buf, 16#971C#);  -- CALL R12
      Emit_U16 (Buf, 16#9720#);  -- RET
      if not FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit rejected a resolved call with a valid continuation");
      end if;
      Patch_U32 (Buf, 2, 16#DEAD_BEEF#);
      if FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit accepted a call outside the code image");
      end if;
      Patch_U32 (Buf, 2, Base_Addr + 1);
      if FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit accepted a call to an odd address");
      end if;
      Patch_U32 (Buf, 2, Base_Addr + 2);
      if FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit accepted a call into the immediate operand of LDI:32");
      end if;
      Patch_U32 (Buf, 2, Base_Addr + 6);
      if FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit accepted a destination that bypasses the target load");
      end if;

      M.Func_Count := 1;
      M.Funcs (0).Block_Count := 3;
      M.Funcs (0).Param_Count := 1;
      M.Funcs (0).Param_Types (0) := Ty_Bool;
      M.Funcs (0).VReg_Count := 1;
      M.Funcs (0).VReg_Types (0) := Ty_Bool;
      M.Funcs (0).Blocks (0).Term := Make_Branch (0, 1, 2);
      M.Funcs (0).Blocks (1).Term := Make_Ret_Void;
      M.Funcs (0).Blocks (2).Term := Make_Ret_Void;
      FR_CG.Compile_Module (M, Base_Addr, Buf, Offs, Status);
      --  Stage B: prologue (3 halfwords), load condition and compare
      --  (2 halfwords), then a 2-byte BNE to the fallthrough block (one
      --  halfword ahead) and a 2-byte BRA past the first block.
      if Status /= FR_CG.Codegen_OK or else Buf.Len < 14
        or else Read_U16 (Buf, 10) /= 16#E301#
        or else Read_U16 (Buf, 12) /= 16#E003#
      then
         Fail ("FR80 conditional branch fixture did not emit compact BNE/BRA");
         return;
      end if;
      Reset (Buf);
      Emit_U16 (Buf, 16#9F80#);  --  LDI:32 at 0..5
      Emit_U16 (Buf, 0);
      Emit_U16 (Buf, 0);
      Emit_U16 (Buf, 16#E2FD#);  --  BEQ to offset 2, inside LDI:32
      if FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit accepted a BEQ into the middle of LDI:32");
      end if;

      Buf.Len := Max_Code_Bytes;
      Buf.Data := (for I in Code_Index => (if I mod 2 = 0 then 16#9F# else 16#A0#));
      Patch_U16 (Buf, Buf.Len - 2, 16#E0FF#);  -- BRA to its own address
      if not FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit rejected a branch on the last halfword of a full buffer");
      end if;
      Patch_U16 (Buf, Buf.Len - 2, 16#E000#);  -- BRA just past the code
      if FR_CG.Safe_FR80_Code (Buf, Base_Addr) then
         Fail ("FR80 audit accepted a branch just past the end of code");
      end if;
   end Test_FR80_Transfers;

   procedure Test_FR80_Frames is
      M      : IR_Module;
      Buf    : Code_Buffer;
      Offs   : FR_CG.Func_Offset_Array;
      Status : FR_CG.Codegen_Status;
      F      : IR_Function renames M.Funcs (0);
   begin
      M.Func_Count := 1;
      F.Block_Count := 1;
      F.Blocks (0).Term := Make_Ret_Void;
      F.Slot_Count := 1;
      --  Largest short ENTER frame: 16 outgoing + 1000 local bytes = 1016.
      F.Slots (0) := (Size_Bytes => 1000, Align_Bytes => 4);
      FR_CG.Compile_Module (M, Base_Addr, Buf, Offs, Status);
      if Status /= FR_CG.Codegen_OK or else Read_U16 (Buf, 2) /= 16#0FFF# then
         Fail ("FR80 rejected the largest short frame");
      end if;

      --  One more local byte forces the long ENTER form (Body = 1020).
      F.Slots (0).Size_Bytes := 1004;
      FR_CG.Compile_Module (M, Base_Addr, Buf, Offs, Status);
      if Status /= FR_CG.Codegen_OK or else Read_U16 (Buf, 2) /= 16#0F01#
        or else Read_U32 (Buf, 6) /= 1020
      then
         Fail ("FR80 failed to switch to the long frame prologue");
      end if;

      F.Slot_Count := 16;
      F.Slots := (others => (Size_Bytes => 4096, Align_Bytes => 4));
      F.Slots (15).Size_Bytes := 4080;
      FR_CG.Compile_Module (M, Base_Addr, Buf, Offs, Status);
      if Status /= FR_CG.Codegen_OK or else Read_U32 (Buf, 6) /= 65_536 then
         Fail ("FR80 rejected the exact frame capacity");
      end if;

      F.Slots (15).Size_Bytes := 4096;
      FR_CG.Compile_Module (M, Base_Addr, Buf, Offs, Status);
      if Status /= FR_CG.Codegen_Frame_Too_Large or else Buf.Len /= 0 then
         Fail ("FR80 accepted an oversized frame");
      end if;

      F.Slot_Count := 0;
      F.VReg_Count := 128;
      F.VReg_Types (127) := Ty_U32;
      Add_Inst (F, 0, Make_Const (127, 42));
      FR_CG.Compile_Module (M, Base_Addr, Buf, Offs, Status);
      --  PUSH RP, ENTER, LDI:32, ST R0,@(R14,-512)
      if Status /= FR_CG.Codegen_OK or else Read_U16 (Buf, 10) /= 16#3800# then
         Fail ("FR80 did not encode the last vreg at the signed displacement limit");
      end if;
   end Test_FR80_Frames;

   --  1. Boot_Regions.Contains_Image (Region_First, Region_Last, Image_First, Image_Size) -> Bool
   procedure Test_Boot_Regions is
      M       : IR_Module;
      F       : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      --  v0=Region_First, v1=Region_Last, v2=Image_First, v3=Image_Size
      --  v4=0, v5=1, v6=size-1, v7=last-first, v8=cond (Bool), v9=ret_false (Bool)
      F.Param_Count := 4;
      F.Param_Types := (0 => Ty_U32, 1 => Ty_U32, 2 => Ty_U32, 3 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_Bool;
      F.VReg_Count  := 10;
      F.VReg_Types (0 .. 7) := (others => Ty_U32);
      F.VReg_Types (8) := Ty_Bool;
      F.VReg_Types (9) := Ty_Bool;
      F.Block_Count := 5;

      --  BB0: Image_Size > 0
      Add_Inst (F, 0, Make_Const (4, 0));
      Add_Inst (F, 0, Make_Cmp (8, Cmp_UGt, 3, 4));
      F.Blocks (0).Term := Make_Branch (8, 1, 4);

      --  BB1: Region_First <= Image_First
      Add_Inst (F, 1, Make_Cmp (8, Cmp_ULe, 0, 2));
      F.Blocks (1).Term := Make_Branch (8, 2, 4);

      --  BB2: Image_First <= Region_Last
      Add_Inst (F, 2, Make_Cmp (8, Cmp_ULe, 2, 1));
      F.Blocks (2).Term := Make_Branch (8, 3, 4);

      --  BB3: Image_Size - 1 <= Region_Last - Image_First
      Add_Inst (F, 3, Make_Const (5, 1));
      Add_Inst (F, 3, Make_BinOp (6, Bin_Sub, 3, 5));
      Add_Inst (F, 3, Make_BinOp (7, Bin_Sub, 1, 2));
      Add_Inst (F, 3, Make_Cmp (8, Cmp_ULe, 6, 7));
      F.Blocks (3).Term := Make_Ret_Val (8);

      --  BB4: return False
      Add_Inst (F, 4, Make_Const (9, 0));
      F.Blocks (4).Term := Make_Ret_Val (9);

      M.Func_Count := 1;
      M.Funcs (0)  := F;

      Compile_And_Audit ("boot_regions", M, TX_Offs, FR_Offs);
      Run_Interp_Case ("exact_fit",   M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 16, 31, 16, 16, 1);
      Run_Interp_Case ("overflow_hi", M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 16, 31, 31, 2,  0);
      Run_Interp_Case ("zero_size",   M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 16, 31, 16, 0,  0);
      Run_Interp_Case ("top_1byte",   M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 0, 16#FFFF_FFFF#, 16#FFFF_FFFF#, 1, 1);
      Run_Interp_Case ("wrap_32bit",  M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 0, 16#FFFF_FFFF#, 16#FFFF_FFFF#, 2, 0);
      Run_Interp_Case ("below_lo",    M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 16, 31, 15, 4,  0);
      Run_Interp_Case ("above_hi",    M, 0, TX_Offs (0), FR_Offs (0), "boot_regions", 16, 31, 32, 1,  0);
   end Test_Boot_Regions;

   --  2. All 13 BinOps (one function per op in a single multi-function module)
   procedure Test_Arith_Ops is
      M       : IR_Module;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;

      function Make_Bin_Func (Op : BinOp_Kind; Signed : Boolean) return IR_Function is
         F   : IR_Function;
         Val_T : constant IR_Type := (if Signed then Ty_I32 else Ty_U32);
         Rhs_T : constant IR_Type :=
           (if Op in Bin_Shl | Bin_Lshr | Bin_Ashr then Ty_U32 else Val_T);
      begin
         F.Param_Count := 2;
         F.Param_Types := (0 => Val_T, 1 => Rhs_T, others => Ty_U32);
         F.Has_Return  := True;
         F.Return_Type := Val_T;
         F.VReg_Count  := 3;
         F.VReg_Types (0) := Val_T;
         F.VReg_Types (1) := Rhs_T;
         F.VReg_Types (2) := Val_T;
         F.Block_Count := 1;
         Add_Inst (F, 0, Make_BinOp (2, Op, 0, 1));
         F.Blocks (0).Term := Make_Ret_Val (2);
         return F;
      end Make_Bin_Func;
   begin
      M.Func_Count := 13;
      M.Funcs (0)  := Make_Bin_Func (Bin_Add,  False);
      M.Funcs (1)  := Make_Bin_Func (Bin_Sub,  False);
      M.Funcs (2)  := Make_Bin_Func (Bin_Mul,  False);
      M.Funcs (3)  := Make_Bin_Func (Bin_UDiv, False);
      M.Funcs (4)  := Make_Bin_Func (Bin_URem, False);
      M.Funcs (5)  := Make_Bin_Func (Bin_SDiv, True);
      M.Funcs (6)  := Make_Bin_Func (Bin_SRem, True);
      M.Funcs (7)  := Make_Bin_Func (Bin_And,  False);
      M.Funcs (8)  := Make_Bin_Func (Bin_Or,   False);
      M.Funcs (9)  := Make_Bin_Func (Bin_Xor,  False);
      M.Funcs (10) := Make_Bin_Func (Bin_Shl,  False);
      M.Funcs (11) := Make_Bin_Func (Bin_Lshr, False);
      M.Funcs (12) := Make_Bin_Func (Bin_Ashr, True);

      Compile_And_Audit ("arith_ops", M, TX_Offs, FR_Offs);

      Run_Interp_Case ("add_wrap",   M, 0,  TX_Offs (0),  FR_Offs (0),  "arith_ops", 16#FFFF_FFF0#, 16#20#, 0, 0, 16#10#);
      Run_Interp_Case ("sub_wrap",   M, 1,  TX_Offs (1),  FR_Offs (1),  "arith_ops", 5, 10, 0, 0, 16#FFFF_FFFB#);
      Run_Interp_Case ("mul_32",     M, 2,  TX_Offs (2),  FR_Offs (2),  "arith_ops", 16#0001_0003#, 16#0002_0005#, 0, 0, 16#000B_000F#);
      Run_Interp_Case ("udiv_norm",  M, 3,  TX_Offs (3),  FR_Offs (3),  "arith_ops", 1000, 17, 0, 0, 58);
      Run_Interp_Case ("urem_norm",  M, 4,  TX_Offs (4),  FR_Offs (4),  "arith_ops", 1000, 17, 0, 0, 14);
      Run_Interp_Case ("udiv_hi1",   M, 3,  TX_Offs (3),  FR_Offs (3),  "arith_ops", 16#FFFF_FFFF#, 16#8000_0001#, 0, 0, 1);
      Run_Interp_Case ("urem_hi1",   M, 4,  TX_Offs (4),  FR_Offs (4),  "arith_ops", 16#FFFF_FFFF#, 16#8000_0001#, 0, 0, 16#7FFF_FFFE#);
      Run_Interp_Case ("udiv_hi0",   M, 3,  TX_Offs (3),  FR_Offs (3),  "arith_ops", 16#8000_0000#, 16#8000_0001#, 0, 0, 0);
      Run_Interp_Case ("urem_hi0",   M, 4,  TX_Offs (4),  FR_Offs (4),  "arith_ops", 16#8000_0000#, 16#8000_0001#, 0, 0, 16#8000_0000#);
      Run_Interp_Case ("sdiv_neg1",  M, 5,  TX_Offs (5),  FR_Offs (5),  "arith_ops", 16#FFFF_FFF9#, 2, 0, 0, 16#FFFF_FFFD#); -- -7 / 2 = -3
      Run_Interp_Case ("srem_neg1",  M, 6,  TX_Offs (6),  FR_Offs (6),  "arith_ops", 16#FFFF_FFF9#, 2, 0, 0, 16#FFFF_FFFF#); -- -7 rem 2 = -1
      Run_Interp_Case ("sdiv_neg2",  M, 5,  TX_Offs (5),  FR_Offs (5),  "arith_ops", 7, 16#FFFF_FFFE#, 0, 0, 16#FFFF_FFFD#); -- 7 / -2 = -3
      Run_Interp_Case ("srem_neg2",  M, 6,  TX_Offs (6),  FR_Offs (6),  "arith_ops", 7, 16#FFFF_FFFE#, 0, 0, 1);             -- 7 rem -2 = 1
      Run_Interp_Case ("sdiv_neg3",  M, 5,  TX_Offs (5),  FR_Offs (5),  "arith_ops", 16#FFFF_FFF9#, 16#FFFF_FFFE#, 0, 0, 3); -- -7 / -2 = 3
      Run_Interp_Case ("sdiv_min2",  M, 5,  TX_Offs (5),  FR_Offs (5),  "arith_ops", 16#8000_0000#, 2, 0, 0, 16#C000_0000#); -- INT_MIN / 2
      Run_Interp_Case ("sdiv_minm",  M, 5,  TX_Offs (5),  FR_Offs (5),  "arith_ops", 16#8000_0000#, 16#8000_0000#, 0, 0, 1); -- INT_MIN / INT_MIN
      Run_Interp_Case ("srem_min1",  M, 6,  TX_Offs (6),  FR_Offs (6),  "arith_ops", 16#8000_0000#, 16#FFFF_FFFF#, 0, 0, 0); -- INT_MIN rem -1 = 0
      Run_Interp_Case ("and_op",     M, 7,  TX_Offs (7),  FR_Offs (7),  "arith_ops", 16#F0F0_AA55#, 16#0FF0_F0F0#, 0, 0, 16#00F0_A050#);
      Run_Interp_Case ("or_op",      M, 8,  TX_Offs (8),  FR_Offs (8),  "arith_ops", 16#F0F0_0055#, 16#000F_AA00#, 0, 0, 16#F0FF_AA55#);
      Run_Interp_Case ("xor_op",     M, 9,  TX_Offs (9),  FR_Offs (9),  "arith_ops", 16#AAAA_5555#, 16#FFFF_00FF#, 0, 0, 16#5555_55AA#);
      Run_Interp_Case ("shl_7",      M, 10, TX_Offs (10), FR_Offs (10), "arith_ops", 16#0123_4567#, 7, 0, 0, 16#91A2_B380#);
      Run_Interp_Case ("lshr_8",     M, 11, TX_Offs (11), FR_Offs (11), "arith_ops", 16#8123_4567#, 8, 0, 0, 16#0081_2345#);
      Run_Interp_Case ("ashr_0",     M, 12, TX_Offs (12), FR_Offs (12), "arith_ops", 16#8000_0001#, 0, 0, 0, 16#8000_0001#);
      Run_Interp_Case ("ashr_4",     M, 12, TX_Offs (12), FR_Offs (12), "arith_ops", 16#8000_0040#, 4, 0, 0, 16#F800_0004#);
      Run_Interp_Case ("ashr_31",    M, 12, TX_Offs (12), FR_Offs (12), "arith_ops", 16#8000_0000#, 31, 0, 0, 16#FFFF_FFFF#);
      Run_Interp_Case ("ashr_pos",   M, 12, TX_Offs (12), FR_Offs (12), "arith_ops", 16#7FFF_0000#, 16, 0, 0, 16#0000_7FFF#);
   end Test_Arith_Ops;

   --  3. All 10 comparisons packed into a 10-bit mask + all 6 casts
   procedure Test_Cmp_And_Cast is
      M       : IR_Module;
      F_Cmp   : IR_Function;
      F_Cast  : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      --  Func 0: Cmp_Mask (a, b : U32) -> U32 with bit k = predicate k
      --  v0=a(U32), v1=b(U32), v2=sa(I32), v3=sb(I32), v4=acc(U32),
      --  v5=cmp(Bool), v6=bit(U32), v7=sh(U32)
      F_Cmp.Param_Count := 2;
      F_Cmp.Param_Types := (0 => Ty_U32, 1 => Ty_U32, others => Ty_U32);
      F_Cmp.Has_Return  := True;
      F_Cmp.Return_Type := Ty_U32;
      F_Cmp.VReg_Count  := 8;
      F_Cmp.VReg_Types (0 .. 1) := (others => Ty_U32);
      F_Cmp.VReg_Types (2 .. 3) := (others => Ty_I32);
      F_Cmp.VReg_Types (4) := Ty_U32;
      F_Cmp.VReg_Types (5) := Ty_Bool;
      F_Cmp.VReg_Types (6 .. 7) := (others => Ty_U32);
      F_Cmp.Block_Count := 1;

      Add_Inst (F_Cmp, 0, Make_Cast (2, Cast_Bitcast32, 0));
      Add_Inst (F_Cmp, 0, Make_Cast (3, Cast_Bitcast32, 1));
      Add_Inst (F_Cmp, 0, Make_Const (4, 0));

      declare
         Preds : constant array (0 .. 9) of Cmp_Pred :=
           (Cmp_Eq, Cmp_Ne, Cmp_ULt, Cmp_ULe, Cmp_UGt, Cmp_UGe,
            Cmp_SLt, Cmp_SLe, Cmp_SGt, Cmp_SGe);
      begin
         for K in Preds'Range loop
            if K <= 5 then
               Add_Inst (F_Cmp, 0, Make_Cmp (5, Preds (K), 0, 1));
            else
               Add_Inst (F_Cmp, 0, Make_Cmp (5, Preds (K), 2, 3));
            end if;
            Add_Inst (F_Cmp, 0, Make_Cast (6, Cast_ZExt8, 5));
            Add_Inst (F_Cmp, 0, Make_Const (7, U32 (K)));
            Add_Inst (F_Cmp, 0, Make_BinOp (6, Bin_Shl, 6, 7));
            Add_Inst (F_Cmp, 0, Make_BinOp (4, Bin_Or, 4, 6));
         end loop;
      end;
      F_Cmp.Blocks (0).Term := Make_Ret_Val (4);

      --  Func 1: Cast_Mix (x : U32) -> U32:
      --    (SExt8(Trunc8(x)) + SExt16(Trunc16(x))) xor (ZExt8(Trunc8(x)) + ZExt16(Trunc16(x)))
      F_Cast.Param_Count := 1;
      F_Cast.Param_Types := (0 => Ty_U32, others => Ty_U32);
      F_Cast.Has_Return  := True;
      F_Cast.Return_Type := Ty_U32;
      F_Cast.VReg_Count  := 10;
      F_Cast.VReg_Types (0) := Ty_U32;
      F_Cast.VReg_Types (1) := Ty_U8;
      F_Cast.VReg_Types (2) := Ty_U16;
      F_Cast.VReg_Types (3 .. 5) := (others => Ty_I32);
      F_Cast.VReg_Types (6 .. 9) := (others => Ty_U32);
      F_Cast.Block_Count := 1;

      Add_Inst (F_Cast, 0, Make_Cast (1, Cast_Trunc8, 0));
      Add_Inst (F_Cast, 0, Make_Cast (2, Cast_Trunc16, 0));
      Add_Inst (F_Cast, 0, Make_Cast (3, Cast_SExt8, 1));
      Add_Inst (F_Cast, 0, Make_Cast (4, Cast_SExt16, 2));
      Add_Inst (F_Cast, 0, Make_BinOp (5, Bin_Add, 3, 4));
      Add_Inst (F_Cast, 0, Make_Cast (6, Cast_Bitcast32, 5));
      Add_Inst (F_Cast, 0, Make_Cast (7, Cast_ZExt8, 1));
      Add_Inst (F_Cast, 0, Make_Cast (8, Cast_ZExt16, 2));
      Add_Inst (F_Cast, 0, Make_BinOp (9, Bin_Add, 7, 8));
      Add_Inst (F_Cast, 0, Make_BinOp (6, Bin_Xor, 6, 9));
      F_Cast.Blocks (0).Term := Make_Ret_Val (6);

      M.Func_Count := 2;
      M.Funcs (0)  := F_Cmp;
      M.Funcs (1)  := F_Cast;

      Compile_And_Audit ("cmp_cast", M, TX_Offs, FR_Offs);

      --  Bits: 0:Eq 1:Ne 2:ULt 3:ULe 4:UGt 5:UGe 6:SLt 7:SLe 8:SGt 9:SGe
      Run_Interp_Case ("cmp_eq",      M, 0, TX_Offs (0), FR_Offs (0), "cmp_cast", 42, 42, 0, 0, 2#10_1010_1001#);
      Run_Interp_Case ("cmp_sign",    M, 0, TX_Offs (0), FR_Offs (0), "cmp_cast", 16#FFFF_FFFF#, 1, 0, 0, 2#00_1111_0010#);
      Run_Interp_Case ("cmp_minmax",  M, 0, TX_Offs (0), FR_Offs (0), "cmp_cast", 16#8000_0000#, 16#7FFF_FFFF#, 0, 0, 2#00_1111_0010#);
      Run_Interp_Case ("cmp_maxmin",  M, 0, TX_Offs (0), FR_Offs (0), "cmp_cast", 16#7FFF_FFFF#, 16#8000_0000#, 0, 0, 2#11_0000_1110#);
      --  Cast_Mix(0x123480FE): SExt8=-2, SExt16=-32514 -> sum=-32516=0xFFFF80FC; ZExt8=254, ZExt16=33022 -> sum=33276=0x81FC; xor=0xFFFF0100
      Run_Interp_Case ("cast_neg",    M, 1, TX_Offs (1), FR_Offs (1), "cmp_cast", 16#1234_80FE#, 0, 0, 0, 16#FFFF_0100#);
      --  Cast_Mix(0xABCD007F): SExt8=127, SExt16=127 -> 254; ZExt8=127, ZExt16=127 -> 254; xor = 0
      Run_Interp_Case ("cast_pos",    M, 1, TX_Offs (1), FR_Offs (1), "cmp_cast", 16#ABCD_007F#, 0, 0, 0, 0);
   end Test_Cmp_And_Cast;

   --  4. Loops: Sum(1..n) and GCD(a, b)
   procedure Test_Loops is
      M       : IR_Module;
      F_Sum   : IR_Function;
      F_Gcd   : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      --  Func 0: Sum(n): acc := 0; i := 1; while i <= n loop acc += i; i += 1; end loop; return acc
      F_Sum.Param_Count := 1;
      F_Sum.Param_Types := (0 => Ty_U32, others => Ty_U32);
      F_Sum.Has_Return  := True;
      F_Sum.Return_Type := Ty_U32;
      F_Sum.VReg_Count  := 5;
      F_Sum.VReg_Types (0 .. 3) := (others => Ty_U32);
      F_Sum.VReg_Types (4) := Ty_Bool;
      F_Sum.Block_Count := 4;

      --  BB0: v1(acc)=0, v2(i)=1, v3(one)=1
      Add_Inst (F_Sum, 0, Make_Const (1, 0));
      Add_Inst (F_Sum, 0, Make_Const (2, 1));
      Add_Inst (F_Sum, 0, Make_Const (3, 1));
      F_Sum.Blocks (0).Term := Make_Jump (1);
      --  BB1: cond := i <= n
      Add_Inst (F_Sum, 1, Make_Cmp (4, Cmp_ULe, 2, 0));
      F_Sum.Blocks (1).Term := Make_Branch (4, 2, 3);
      --  BB2: acc += i; i += 1; jump BB1
      Add_Inst (F_Sum, 2, Make_BinOp (1, Bin_Add, 1, 2));
      Add_Inst (F_Sum, 2, Make_BinOp (2, Bin_Add, 2, 3));
      F_Sum.Blocks (2).Term := Make_Jump (1);
      --  BB3: return acc
      F_Sum.Blocks (3).Term := Make_Ret_Val (1);

      --  Func 1: GCD(a, b): while b /= 0 loop r := a mod b; a := b; b := r; end loop; return a
      F_Gcd.Param_Count := 2;
      F_Gcd.Param_Types := (0 => Ty_U32, 1 => Ty_U32, others => Ty_U32);
      F_Gcd.Has_Return  := True;
      F_Gcd.Return_Type := Ty_U32;
      F_Gcd.VReg_Count  := 5;
      F_Gcd.VReg_Types (0 .. 3) := (others => Ty_U32);
      F_Gcd.VReg_Types (4) := Ty_Bool;
      F_Gcd.Block_Count := 4;

      Add_Inst (F_Gcd, 0, Make_Const (2, 0));
      F_Gcd.Blocks (0).Term := Make_Jump (1);
      Add_Inst (F_Gcd, 1, Make_Cmp (4, Cmp_Ne, 1, 2));
      F_Gcd.Blocks (1).Term := Make_Branch (4, 2, 3);
      Add_Inst (F_Gcd, 2, Make_BinOp (3, Bin_URem, 0, 1));
      Add_Inst (F_Gcd, 2, Make_Copy (0, 1));
      Add_Inst (F_Gcd, 2, Make_Copy (1, 3));
      F_Gcd.Blocks (2).Term := Make_Jump (1);
      F_Gcd.Blocks (3).Term := Make_Ret_Val (0);

      M.Func_Count := 2;
      M.Funcs (0)  := F_Sum;
      M.Funcs (1)  := F_Gcd;

      Compile_And_Audit ("loop_sum_gcd", M, TX_Offs, FR_Offs);
      Run_Interp_Case ("sum_0",   M, 0, TX_Offs (0), FR_Offs (0), "loop_sum_gcd", 0, 0, 0, 0, 0);
      Run_Interp_Case ("sum_100", M, 0, TX_Offs (0), FR_Offs (0), "loop_sum_gcd", 100, 0, 0, 0, 5050);
      Run_Interp_Case ("gcd_1",   M, 1, TX_Offs (1), FR_Offs (1), "loop_sum_gcd", 1071, 462, 0, 0, 21);
      Run_Interp_Case ("gcd_2",   M, 1, TX_Offs (1), FR_Offs (1), "loop_sum_gcd", 997, 991, 0, 0, 1);
   end Test_Loops;

   --  5. Local frame slots + Big-endian 8/16/32-bit loads and stores
   procedure Test_Frame_Mem_BE is
      M       : IR_Module;
      F       : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      --  Slot 0: 8 bytes (align 4).
      --  Store U32 v0 at slot[0], overwrite byte at slot[1] with 0xAA,
      --  read U16 at slot[2] -> h, read U32 at slot[0] -> w, return (w xor h).
      F.Param_Count := 1;
      F.Param_Types := (0 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.Slot_Count  := 1;
      F.Slots (0)   := (Size_Bytes => 8, Align_Bytes => 4);
      F.VReg_Count  := Max_VRegs;
      F.VReg_Types (0) := Ty_U32;
      F.VReg_Types (1) := Ty_Addr32; -- &slot[0]
      F.VReg_Types (2) := Ty_Addr32; -- &slot[1]
      F.VReg_Types (3) := Ty_Addr32; -- &slot[2]
      F.VReg_Types (4) := Ty_U32;    -- idx = 1
      F.VReg_Types (5) := Ty_U8;     -- 0xAA
      F.VReg_Types (6) := Ty_U16;    -- loaded halfword
      F.VReg_Types (7) := Ty_U32;    -- zext16(h)
      F.VReg_Types (8) := Ty_U32;    -- loaded word
      F.VReg_Types (VReg_Id'Last) := Ty_U32;    -- result
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Frame_Addr (1, 0, 0));
      Add_Inst (F, 0, Make_Store (Width_32, 1, 0));
      Add_Inst (F, 0, Make_Const (4, 1));
      Add_Inst (F, 0, Make_Ptr_Add (2, 1, 4));
      Add_Inst (F, 0, Make_Const (5, 16#AA#));
      Add_Inst (F, 0, Make_Store (Width_8, 2, 5));
      Add_Inst (F, 0, Make_Frame_Addr (3, 0, 2));
      Add_Inst (F, 0, Make_Load (6, Width_16, 3));
      Add_Inst (F, 0, Make_Cast (7, Cast_ZExt16, 6));
      Add_Inst (F, 0, Make_Load (8, Width_32, 1));
      Add_Inst (F, 0, Make_BinOp (VReg_Id'Last, Bin_Xor, 8, 7));
      F.Blocks (0).Term := Make_Ret_Val (VReg_Id'Last);

      M.Func_Count := 1;
      M.Funcs (0)  := F;

      Compile_And_Audit ("frame_mem_be", M, TX_Offs, FR_Offs);
      --  v0=0x12345678 -> bytes [12, 34, 56, 78] -> store 0xAA at +1 -> [12, AA, 56, 78]
      --  halfword at +2 = 0x5678; word at +0 = 0x12AA5678; xor = 0x12AA0000!
      Run_Interp_Case ("be_layout", M, 0, TX_Offs (0), FR_Offs (0), "frame_mem_be", 16#1234_5678#, 0, 0, 0, 16#12AA_0000#);
   end Test_Frame_Mem_BE;

   --  6. Multi-function nested calls & 4-argument ABI preservation
   procedure Test_Multi_Call is
      M       : IR_Module;
      F_Main  : IR_Function;
      F_Add3  : IR_Function;
      F_Mix   : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      --  Func 1: Add3 (a, b, c) = (a + b) + c
      F_Add3.Param_Count := 3;
      F_Add3.Param_Types := (0 => Ty_U32, 1 => Ty_U32, 2 => Ty_U32, others => Ty_U32);
      F_Add3.Has_Return  := True;
      F_Add3.Return_Type := Ty_U32;
      F_Add3.VReg_Count  := 5;
      F_Add3.VReg_Types (0 .. 4) := (others => Ty_U32);
      F_Add3.Block_Count := 1;
      Add_Inst (F_Add3, 0, Make_BinOp (3, Bin_Add, 0, 1));
      Add_Inst (F_Add3, 0, Make_BinOp (4, Bin_Add, 3, 2));
      F_Add3.Blocks (0).Term := Make_Ret_Val (4);

      --  Func 2: Mix (x, y) = Add3 (x, y, x * y)
      F_Mix.Param_Count := 2;
      F_Mix.Param_Types := (0 => Ty_U32, 1 => Ty_U32, others => Ty_U32);
      F_Mix.Has_Return  := True;
      F_Mix.Return_Type := Ty_U32;
      F_Mix.VReg_Count  := 4;
      F_Mix.VReg_Types (0 .. 3) := (others => Ty_U32);
      F_Mix.Block_Count := 1;
      Add_Inst (F_Mix, 0, Make_BinOp (2, Bin_Mul, 0, 1));
      Add_Inst (F_Mix, 0, Make_Call (True, 3, 1, 3, (0 => 0, 1 => 1, 2 => 2, others => 0)));
      F_Mix.Blocks (0).Term := Make_Ret_Val (3);

      --  Func 0: Entry (a, b, c, d) = Mix (a, b) + Add3 (b, c, d)
      F_Main.Param_Count := 4;
      F_Main.Param_Types := (others => Ty_U32);
      F_Main.Has_Return  := True;
      F_Main.Return_Type := Ty_U32;
      F_Main.VReg_Count  := 7;
      F_Main.VReg_Types (0 .. 6) := (others => Ty_U32);
      F_Main.Block_Count := 1;
      Add_Inst (F_Main, 0, Make_Call (True, 4, 2, 2, (0 => 0, 1 => 1, 2 => 0, others => 0)));
      Add_Inst (F_Main, 0, Make_Call (True, 5, 1, 3, (0 => 1, 1 => 2, 2 => 3, others => 0)));
      Add_Inst (F_Main, 0, Make_BinOp (6, Bin_Add, 4, 5));
      F_Main.Blocks (0).Term := Make_Ret_Val (6);

      M.Func_Count := 3;
      M.Funcs (0)  := F_Main;
      M.Funcs (1)  := F_Add3;
      M.Funcs (2)  := F_Mix;

      Compile_And_Audit ("multi_call", M, TX_Offs, FR_Offs);
      --  Mix(3, 5) = 3 + 5 + 15 = 23; Add3(5, 7, 11) = 23; total = 46
      Run_Interp_Case ("nested_calls", M, 0, TX_Offs (0), FR_Offs (0), "multi_call", 3, 5, 7, 11, 46);
   end Test_Multi_Call;

   --  7. Volatile MMIO/Global access with Barrier_MMIO
   procedure Test_MMIO_Volatile is
      M       : IR_Module;
      F       : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      M.Global_Count := 1;
      M.Globals (0)  := (Section => Sec_Data, Addr => 16#0002_0100#, Size_Bytes => 16, Align_Bytes => 4, others => <>);

      --  Write v0 to global[0], Barrier_MMIO, write U16(0xBEEF) to global[2], read U32 from global[0]
      F.Param_Count := 1;
      F.Param_Types := (0 => Ty_U32, others => Ty_U32);
      F.Has_Return  := True;
      F.Return_Type := Ty_U32;
      F.VReg_Count  := 5;
      F.VReg_Types (0) := Ty_U32;
      F.VReg_Types (1) := Ty_Addr32;
      F.VReg_Types (2) := Ty_Addr32;
      F.VReg_Types (3) := Ty_U16;
      F.VReg_Types (4) := Ty_U32;
      F.Block_Count := 1;

      Add_Inst (F, 0, Make_Global_Addr (1, 0, 0));
      Add_Inst (F, 0, Make_Store (Width_32, 1, 0, Is_Volatile => True));
      Add_Inst (F, 0, Make_Barrier (Barrier_MMIO));
      Add_Inst (F, 0, Make_Global_Addr (2, 0, 2));
      Add_Inst (F, 0, Make_Const (3, 16#BEEF#));
      Add_Inst (F, 0, Make_Store (Width_16, 2, 3, Is_Volatile => True));
      Add_Inst (F, 0, Make_Load (4, Width_32, 1, Is_Volatile => True));
      F.Blocks (0).Term := Make_Ret_Val (4);

      M.Func_Count := 1;
      M.Funcs (0)  := F;

      Compile_And_Audit ("mmio_volatile", M, TX_Offs, FR_Offs);
      Run_Interp_Case ("mmio_rw", M, 0, TX_Offs (0), FR_Offs (0), "mmio_volatile", 16#DEAD_0000#, 0, 0, 0, 16#DEAD_BEEF#);
   end Test_MMIO_Volatile;

   --  Static section image test harness -------------------------------------

   type Mem_Check is record
      Addr  : U32;
      Size  : Natural range 1 .. 4;
      Value : U32;
   end record;
   type Mem_Check_Array is array (Natural range <>) of Mem_Check;

   type Poke_Check is record
      Addr  : U32;
      Size  : Natural range 1 .. 4;
      Value : U32;
   end record;
   type Poke_Array is array (Natural range <>) of Poke_Check;

   --  Read one byte from the interpreter memory image.
   function Byte_At (Mem : Machine_Memory; Addr : U32) return U8 is
     (Mem.Data (Natural (Addr - Mem.Base)));

   --  Compare SIZE big-endian bytes at ADDR with VALUE.
   function Bytes_Match
     (Mem : Machine_Memory; Addr : U32; Size : Natural; Value : U32) return Boolean
   is
      B : U8;
   begin
      for I in 0 .. Size - 1 loop
         B := U8 (Shift_Right (Value, 8 * (Size - 1 - I)) and 16#FF#);
         if Byte_At (Mem, Addr + U32 (I)) /= B then
            return False;
         end if;
      end loop;
      return True;
   end Bytes_Match;

   procedure Emit_Section_Case
     (Mod_Name : String;
      Tag      : String;
      M        : IR_Module;
      Expected : U32;
      Checks   : Mem_Check_Array;
      Pokes    : Poke_Array)
   is
      VRes     : constant Verify_Result := Verify_Module (M);
      TX_B     : Code_Buffer;
      FR_B     : Code_Buffer;
      TX_L     : Rujitsu_Image.Image_Layout;
      FR_L     : Rujitsu_Image.Image_Layout;
      TX_Offs  : TX_CG.Func_Offset_Array;
      FR_Offs  : FR_CG.Func_Offset_Array;
      TX_St    : TX_CG.Codegen_Status;
      FR_St    : FR_CG.Codegen_Status;
      Mem      : Machine_Memory;
      Res      : Exec_Result;
      OK       : Boolean;

      procedure Check (Cond : Boolean; Msg : String) is
      begin
         if not Cond then
            Fail (Mod_Name & "/" & Tag & ": " & Msg);
         end if;
      end Check;
   begin
      if not VRes.OK then
         Fail (Mod_Name & "/" & Tag & " Verify_Module failed: " & VRes.Err'Image);
         return;
      end if;

      TX_CG.Compile_Image (M, Base_Addr, TX_B, TX_Offs, TX_L, TX_St);
      FR_CG.Compile_Image (M, Base_Addr, FR_B, FR_Offs, FR_L, FR_St);
      if TX_St /= TX_CG.Codegen_OK then
         Fail (Mod_Name & "/" & Tag & " TX19A Compile_Image failed: " & TX_St'Image);
         return;
      end if;
      if FR_St /= FR_CG.Codegen_OK then
         Fail (Mod_Name & "/" & Tag & " FR80 Compile_Image failed: " & FR_St'Image);
         return;
      end if;

      --  Backward compatibility: the flat API still refuses initialized data.
      if M.Init_Len > 0 then
         declare
            Flat_B : Code_Buffer;
            Flat_O : TX_CG.Func_Offset_Array;
            Flat_S : TX_CG.Codegen_Status;
         begin
            TX_CG.Compile_Module (M, Base_Addr, Flat_B, Flat_O, Flat_S);
            Check (Flat_S = TX_CG.Codegen_Initialized_Globals_Unsupported
                     and then Flat_B.Len = 0,
                   "Compile_Module silently accepted initialized data");
         end;
      end if;

      --  Layout metadata: text/load-image boundaries and section membership.
      Check (TX_L.OK and then FR_L.OK, "layout not OK");
      Check (TX_L.Code_Base = Base_Addr and then FR_L.Code_Base = Base_Addr,
             "code base mismatch");
      Check (TX_L.Init_ROM_Offset mod 4 = 0 and then FR_L.Init_ROM_Offset mod 4 = 0,
             "load image is not 4-byte aligned");
      Check (TX_L.Init_ROM_Addr = Base_Addr + U32 (TX_L.Init_ROM_Offset),
             "TX19A Init_ROM_Addr mismatch");
      Check (FR_L.Init_ROM_Addr = Base_Addr + U32 (FR_L.Init_ROM_Offset),
             "FR80 Init_ROM_Addr mismatch");
      Check (TX_L.Init_Len = M.Init_Len and then FR_L.Init_Len = M.Init_Len,
             "init length mismatch");
      Check (TX_B.Len = TX_L.Total_Image_Size
               and then FR_B.Len = FR_L.Total_Image_Size,
             "image length does not match the layout");
      Check (TX_L.Total_Image_Size = TX_L.Init_ROM_Offset + Natural (M.Init_Len)
               and then FR_L.Total_Image_Size = FR_L.Init_ROM_Offset + Natural (M.Init_Len),
             "total image size mismatch");
      Check (TX_Offs (0) > 0 and then TX_Offs (0) mod 4 = 0
               and then FR_Offs (0) > 0 and then FR_Offs (0) mod 2 = 0,
             "startup stub offset mismatch");
      Check (TX_L.Entry_Offset = TX_Offs (0)
               and then FR_L.Entry_Offset = FR_Offs (0),
             "layout entry offset does not match function 0");

      for G in Global_Id loop
         if G < M.Global_Count then
            declare
               GD : Global_Desc renames M.Globals (G);
            begin
               Check (TX_L.Rom_Valid (G) = Rujitsu_Image.Needs_Init_Copy (GD)
                        and then FR_L.Rom_Valid (G) = Rujitsu_Image.Needs_Init_Copy (GD),
                      "Rom_Valid flag mismatch at global" & G'Image);
               Check (TX_L.Bss_Valid (G) = Rujitsu_Image.Needs_Zero (GD)
                        and then FR_L.Bss_Valid (G) = Rujitsu_Image.Needs_Zero (GD),
                      "Bss_Valid flag mismatch at global" & G'Image);
               if Rujitsu_Image.Needs_Init_Copy (GD) then
                  Check (TX_L.Rom_Offset (G) =
                           TX_L.Init_ROM_Offset + Natural (GD.Init_Offset)
                           and then FR_L.Rom_Offset (G) =
                             FR_L.Init_ROM_Offset + Natural (GD.Init_Offset),
                         "ROM source offset mismatch at global" & G'Image);
               end if;
               if GD.Is_Volatile then
                  Check (not TX_L.Bss_Valid (G) and then not FR_L.Bss_Valid (G),
                         "volatile MMIO global entered the .bss zero list");
               end if;
            end;
         end if;
      end loop;

      --  The appended load image carries Init_Bytes verbatim.
      for K in Init_Index loop
         exit when K >= M.Init_Len;
         Check (TX_B.Data (TX_L.Init_ROM_Offset + K) = M.Init_Pool (K)
                  and then FR_B.Data (FR_L.Init_ROM_Offset + K) = M.Init_Pool (K),
                "load image byte mismatch at offset" & K'Image);
      end loop;

      --  Only the code prefix may be decoded as instructions.
      Check (TX_CG.Safe_TX19A_Prefix (TX_B, TX_L.Code_Size),
             "TX19A code prefix audit failed");
      Check (FR_CG.Safe_FR80_Prefix (FR_B, FR_L.Code_Size, Base_Addr),
             "FR80 code prefix audit failed");

      --  Interpreter oracle with the same externally supplied MMIO contents.
      Init_Memory (Mem);
      for P in Pokes'Range loop
         if Pokes (P).Size = 4 then
            Write_Mem_U32 (Mem, Pokes (P).Addr, Pokes (P).Value, OK);
            if not OK then
               Fail (Mod_Name & "/" & Tag & " interpreter poke failed");
               return;
            end if;
         else
            Fail (Mod_Name & "/" & Tag & " only 32-bit pokes are supported");
         end if;
      end loop;
      Load_Module_Globals (M, Mem, OK);
      if not OK then
         Fail (Mod_Name & "/" & Tag & " Load_Module_Globals failed");
         return;
      end if;
      Execute_Function (M, 0, (others => 0), Mem, 100_000, Res);
      Check (Res.Status = Status_OK and then Res.Has_Return
               and then Res.Return_Val = Expected,
             "interpreter status=" & Res.Status'Image
               & " got=" & Hex_U32 (Res.Return_Val)
               & " expected=" & Hex_U32 (Expected));

      for C in Checks'Range loop
         Check (Bytes_Match (Mem, Checks (C).Addr, Checks (C).Size, Checks (C).Value),
                "interpreter memory mismatch at " & Hex_U32 (Checks (C).Addr));
      end loop;

      if Emit_Mode then
         Ada.Text_IO.Put_Line
           (Sections_File,
            "C" & ASCII.HT & Mod_Name & ASCII.HT & Tag & ASCII.HT
            & Hex_U32 (Base_Addr) & ASCII.HT & Hex_U32 (Base_Addr) & ASCII.HT
            & Hex_U32 (0) & ASCII.HT & Hex_U32 (0) & ASCII.HT
            & Hex_U32 (0) & ASCII.HT & Hex_U32 (0) & ASCII.HT
            & Hex_U32 (Res.Return_Val) & ASCII.HT
            & Hex_U32 (16#0002_0000#) & ASCII.HT & Hex_U32 (16#0000_2000#) & ASCII.HT
            & Hex_U32 (16#FFFF_FFFF#));
         for P in Pokes'Range loop
            Ada.Text_IO.Put_Line
              (Sections_File,
               "P" & ASCII.HT & Hex_U32 (Pokes (P).Addr) & ASCII.HT
               & Pokes (P).Size'Image & ASCII.HT & Hex_U32 (Pokes (P).Value));
         end loop;
         for C in Checks'Range loop
            Ada.Text_IO.Put_Line
              (Sections_File,
               "M" & ASCII.HT & Hex_U32 (Checks (C).Addr) & ASCII.HT
               & Checks (C).Size'Image & ASCII.HT & Hex_U32 (Checks (C).Value));
         end loop;

         Write_Binary (Emit_Dir & "/" & Mod_Name & "_tx.bin", TX_B);
         Write_Binary (Emit_Dir & "/" & Mod_Name & "_fr.bin", FR_B);
      end if;
   end Emit_Section_Case;

   --  8. Static .rodata/.data/.bss image, startup stub and volatile MMIO.
   procedure Test_Image_Sections is
      M      : IR_Module;
      F_Read : IR_Function;
      F_Wrap : IR_Function;
      No_Pokes : constant Poke_Array (1 .. 0) := (others => <>);
   begin
      --  G0 .rodata table, G1 .data, G2 zeroed .bss, G3 volatile MMIO.
      M.Global_Count := 4;
      M.Init_Len := 16;
      M.Init_Pool (0 .. 7)  := (16#11#, 16#22#, 16#33#, 16#44#,
                                16#55#, 16#66#, 16#77#, 16#88#);
      M.Init_Pool (8 .. 15) := (16#DE#, 16#AD#, 16#BE#, 16#EF#,
                                16#01#, 16#02#, 16#03#, 16#04#);
      M.Globals (0) :=
        (Section => Sec_Rodata, Addr => 16#0002_0000#, Size_Bytes => 8,
         Align_Bytes => 4, Has_Init => True, Init_Offset => 0, Init_Size => 8,
         Is_Volatile => False);
      M.Globals (1) :=
        (Section => Sec_Data, Addr => 16#0002_0010#, Size_Bytes => 8,
         Align_Bytes => 4, Has_Init => True, Init_Offset => 8, Init_Size => 8,
         Is_Volatile => False);
      M.Globals (2) :=
        (Section => Sec_Bss, Addr => 16#0002_0020#, Size_Bytes => 8,
         Align_Bytes => 4, Has_Init => False, Init_Offset => 0, Init_Size => 0,
         Is_Volatile => False);
      M.Globals (3) :=
        (Section => Sec_Data, Addr => 16#0002_0040#, Size_Bytes => 4,
         Align_Bytes => 4, Has_Init => False, Init_Offset => 0, Init_Size => 0,
         Is_Volatile => True);

      --  Func 1: XOR of the four globals (two words, two words, two words, one).
      F_Read.Has_Return  := True;
      F_Read.Return_Type := Ty_U32;
      F_Read.VReg_Count  := 15;
      F_Read.VReg_Types (0) := Ty_Addr32;
      F_Read.VReg_Types (1) := Ty_U32;
      F_Read.VReg_Types (2) := Ty_Addr32;
      F_Read.VReg_Types (3) := Ty_U32;
      F_Read.VReg_Types (4) := Ty_Addr32;
      F_Read.VReg_Types (5) := Ty_U32;
      F_Read.VReg_Types (6) := Ty_Addr32;
      F_Read.VReg_Types (7) := Ty_U32;
      F_Read.VReg_Types (8) := Ty_Addr32;
      F_Read.VReg_Types (9) := Ty_U32;
      F_Read.VReg_Types (10) := Ty_Addr32;
      F_Read.VReg_Types (11) := Ty_U32;
      F_Read.VReg_Types (12) := Ty_Addr32;
      F_Read.VReg_Types (13) := Ty_U32;
      F_Read.VReg_Types (14) := Ty_U32;
      F_Read.Block_Count := 1;

      Add_Inst (F_Read, 0, Make_Global_Addr (0, 0, 0));
      Add_Inst (F_Read, 0, Make_Load (1, Width_32, 0));
      Add_Inst (F_Read, 0, Make_Global_Addr (2, 0, 4));
      Add_Inst (F_Read, 0, Make_Load (3, Width_32, 2));
      Add_Inst (F_Read, 0, Make_Global_Addr (4, 1, 0));
      Add_Inst (F_Read, 0, Make_Load (5, Width_32, 4));
      Add_Inst (F_Read, 0, Make_Global_Addr (6, 1, 4));
      Add_Inst (F_Read, 0, Make_Load (7, Width_32, 6));
      Add_Inst (F_Read, 0, Make_Global_Addr (8, 2, 0));
      Add_Inst (F_Read, 0, Make_Load (9, Width_32, 8));
      Add_Inst (F_Read, 0, Make_Global_Addr (10, 2, 4));
      Add_Inst (F_Read, 0, Make_Load (11, Width_32, 10));
      Add_Inst (F_Read, 0, Make_Global_Addr (12, 3, 0));
      Add_Inst (F_Read, 0, Make_Load (13, Width_32, 12));
      Add_Inst (F_Read, 0, Make_BinOp (14, Bin_Xor, 1, 3));
      Add_Inst (F_Read, 0, Make_BinOp (14, Bin_Xor, 14, 5));
      Add_Inst (F_Read, 0, Make_BinOp (14, Bin_Xor, 14, 7));
      Add_Inst (F_Read, 0, Make_BinOp (14, Bin_Xor, 14, 9));
      Add_Inst (F_Read, 0, Make_BinOp (14, Bin_Xor, 14, 11));
      Add_Inst (F_Read, 0, Make_BinOp (14, Bin_Xor, 14, 13));
      F_Read.Blocks (0).Term := Make_Ret_Val (14);

      --  Func 0: wrapper checked through the startup stub's function-0 call.
      F_Wrap.Has_Return  := True;
      F_Wrap.Return_Type := Ty_U32;
      F_Wrap.VReg_Count  := 1;
      F_Wrap.VReg_Types (0) := Ty_U32;
      F_Wrap.Block_Count := 1;
      Add_Inst (F_Wrap, 0, Make_Call (True, 0, 1, 0, (others => 0)));
      F_Wrap.Blocks (0).Term := Make_Ret_Val (0);

      M.Func_Count := 2;
      M.Funcs (0) := F_Wrap;
      M.Funcs (1) := F_Read;

      declare
         Checks : constant Mem_Check_Array :=
           (Mem_Check'(16#0002_0000#, 4, 16#1122_3344#),
            Mem_Check'(16#0002_0004#, 4, 16#5566_7788#),
            Mem_Check'(16#0002_0010#, 4, 16#DEAD_BEEF#),
            Mem_Check'(16#0002_0014#, 4, 16#0102_0304#),
            Mem_Check'(16#0002_0020#, 4, 0),
            Mem_Check'(16#0002_0024#, 4, 0),
            Mem_Check'(16#0002_0040#, 4, 16#CAFE_BABE#));
         Pokes : constant Poke_Array :=
           (1 => Poke_Check'(16#0002_0040#, 4, 16#CAFE_BABE#));
      begin
         Emit_Section_Case ("sections_mixed", "mixed_rw", M, 16#5115_4399#,
                            Checks, Pokes);
      end;

      --  Unaligned, odd-sized .data plus a one-byte .bss object.
      declare
         U       : IR_Module := (others => <>);
         F       : IR_Function;
         Checks  : constant Mem_Check_Array :=
           (Mem_Check'(16#0002_0001#, 1, 16#AA#),
            Mem_Check'(16#0002_0002#, 1, 16#BB#),
            Mem_Check'(16#0002_0003#, 1, 16#CC#),
            Mem_Check'(16#0002_0011#, 1, 0));
      begin
         U.Global_Count := 2;
         U.Init_Len := 4;
         U.Init_Pool (0) := 16#EE#;
         U.Init_Pool (1 .. 3) := (16#AA#, 16#BB#, 16#CC#);
         U.Globals (0) :=
           (Section => Sec_Data, Addr => 16#0002_0001#, Size_Bytes => 3,
            Align_Bytes => 1, Has_Init => True, Init_Offset => 1, Init_Size => 3,
            Is_Volatile => False);
         U.Globals (1) :=
           (Section => Sec_Bss, Addr => 16#0002_0011#, Size_Bytes => 1,
            Align_Bytes => 1, Has_Init => False, Init_Offset => 0, Init_Size => 0,
            Is_Volatile => False);

         F.Has_Return  := True;
         F.Return_Type := Ty_U32;
         F.VReg_Count  := 19;
         F.VReg_Types (0) := Ty_Addr32;
         F.VReg_Types (1) := Ty_U8;
         F.VReg_Types (2) := Ty_U32;
         F.VReg_Types (3) := Ty_U32;
         F.VReg_Types (4) := Ty_U32;
         F.VReg_Types (5) := Ty_Addr32;
         F.VReg_Types (6) := Ty_U8;
         F.VReg_Types (7) := Ty_U32;
         F.VReg_Types (8) := Ty_U32;
         F.VReg_Types (9) := Ty_U32;
         F.VReg_Types (10) := Ty_U32;
         F.VReg_Types (11) := Ty_Addr32;
         F.VReg_Types (12) := Ty_U8;
         F.VReg_Types (13) := Ty_U32;
         F.VReg_Types (14) := Ty_U32;
         F.VReg_Types (15) := Ty_Addr32;
         F.VReg_Types (16) := Ty_U8;
         F.VReg_Types (17) := Ty_U32;
         F.VReg_Types (18) := Ty_U32;
         F.Block_Count := 1;

         Add_Inst (F, 0, Make_Global_Addr (0, 0, 0));
         Add_Inst (F, 0, Make_Load (1, Width_8, 0));
         Add_Inst (F, 0, Make_Cast (2, Cast_ZExt8, 1));
         Add_Inst (F, 0, Make_Const (3, 16));
         Add_Inst (F, 0, Make_BinOp (4, Bin_Shl, 2, 3));
         Add_Inst (F, 0, Make_Global_Addr (5, 0, 1));
         Add_Inst (F, 0, Make_Load (6, Width_8, 5));
         Add_Inst (F, 0, Make_Cast (7, Cast_ZExt8, 6));
         Add_Inst (F, 0, Make_Const (8, 8));
         Add_Inst (F, 0, Make_BinOp (9, Bin_Shl, 7, 8));
         Add_Inst (F, 0, Make_BinOp (10, Bin_Or, 4, 9));
         Add_Inst (F, 0, Make_Global_Addr (11, 0, 2));
         Add_Inst (F, 0, Make_Load (12, Width_8, 11));
         Add_Inst (F, 0, Make_Cast (13, Cast_ZExt8, 12));
         Add_Inst (F, 0, Make_BinOp (14, Bin_Or, 10, 13));
         Add_Inst (F, 0, Make_Global_Addr (15, 1, 0));
         Add_Inst (F, 0, Make_Load (16, Width_8, 15));
         Add_Inst (F, 0, Make_Cast (17, Cast_ZExt8, 16));
         Add_Inst (F, 0, Make_BinOp (18, Bin_Or, 14, 17));
         F.Blocks (0).Term := Make_Ret_Val (18);

         U.Func_Count := 1;
         U.Funcs (0) := F;

         Emit_Section_Case ("sections_unaligned", "odd_data", U, 16#00AA_BBCC#,
                            Checks, No_Pokes);
      end;

      --  A module without initializer bytes still gets a complete stub image.
      declare
         N     : IR_Module;
         TX_B  : Code_Buffer;
         FR_B  : Code_Buffer;
         TX_L  : Rujitsu_Image.Image_Layout;
         FR_L  : Rujitsu_Image.Image_Layout;
         TX_O  : TX_CG.Func_Offset_Array;
         FR_O  : FR_CG.Func_Offset_Array;
         TX_S  : TX_CG.Codegen_Status;
         FR_S  : FR_CG.Codegen_Status;
      begin
         N.Func_Count := 1;
         N.Funcs (0).Block_Count := 1;
         N.Funcs (0).Blocks (0).Term := Make_Ret_Void;
         TX_CG.Compile_Image (N, Base_Addr, TX_B, TX_O, TX_L, TX_S);
         FR_CG.Compile_Image (N, Base_Addr, FR_B, FR_O, FR_L, FR_S);
         if TX_S /= TX_CG.Codegen_OK or else FR_S /= FR_CG.Codegen_OK
           or else TX_L.Init_Len /= 0 or else FR_L.Init_Len /= 0
           or else TX_L.Total_Image_Size /= TX_L.Code_Size
           or else FR_L.Total_Image_Size /= FR_L.Code_Size
           or else TX_L.Init_ROM_Offset /= TX_L.Code_Size
           or else TX_L.Init_ROM_Addr /= Base_Addr + U32 (TX_L.Code_Size)
           or else TX_L.Entry_Offset /= TX_O (0)
           or else FR_L.Entry_Offset /= FR_O (0)
           or else TX_B.Len /= TX_L.Code_Size
           or else FR_B.Len /= FR_L.Code_Size
         then
            Fail ("image without static sections failed");
         end if;
      end;
   end Test_Image_Sections;

   --  6b. Stage A ABI: 8 register/stack parameters and a nested 6-argument
   --      call. Both backends must match the interpreter bit-exactly.
   procedure Test_Stage_A_ABI is
      M       : IR_Module;
      F_Entry : IR_Function;
      F_Eight : IR_Function;
      F_Six   : IR_Function;
      TX_Offs : TX_CG.Func_Offset_Array;
      FR_Offs : FR_CG.Func_Offset_Array;
   begin
      --  Func 2: G6 (q0..q5) = 3*q0 + 5*q1 + 7*q2 + 11*q3 + 13*q4 + 17*q5
      F_Six.Param_Count := 6;
      F_Six.Param_Types := (0 .. 5 => Ty_U32, others => Ty_U32);
      F_Six.Has_Return  := True;
      F_Six.Return_Type := Ty_U32;
      F_Six.VReg_Count  := 19;
      F_Six.VReg_Types := (0 .. 18 => Ty_U32, others => Ty_U32);
      F_Six.Block_Count := 1;
      Add_Inst (F_Six, 0, Make_Const (13, 3));
      Add_Inst (F_Six, 0, Make_Const (14, 5));
      Add_Inst (F_Six, 0, Make_Const (15, 7));
      Add_Inst (F_Six, 0, Make_Const (16, 11));
      Add_Inst (F_Six, 0, Make_Const (17, 13));
      Add_Inst (F_Six, 0, Make_Const (18, 17));
      Add_Inst (F_Six, 0, Make_BinOp (6, Bin_Mul, 0, 13));
      Add_Inst (F_Six, 0, Make_BinOp (7, Bin_Mul, 1, 14));
      Add_Inst (F_Six, 0, Make_BinOp (8, Bin_Mul, 2, 15));
      Add_Inst (F_Six, 0, Make_BinOp (9, Bin_Mul, 3, 16));
      Add_Inst (F_Six, 0, Make_BinOp (10, Bin_Mul, 4, 17));
      Add_Inst (F_Six, 0, Make_BinOp (11, Bin_Mul, 5, 18));
      Add_Inst (F_Six, 0, Make_BinOp (12, Bin_Add, 6, 7));
      Add_Inst (F_Six, 0, Make_BinOp (12, Bin_Add, 12, 8));
      Add_Inst (F_Six, 0, Make_BinOp (12, Bin_Add, 12, 9));
      Add_Inst (F_Six, 0, Make_BinOp (12, Bin_Add, 12, 10));
      Add_Inst (F_Six, 0, Make_BinOp (12, Bin_Add, 12, 11));
      F_Six.Blocks (0).Term := Make_Ret_Val (12);

      --  Func 1: F8 (p0..p7) = (p0+..+p7) + G6 (p0,p1,p2,p3,p6,p7)
      F_Eight.Param_Count := 8;
      F_Eight.Param_Types := (others => Ty_U32);
      F_Eight.Has_Return  := True;
      F_Eight.Return_Type := Ty_U32;
      F_Eight.VReg_Count  := 17;
      F_Eight.VReg_Types := (0 .. 16 => Ty_U32, others => Ty_U32);
      F_Eight.Block_Count := 1;
      Add_Inst (F_Eight, 0, Make_BinOp (8, Bin_Add, 0, 1));
      Add_Inst (F_Eight, 0, Make_BinOp (9, Bin_Add, 2, 3));
      Add_Inst (F_Eight, 0, Make_BinOp (10, Bin_Add, 4, 5));
      Add_Inst (F_Eight, 0, Make_BinOp (11, Bin_Add, 6, 7));
      Add_Inst (F_Eight, 0, Make_BinOp (12, Bin_Add, 8, 9));
      Add_Inst (F_Eight, 0, Make_BinOp (13, Bin_Add, 10, 11));
      Add_Inst (F_Eight, 0, Make_BinOp (14, Bin_Add, 12, 13));
      Add_Inst
        (F_Eight, 0,
         Make_Call (True, 15, 2, 6, (0 => 0, 1 => 1, 2 => 2, 3 => 3,
                                     4 => 6, 5 => 7, others => 0)));
      Add_Inst (F_Eight, 0, Make_BinOp (16, Bin_Add, 14, 15));
      F_Eight.Blocks (0).Term := Make_Ret_Val (16);

      --  Func 0: Entry (a,b,c,d) calls F8 twice; the second call permutes
      --  the register arguments and uses different stack constants.
      F_Entry.Param_Count := 4;
      F_Entry.Param_Types := (others => Ty_U32);
      F_Entry.Has_Return  := True;
      F_Entry.Return_Type := Ty_U32;
      F_Entry.VReg_Count  := 15;
      F_Entry.VReg_Types := (0 .. 14 => Ty_U32, others => Ty_U32);
      F_Entry.Block_Count := 1;
      Add_Inst (F_Entry, 0, Make_Const (4, 5));
      Add_Inst (F_Entry, 0, Make_Const (5, 6));
      Add_Inst (F_Entry, 0, Make_Const (6, 7));
      Add_Inst (F_Entry, 0, Make_Const (7, 8));
      Add_Inst
        (F_Entry, 0,
         Make_Call (True, 8, 1, 8, (0 => 0, 1 => 1, 2 => 2, 3 => 3,
                                    4 => 4, 5 => 5, 6 => 6, 7 => 7)));
      Add_Inst (F_Entry, 0, Make_Const (9, 9));
      Add_Inst (F_Entry, 0, Make_Const (10, 10));
      Add_Inst (F_Entry, 0, Make_Const (11, 11));
      Add_Inst (F_Entry, 0, Make_Const (12, 12));
      Add_Inst
        (F_Entry, 0,
         Make_Call (True, 13, 1, 8, (0 => 3, 1 => 2, 2 => 1, 3 => 0,
                                     4 => 9, 5 => 10, 6 => 11, 7 => 12)));
      Add_Inst (F_Entry, 0, Make_BinOp (14, Bin_Add, 8, 13));
      F_Entry.Blocks (0).Term := Make_Ret_Val (14);

      M.Func_Count := 3;
      M.Funcs (0)  := F_Entry;
      M.Funcs (1)  := F_Eight;
      M.Funcs (2)  := F_Six;

      Compile_And_Audit ("stage_a_abi", M, TX_Offs, FR_Offs);
      --  Entry(3,5,7,11) = 483 + 551 = 1034
      Run_Interp_Case
        ("eight_params", M, 0, TX_Offs (0), FR_Offs (0), "stage_a_abi", 3, 5, 7, 11, 1034);
      --  Entry(1,2,3,4) = 341 + 451 = 792
      Run_Interp_Case
        ("eight_params_b", M, 0, TX_Offs (0), FR_Offs (0), "stage_a_abi", 1, 2, 3, 4, 792);
   end Test_Stage_A_ABI;

   --  6c. Stage A interrupt/vector wrappers. Emits a TX19A vector image for
   --      the live CpuProbe ICU run and an FR80 image for static auditing.
   procedure Test_Stage_A_ISR is
      M         : IR_Module;
      F         : IR_Function;
      Sentinel  : constant U32 := 16#8001_0000#;
      TX_Base   : constant U32 := 16#BFC0_0400#;
      FR_Base   : constant U32 := 16#0001_0000#;
      TX_Buf    : Code_Buffer;
      FR_Buf    : Code_Buffer;
      TX_Off    : Natural;
      FR_Off    : Natural;
      TX_St     : TX_CG.Codegen_Status;
      FR_St     : FR_CG.Codegen_Status;
      Bad_M     : IR_Module;
   begin
      --  G0 IVR, G1 INTCLR, G2 ILEV and G3 the RAM sentinel.
      M.Global_Count := 4;
      M.Globals (0) :=
        (Section => Sec_Data, Addr => 16#FF00_1080#, Size_Bytes => 4,
         Align_Bytes => 4, Has_Init => False, Init_Offset => 0, Init_Size => 0,
         Is_Volatile => True);
      M.Globals (1) :=
        (Section => Sec_Data, Addr => 16#FF00_10C0#, Size_Bytes => 4,
         Align_Bytes => 4, Has_Init => False, Init_Offset => 0, Init_Size => 0,
         Is_Volatile => True);
      M.Globals (2) :=
        (Section => Sec_Data, Addr => 16#FF00_110C#, Size_Bytes => 4,
         Align_Bytes => 4, Has_Init => False, Init_Offset => 0, Init_Size => 0,
         Is_Volatile => True);
      M.Globals (3) :=
        (Section => Sec_Data, Addr => Sentinel, Size_Bytes => 4,
         Align_Bytes => 4, Has_Init => False, Init_Offset => 0, Init_Size => 0,
         Is_Volatile => False);

      F.Has_Return  := False;
      F.VReg_Count  := 10;
      F.VReg_Types (0) := Ty_Addr32;
      F.VReg_Types (1) := Ty_U32;
      F.VReg_Types (2) := Ty_Addr32;
      F.VReg_Types (3) := Ty_Addr32;
      F.VReg_Types (4) := Ty_U32;
      F.VReg_Types (5) := Ty_Addr32;
      F.VReg_Types (6) := Ty_U32;
      F.VReg_Types (7) := Ty_U32;
      F.VReg_Types (8) := Ty_U32;
      F.VReg_Types (9) := Ty_Addr32;
      F.Block_Count := 1;

      --  read IVR, acknowledge INTCLR, pop ILEV, increment the sentinel.
      Add_Inst (F, 0, Make_Global_Addr (0, 0, 0));
      Add_Inst (F, 0, Make_Load (1, Width_32, 0, Is_Volatile => True));
      Add_Inst (F, 0, Make_Global_Addr (2, 1, 0));
      Add_Inst (F, 0, Make_Store (Width_32, 2, 1, Is_Volatile => True));
      Add_Inst (F, 0, Make_Global_Addr (3, 2, 0));
      Add_Inst (F, 0, Make_Const (4, 0));
      Add_Inst (F, 0, Make_Store (Width_32, 3, 4, Is_Volatile => True));
      Add_Inst (F, 0, Make_Global_Addr (5, 3, 0));
      Add_Inst (F, 0, Make_Load (6, Width_32, 5));
      Add_Inst (F, 0, Make_Const (7, 1));
      Add_Inst (F, 0, Make_BinOp (8, Bin_Add, 6, 7));
      Add_Inst (F, 0, Make_Global_Addr (9, 3, 0));
      Add_Inst (F, 0, Make_Store (Width_32, 9, 8));
      F.Blocks (0).Term := Make_Ret_Void;

      M.Func_Count := 1;
      M.Funcs (0)  := F;

      TX_CG.Compile_ISR_Wrapper (M, 0, TX_Base, TX_Buf, TX_Off, TX_St);
      if TX_St /= TX_CG.Codegen_OK then
         Fail ("TX19A ISR wrapper compile failed: " & TX_St'Image);
         return;
      end if;
      Audit_TX19A_Binary ("stage_a_isr", TX_Buf);
      if TX_Off mod 4 /= 0 or else TX_Off = 0 or else TX_Off >= TX_Buf.Len then
         Fail ("TX19A ISR handler offset is not a valid code offset");
      end if;

      FR_CG.Compile_ISR_Wrapper (M, 0, FR_Base, FR_Buf, FR_Off, FR_St);
      if FR_St /= FR_CG.Codegen_OK then
         Fail ("FR80 ISR wrapper compile failed: " & FR_St'Image);
         return;
      end if;
      Audit_FR80_Binary ("stage_a_isr", FR_Buf);
      if FR_Off mod 2 /= 0 or else FR_Off = 0 or else FR_Off >= FR_Buf.Len then
         Fail ("FR80 ISR handler offset is not a valid code offset");
      end if;

      --  Normal framed functions must still reject an interrupt return.
      declare
         N : IR_Module;
      begin
         N.Func_Count := 1;
         N.Funcs (0).Block_Count := 1;
         Add_Inst (N.Funcs (0), 0, Make_Sys_Ctrl (Ctrl_TX_Eret));
         N.Funcs (0).Blocks (0).Term := Make_Ret_Void;
         declare
            B  : Code_Buffer;
            O  : TX_CG.Func_Offset_Array;
            S  : TX_CG.Codegen_Status;
         begin
            TX_CG.Compile_Module (N, TX_Base, B, O, S);
            if S /= TX_CG.Codegen_Unsupported_Target_Op or else B.Len /= 0 then
               Fail ("TX19A ordinary frame accepted ERET after the ISR entry was added");
            end if;
         end;
      end;

      --  Non-void, parameterised and non-leaf functions are not ISR handlers.
      Bad_M.Func_Count := 1;
      Bad_M.Funcs (0).Block_Count := 1;
      Bad_M.Funcs (0).Param_Count := 1;
      Bad_M.Funcs (0).Param_Types (0) := Ty_U32;
      Bad_M.Funcs (0).VReg_Count := 1;
      Bad_M.Funcs (0).VReg_Types (0) := Ty_U32;
      Bad_M.Funcs (0).Blocks (0).Term := Make_Ret_Void;
      declare
         B  : Code_Buffer;
         O  : TX_CG.Func_Offset_Array;
         H  : Natural;
         S  : TX_CG.Codegen_Status;
         pragma Unreferenced (O);
      begin
         TX_CG.Compile_ISR_Wrapper (Bad_M, 0, TX_Base, B, H, S);
         if S /= TX_CG.Codegen_Bad_ISR_Handler then
            Fail ("TX19A accepted a parameterised ISR handler");
         end if;
      end;

      if Emit_Mode then
         Write_Binary (Emit_Dir & "/stage_a_isr_tx.bin", TX_Buf);
         Write_Binary (Emit_Dir & "/stage_a_isr_fr.bin", FR_Buf);
         Ada.Text_IO.Put_Line
           (Isr_File,
            "TX" & ASCII.HT & "stage_a_isr" & ASCII.HT
            & Hex_U32 (TX_Base) & ASCII.HT & TX_Off'Image & ASCII.HT
            & Hex_U32 (Sentinel) & ASCII.HT
            & Hex_U32 (16#FF00_1080#) & ASCII.HT
            & Hex_U32 (16#FF00_10C0#) & ASCII.HT
            & Hex_U32 (16#FF00_110C#) & ASCII.HT
            & Hex_U32 (2 * 4));
         Ada.Text_IO.Put_Line
           (Isr_File,
            "FR" & ASCII.HT & "stage_a_isr" & ASCII.HT
            & Hex_U32 (FR_Base) & ASCII.HT & FR_Off'Image);
      end if;
   end Test_Stage_A_ISR;

begin
   if Emit_Mode then
      Ada.Text_IO.Create (Cases_File, Ada.Text_IO.Out_File, Emit_Dir & "/cases.tsv");
      Ada.Text_IO.Create (Sections_File, Ada.Text_IO.Out_File, Emit_Dir & "/sections.tsv");
      Ada.Text_IO.Create (Isr_File, Ada.Text_IO.Out_File, Emit_Dir & "/stage_a_isr.tsv");
   end if;

   Test_Negative_Verifier;
   Test_Call_Order_Verifier;
   Test_Global_Init_Metadata;
   Test_Interp_Init_Globals;
   Test_Image_Sections;
   Test_Backend_Boundaries;
   Test_FR80_Transfers;
   Test_FR80_Frames;
   Test_Boot_Regions;
   Test_Arith_Ops;
   Test_Cmp_And_Cast;
   Test_Loops;
   Test_Frame_Mem_BE;
   Test_Multi_Call;
   Test_Stage_A_ABI;
   Test_MMIO_Volatile;
   Test_Stage_A_ISR;

   if Emit_Mode then
      Ada.Text_IO.Close (Cases_File);
      Ada.Text_IO.Close (Sections_File);
      Ada.Text_IO.Close (Isr_File);
   end if;

   if Failed then
      raise Program_Error with "Rujitsu codegen selftest failed";
   end if;
   Ada.Text_IO.Put_Line ("Rujitsu IR/verifier/interp/codegen selftest passed (TX19A + FR80)");
   end Run_Main;

   task Worker with Storage_Size => 32 * 1024 * 1024;

   task body Worker is
   begin
      Run_Main;
   exception
      when E : others =>
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "rujitsu_codegen_selftest error: " & Ada.Exceptions.Exception_Information (E));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end Worker;
begin
   null;
end Rujitsu_Codegen_Selftest;
