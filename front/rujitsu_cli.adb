with Ada.Command_Line;
with Ada.Exceptions;
with Ada.Streams.Stream_IO;
with Ada.Text_IO;
with Rujitsu_Types;         use Rujitsu_Types;
with Rujitsu_Code_Buf;      use Rujitsu_Code_Buf;
with Rujitsu_IR;            use Rujitsu_IR;
with Rujitsu_IR_Verify;
with Rujitsu_IR_Opt;
with Rujitsu_Image;
with Rujitsu_Obj;           use Rujitsu_Obj;
with Rujitsu_Front_Lex;     use Rujitsu_Front_Lex;
with Rujitsu_Front_State;   use Rujitsu_Front_State;
with Rujitsu_Front_Lower;   use Rujitsu_Front_Lower;
with Rujitsu_TX19A_Codegen;
with Rujitsu_FR80_Codegen;

--  Standalone host CLI driver for the rujitsu Mini-SPARK compiler (`rjt` / `rujitsu`).
--  Usage:
--    rjt --target <tx19a|fr80> --base <addr> --out <file.bin>
--        [--profile <d800-tx19a|generic-tx19a|d800-fr80|generic-fr80>]
--        [--entry <name>] [--spec <file.ads>] --body <file.adb>
--        [--spec <file.ads>] [--body <file.adb> ...]
--        [--map <file.map>] [--opt[=0|1]] [--stats]
--
--    rjt --target <tx19a|fr80> --emit-obj <out.rjobj>
--        ([--spec <file.ads>] --body <file.adb> ...) [--opt] [--stats]
--
--    rjt --link <a.rjobj> [--link <b.rjobj> ...] --out <image.bin>
--        [--profile <...>] [--entry <name>] [--map <file.map>]
--        [--opt] [--stats]
--
--    rjt --check [--target <tx19a|fr80>] [--opt] [--stats]
--        ([--spec <file.ads>] --body <file.adb> ...)
--
--    rjt --version
--    rjt --help
--
--  Each adjacent --spec/--body group describes one package; a repeated --spec
--  opens a new package slot, so a specification without a body is possible.
--  The original body-then-spec invocation remains valid. Packages are linked
--  into one IR module; all function symbols are printed, with
--  package-qualified names when more than one package is present.
--
--  --opt is off by default, so baseline invocations stay byte-identical.
--  When enabled, D800-IR optimization runs after the mandatory lowering
--  verification and the optimized module is verified again before code
--  generation. --check stops after verification (no --out needed), and
--  --stats prints a deterministic target/IR/section summary.
procedure Rujitsu_CLI is
   procedure Run_Main is
   package TX_CG  renames Rujitsu_TX19A_Codegen;
   package FR_CG  renames Rujitsu_FR80_Codegen;
   use type TX_CG.Codegen_Status;
   use type FR_CG.Codegen_Status;

   Max_Path_Len : constant := 512;
   Max_Packages : constant := Rujitsu_Front_Lower.Max_Packages;
   Max_Objects  : constant := 24;

   subtype Path_Len_T is Natural range 0 .. Max_Path_Len;

   type Path_Text is record
      Len  : Path_Len_T := 0;
      Text : String (1 .. Max_Path_Len) := (others => ' ');
   end record;

   type Path_List is array (Positive range <>) of Path_Text;

   type Offset_View is array (Func_Id) of Natural;

   type Obj_Text_Ptr is access Rujitsu_Obj.Obj_Text;
   type Obj_Image_Ptr is access Rujitsu_Obj.Obj_Image;
   type IR_Module_Ptr is access Rujitsu_IR.IR_Module;
   type Package_List_Ptr is access Package_List;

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

   function Img (N : Natural) return String is
      S : constant String := N'Image;
   begin
      return S (S'First + 1 .. S'Last);
   end Img;

   Version_Text : constant String :=
     "rjt (rujitsu) 1.1.0 (Mini-SPARK -> D800-IR -> TX19A/FR80, SPARK Silver/Gold verified)";

   procedure Put_Help is
      use Ada.Text_IO;
   begin
      Put_Line (Version_Text);
      Put_Line ("");
      Put_Line ("Usage:");
      Put_Line ("  rjt --target <tx19a|fr80> --out <image.bin> [options]");
      Put_Line ("      [--spec <file.ads>] --body <file.adb> [--body <file.adb> ...]");
      Put_Line ("  rjt --target <tx19a|fr80> --emit-obj <out.rjobj> [options] ...");
      Put_Line ("  rjt --link <a.rjobj> [--link <b.rjobj> ...] --out <image.bin> [options]");
      Put_Line ("  rjt --check [--target <tx19a|fr80>] [--opt] [--stats] ...");
      Put_Line ("");
      Put_Line ("Options:");
      Put_Line ("  --target <tx19a|fr80>  Select the CPU A (TX19A) or CPU B (FR80) backend.");
      Put_Line ("  --profile <name>       d800-tx19a, generic-tx19a, d800-fr80 or generic-fr80;");
      Put_Line ("                         also selects the target when --target is omitted.");
      Put_Line ("  -O, --opt              Enable D800-IR constant folding, copy propagation and");
      Put_Line ("                         dead pure-instruction elimination before code generation");
      Put_Line ("                         (followed by a full IR re-verification).");
      Put_Line ("  --opt=1, --opt=0       Explicitly enable or disable optimization.");
      Put_Line ("  --check                Lex, parse, lower, optionally optimize and verify only;");
      Put_Line ("                         no --out and no machine code are required.");
      Put_Line ("  --stats                Print a deterministic target/profile/IR/section summary.");
      Put_Line ("  --emit-obj <file>      Write a separate-compilation .rjobj container.");
      Put_Line ("  --link <file>          Link a .rjobj object; repeat for multiple objects.");
      Put_Line ("  --map <file>           Write the symbol and section map.");
      Put_Line ("  --entry <name>         Require a unique entry point (qualified or bare).");
      Put_Line ("  --base <addr>          Code base address (default 0x00010000).");
      Put_Line ("  --data-base <addr>     Static data base (default 0x00020000); implies --image-mode.");
      Put_Line ("  --image-mode           Emit the startup stub and .rodata/.data/.bss image.");
      Put_Line ("  --version              Print the compiler version and exit.");
      Put_Line ("  -h, --help             Print this help and exit.");
      Put_Line ("");
      Put_Line ("Examples:");
      Put_Line ("  rjt --target tx19a --spec boot/boot_regions.ads \\");
      Put_Line ("      --body boot/boot_regions.adb --out boot_regions.bin");
      Put_Line ("  rjt --target fr80 -O --stats --spec pkg.ads --body pkg.adb --out pkg.bin");
      Put_Line ("  rjt --check --opt --body pkg.adb");
      Put_Line ("  rjt --target tx19a --emit-obj a.rjobj --body pkg.adb");
      Put_Line ("  rjt --link a.rjobj --link b.rjobj --out image.bin --stats");
   end Put_Help;

   function Count_IR_Instructions (M : IR_Module) return Natural is
      Total : Natural := 0;
   begin
      for Fi in Func_Id loop
         if Fi < M.Func_Count then
            for B in Block_Id loop
               if B < M.Funcs (Fi).Block_Count then
                  Total := Total + Natural (M.Funcs (Fi).Blocks (B).Inst_Count);
               end if;
            end loop;
         end if;
      end loop;
      return Total;
   end Count_IR_Instructions;

   procedure Put_Stats
     (Target_Name  : String;
      Profile      : Rujitsu_Obj.Profile_Kind;
      Pkg_Count    : Natural;
      M            : IR_Module;
      Has_Opt      : Boolean;
      Insts_Before : Natural;
      Insts_After  : Natural;
      Has_Code     : Boolean;
      Text_Bytes   : Natural;
      Entry_Off    : Natural)
   is
      use Ada.Text_IO;
      Rodata : Natural := 0;
      Data   : Natural := 0;
      Bss    : Natural := 0;
   begin
      for G in Global_Id loop
         if G < M.Global_Count and then not M.Globals (G).Is_Volatile then
            declare
               Size : constant Natural := Natural (M.Globals (G).Size_Bytes);
            begin
               case M.Globals (G).Section is
                  when Sec_Rodata => Rodata := Rodata + Size;
                  when Sec_Data   => Data := Data + Size;
                  when Sec_Bss    => Bss := Bss + Size;
               end case;
            end;
         end if;
      end loop;
      Put_Line ("rujitsu stats");
      Put_Line ("target: " & Target_Name);
      Put_Line ("profile: " & Rujitsu_Obj.Profile_Text (Profile));
      Put_Line ("packages: " & Img (Pkg_Count));
      Put_Line ("functions: " & Img (M.Func_Count));
      if Has_Opt then
         Put_Line ("ir-instructions: " & Img (Insts_Before) & " -> " & Img (Insts_After));
      else
         Put_Line ("ir-instructions: " & Img (Insts_Before));
      end if;
      if Has_Code then
         Put_Line ("text-bytes: " & Img (Text_Bytes));
         Put_Line ("rodata-bytes: " & Img (Rodata));
         Put_Line ("data-bytes: " & Img (Data));
         Put_Line ("bss-bytes: " & Img (Bss));
         Put_Line ("entry-offset: " & Hex_U32 (U32 (Entry_Off)));
      end if;
   end Put_Stats;

   function Parse_U32 (S : String) return U32 is
      Acc  : U32 := 0;
      Base : U32 := 10;
      Idx  : Integer := S'First;
   begin
      if S'Length >= 2 and then S (S'First) = '0'
        and then (S (S'First + 1) = 'x' or else S (S'First + 1) = 'X')
      then
         Base := 16;
         Idx  := S'First + 2;
      end if;
      if Idx > S'Last then
         raise Constraint_Error with "Empty numeric argument: " & S;
      end if;
      for I in Idx .. S'Last loop
         declare
            C : constant Character := S (I);
            D : U32;
         begin
            if C in '0' .. '9' then
               D := U32 (Character'Pos (C) - Character'Pos ('0'));
            elsif Base = 16 and then C in 'A' .. 'F' then
               D := U32 (10 + Character'Pos (C) - Character'Pos ('A'));
            elsif Base = 16 and then C in 'a' .. 'f' then
               D := U32 (10 + Character'Pos (C) - Character'Pos ('a'));
            else
               raise Constraint_Error with "Bad numeric argument: " & S;
            end if;
            if Acc > (U32'Last - D) / Base then
               raise Constraint_Error with "Numeric argument exceeds 32 bits: " & S;
            end if;
            Acc := Acc * Base + D;
         end;
      end loop;
      return Acc;
   end Parse_U32;

   function Store_Path (V : String; P : out Path_Text) return Boolean is
   begin
      P := (others => <>);
      if V'Length = 0 or else V'Length > Max_Path_Len then
         return False;
      end if;
      P.Len := V'Length;
      if V'Length > 0 then
         P.Text (1 .. V'Length) := V;
      end if;
      return True;
   end Store_Path;

   function Lower_Char (C : Character) return Character is
     (if C in 'A' .. 'Z' then Character'Val (Character'Pos (C) + 32) else C);

   procedure Store_Unit_Path
     (Name : Ident_Name; Suffix : String; P : out Path_Text)
   is
      Total : constant Natural := Name.Len + Suffix'Length;
   begin
      P := (others => <>);
      if Total = 0 or else Total > Max_Path_Len then
         return;
      end if;
      P.Len := Total;
      for I in 1 .. Name.Len loop
         P.Text (I) := Lower_Char (Name.Text (I));
      end loop;
      P.Text (Name.Len + 1 .. Total) := Suffix;
   end Store_Unit_Path;

   function Spec_Matches (Src : Package_Source; Pkg : Obj_Package) return Boolean is
   begin
      if (if Src.Spec.Len = 0 then Pkg.Spec.Len /= 0 else Pkg.Spec.Len = 0)
        or else Natural (Src.Spec.Len) /= Natural (Pkg.Spec.Len)
      then
         return False;
      end if;
      for I in 1 .. Natural (Src.Spec.Len) loop
         if Src.Spec.Text (I) /= Pkg.Spec.Text (I) then
            return False;
         end if;
      end loop;
      return True;
   end Spec_Matches;

   function Body_Matches (Src : Package_Source; Pkg : Obj_Package) return Boolean is
   begin
      if (if Src.Body_Src.Len = 0 then Pkg.Body_Src.Len /= 0 else Pkg.Body_Src.Len = 0)
        or else Natural (Src.Body_Src.Len) /= Natural (Pkg.Body_Src.Len)
      then
         return False;
      end if;
      for I in 1 .. Natural (Src.Body_Src.Len) loop
         if Src.Body_Src.Text (I) /= Pkg.Body_Src.Text (I) then
            return False;
         end if;
      end loop;
      return True;
   end Body_Matches;

   procedure Copy_Obj_Sources (Src : Obj_Package; Dst : in out Package_Source) is
   begin
      Dst.Spec.Len := Natural (Src.Spec.Len);
      for I in 1 .. Natural (Src.Spec.Len) loop
         Dst.Spec.Text (I) := Src.Spec.Text (I);
      end loop;
      Dst.Body_Src.Len := Natural (Src.Body_Src.Len);
      for I in 1 .. Natural (Src.Body_Src.Len) loop
         Dst.Body_Src.Text (I) := Src.Body_Src.Text (I);
      end loop;
   end Copy_Obj_Sources;

   procedure Read_File_Into (Path : String; Src : out Source_Text) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
      S : Stream_Access;
      B : U8;
   begin
      Src := (others => <>);
      Open (F, In_File, Path);
      S := Stream (F);
      while not End_Of_File (F) loop
         if Src.Len = Max_Source_Len then
            Close (F);
            raise Constraint_Error with "Source file exceeds " & Img (Max_Source_Len) & " bytes: " & Path;
         end if;
         U8'Read (S, B);
         Src.Len := Src.Len + 1;
         Src.Text (Src.Len) := Character'Val (Natural (B));
      end loop;
      Close (F);
   end Read_File_Into;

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

   procedure Read_Object_File
     (Path : String; Text : Obj_Text_Ptr; OK : out Boolean)
   is
      use Ada.Streams.Stream_IO;
      F : File_Type;
      S : Stream_Access;
      B : U8;
   begin
      Text.all := (others => <>);
      OK := False;
      begin
         Open (F, In_File, Path);
      exception
         when others =>
            return;
      end;
      S := Stream (F);
      while not End_Of_File (F) loop
         if Text.Len = Rujitsu_Obj.Max_Obj_Chars then
            Close (F);
            return;
         end if;
         U8'Read (S, B);
         Text.Len := Text.Len + 1;
         Text.Data (Text.Len) := Character'Val (Natural (B));
      end loop;
      Close (F);
      OK := True;
   end Read_Object_File;

   procedure Write_Object_File (Path : String; Text : Obj_Text_Ptr) is
      use Ada.Streams.Stream_IO;
      F : File_Type;
      S : Stream_Access;
   begin
      Create (F, Out_File, Path);
      S := Stream (F);
      for I in 1 .. Text.Len loop
         U8'Write (S, U8 (Character'Pos (Text.Data (I))));
      end loop;
      Close (F);
   end Write_Object_File;

   function Base_Start (N : Ident_Name) return Positive is
   begin
      for I in 1 .. N.Len loop
         if N.Text (I) = '.' and then I < N.Len then
            return I + 1;
         end if;
      end loop;
      return 1;
   end Base_Start;

   function Upper_Char (C : Character) return Character is
     (if C in 'a' .. 'z' then Character'Val (Character'Pos (C) - 32) else C);

   function Ident_Equals_Text
     (N : Ident_Name; Start : Positive; Text : String; Len : Natural) return Boolean
   is
   begin
      if Len = 0 or else Start > N.Len or else N.Len - Start + 1 /= Len then
         return False;
      end if;
      for I in 1 .. Len loop
         if Upper_Char (N.Text (Start + I - 1)) /= Upper_Char (Text (Text'First + I - 1)) then
            return False;
         end if;
      end loop;
      return True;
   end Ident_Equals_Text;

   procedure Check_Entry
     (Names : Func_Name_Array; Count : Natural; Entry_Name : Path_Text; OK : out Boolean)
   is
      Full_Matches : Natural := 0;
      Base_Matches : Natural := 0;
   begin
      OK := False;
      if Entry_Name.Len = 0 then
         OK := True;
         return;
      end if;
      for Fi in Func_Id loop
         if Fi < Count then
            if Ident_Equals_Text (Names (Fi), 1, Entry_Name.Text, Entry_Name.Len) then
               Full_Matches := Full_Matches + 1;
            end if;
            if Ident_Equals_Text (Names (Fi), Base_Start (Names (Fi)), Entry_Name.Text, Entry_Name.Len) then
               Base_Matches := Base_Matches + 1;
            end if;
         end if;
      end loop;
      if Full_Matches = 1 then
         OK := True;
      elsif Full_Matches = 0 and then Base_Matches = 1 then
         OK := True;
      end if;
   end Check_Entry;

   procedure Put_Symbol_Line (N : Ident_Name; Single : Boolean; Addr : U32) is
      Start : constant Positive := (if Single then Base_Start (N) else 1);
   begin
      Ada.Text_IO.Put_Line (N.Text (Start .. N.Len) & ASCII.HT & Hex_U32 (Addr));
   end Put_Symbol_Line;

   function Error_Message (E : Rujitsu_Front_State.Front_Error) return String is
     (case E is
         when Front_OK                 => "no error",
         when Front_Lex_Error          => "lexical error",
         when Front_Syntax_Error       => "syntax error",
         when Front_Forbidden_Construct => "forbidden Ada construct",
         when Front_Type_Error         => "type mismatch",
         when Front_Undefined_Symbol   => "undefined symbol",
         when Front_Duplicate_Symbol   => "duplicate symbol",
         when Front_Limit_Exceeded     => "capacity limit exceeded",
         when Front_Recursion_Detected => "recursive call graph",
         when Front_IR_Verify_Failed   => "IR verification failed");

   function Error_Unit_Path
     (C_Res : Compile_Result; Pkg_Count : Natural; In_Body : Boolean;
      Specs, Bodies : Path_List) return String
   is
      U : constant Natural :=
        (if Natural (C_Res.Unit) < Pkg_Count and then Pkg_Count > 0
         then Natural (C_Res.Unit) else 0);
   begin
      if In_Body then
         if Bodies (U + 1).Len > 0 then
            return Bodies (U + 1).Text (1 .. Bodies (U + 1).Len);
         elsif Specs (U + 1).Len > 0 then
            return Specs (U + 1).Text (1 .. Specs (U + 1).Len);
         end if;
      else
         if Specs (U + 1).Len > 0 then
            return Specs (U + 1).Text (1 .. Specs (U + 1).Len);
         elsif Bodies (U + 1).Len > 0 then
            return Bodies (U + 1).Text (1 .. Bodies (U + 1).Len);
         end if;
      end if;
      return "<unit_" & Img (U) & ">";
   end Error_Unit_Path;

   procedure Report_Compile_Error
     (C_Res : Compile_Result; Pkg_Count : Natural;
      Specs, Bodies : Path_List)
   is
      Path : constant String :=
        Error_Unit_Path (C_Res, Pkg_Count, C_Res.In_Body, Specs, Bodies);
      Col  : constant Positive := C_Res.Column;
   begin
      Ada.Text_IO.Put_Line
        (Path & ":" & Img (C_Res.Line) & ":" & Img (Col)
         & ": error: " & C_Res.Err'Image & " - " & Error_Message (C_Res.Err));
      Ada.Text_IO.Put_Line
        ("Compile error: " & C_Res.Err'Image & " at line" & C_Res.Line'Image);
   end Report_Compile_Error;

   function Func_Size
     (M : IR_Module; Offs : Offset_View; Fi : Func_Id; Code_End : Natural) return Natural
   is
      Best : Natural := Code_End;
   begin
      for J in Func_Id loop
         if J < M.Func_Count and then Offs (J) > Offs (Fi) and then Offs (J) < Best then
            Best := Offs (J);
         end if;
      end loop;
      if Best <= Offs (Fi) or else Offs (Fi) > Code_End then
         return 0;
      end if;
      return Best - Offs (Fi);
   end Func_Size;

   procedure Write_Map
     (Path        : String;
      Profile     : Rujitsu_Obj.Profile_Kind;
      Base_Addr   : U32;
      Code_Size   : Natural;
      Init_Addr   : U32;
      Init_Len    : Natural;
      Default_Data : U32;
      M           : IR_Module;
      C_Res       : Compile_Result;
      Offs        : Offset_View)
   is
      use Ada.Text_IO;
      F : File_Type;

      function Section_Text (S : Section_Kind) return String is
        (case S is
            when Sec_Rodata => "RODATA",
            when Sec_Data   => "DATA",
            when Sec_Bss    => "BSS");

      Data_Low  : U32 := 0;
      Data_High : U32 := 0;
      Has_Data  : Boolean := False;
      Sec_Low   : array (Section_Kind) of U32 := (others => 0);
      Sec_High  : array (Section_Kind) of U32 := (others => 0);
      Sec_Valid : array (Section_Kind) of Boolean := (others => False);
   begin
      for G in Global_Id loop
         if G < M.Global_Count and then not M.Globals (G).Is_Volatile
           and then M.Globals (G).Addr /= 0
         then
            declare
               S     : constant Section_Kind := M.Globals (G).Section;
               Low   : constant U32 := M.Globals (G).Addr;
               High  : constant U32 := M.Globals (G).Addr + M.Globals (G).Size_Bytes;
            begin
               if not Has_Data then
                  Data_Low  := Low;
                  Data_High := High;
                  Has_Data  := True;
               else
                  if Low < Data_Low then
                     Data_Low := Low;
                  end if;
                  if High > Data_High then
                     Data_High := High;
                  end if;
               end if;
               if not Sec_Valid (S) then
                  Sec_Low (S)  := Low;
                  Sec_High (S) := High;
                  Sec_Valid (S) := True;
               else
                  if Low < Sec_Low (S) then
                     Sec_Low (S) := Low;
                  end if;
                  if High > Sec_High (S) then
                     Sec_High (S) := High;
                  end if;
               end if;
            end;
         end if;
      end loop;

      Create (F, Out_File, Path);
      Put_Line (F, "# rujitsu v1.0 symbol and section map");
      Put_Line (F, "PROFILE " & Profile_Text (Profile));
      Put_Line (F, "CODE_BASE " & Hex_U32 (Base_Addr));
      Put_Line (F, "CODE_SIZE " & Hex_U32 (U32 (Code_Size)));
      Put_Line (F, "INIT_ROM " & Hex_U32 (Init_Addr) & " " & Hex_U32 (U32 (Init_Len)));
      Put_Line (F, "DATA_BASE " & Hex_U32 ((if Has_Data then Data_Low else Default_Data)));
      if Code_Size > 0 then
         Put_Line (F, "SECTION CODE " & Hex_U32 (Base_Addr) & " " & Hex_U32 (U32 (Code_Size)));
      end if;
      if Init_Len > 0 then
         Put_Line (F, "SECTION RODATA " & Hex_U32 (Init_Addr) & " " & Hex_U32 (U32 (Init_Len)));
      end if;
      for S in Section_Kind loop
         if S /= Sec_Rodata and then Sec_Valid (S) then
            Put_Line
              (F, "SECTION " & Section_Text (S) & " " & Hex_U32 (Sec_Low (S)) & " "
               & Hex_U32 (Sec_High (S) - Sec_Low (S)));
         end if;
      end loop;
      for Fi in Func_Id loop
         if Fi < M.Func_Count then
            Put_Line
              (F, "SYMBOL " & C_Res.Func_Names (Fi).Text (1 .. C_Res.Func_Names (Fi).Len)
               & " " & Hex_U32 (Base_Addr + U32 (Offs (Fi)))
               & " " & Hex_U32 (U32 (Func_Size (M, Offs, Fi, Code_Size))));
         end if;
      end loop;
      for G in Global_Id loop
         if G < M.Global_Count and then not M.Globals (G).Is_Volatile then
            Put_Line
              (F, "GLOBAL " & C_Res.Global_Names (G).Text (1 .. C_Res.Global_Names (G).Len)
               & " " & Hex_U32 (M.Globals (G).Addr)
               & " " & Hex_U32 (M.Globals (G).Size_Bytes)
               & " " & Section_Text (M.Globals (G).Section));
         end if;
      end loop;
      Close (F);
   end Write_Map;

   Target_Arg : String (1 .. 16) := (others => ' ');
   Target_Len : Natural := 0;
   Profile_Sel : Rujitsu_Obj.Profile_Kind := Rujitsu_Obj.Profile_None;
   Profile_Given : Boolean := False;
   Base_Addr  : U32 := 16#0001_0000#;
   Data_Base  : U32 := 16#0002_0000#;
   Data_Base_Given : Boolean := False;
   Image_Mode : Boolean := False;
   Optimize   : Boolean := False;
   Check_Mode : Boolean := False;
   Stats_Mode : Boolean := False;
   Out_Path   : Path_Text := (others => <>);
   Emit_Path  : Path_Text := (others => <>);
   Map_Path   : Path_Text := (others => <>);
   Entry_Path : Path_Text := (others => <>);
   Insts_Before : Natural := 0;
   Opt_Stats    : Rujitsu_IR_Opt.Opt_Stats;

   Spec_Paths : Path_List (1 .. Max_Packages) := (others => <>);
   Body_Paths : Path_List (1 .. Max_Packages) := (others => <>);
   Link_Paths : Path_List (1 .. Max_Objects) := (others => <>);
   Pkg_Count  : Natural := 0;
   Body_Total : Natural := 0;
   Link_Count : Natural := 0;

   Sources    : constant Package_List_Ptr := new Package_List;
   M          : constant IR_Module_Ptr := new Rujitsu_IR.IR_Module;
   C_Res      : Compile_Result;
   Code       : Code_Buffer;
   Entry_OK   : Boolean;
   I          : Positive := 1;
   Obj_Buf    : constant Obj_Text_Ptr := new Rujitsu_Obj.Obj_Text;
   Obj_Img    : constant Obj_Image_Ptr := new Rujitsu_Obj.Obj_Image;
   Obj_Profile : Rujitsu_Obj.Profile_Kind := Rujitsu_Obj.Profile_None;
   Obj_Target  : Rujitsu_Obj.Target_Kind := Rujitsu_Obj.Target_None;
begin
   while I <= Ada.Command_Line.Argument_Count loop
      declare
         Arg : constant String := Ada.Command_Line.Argument (I);
      begin
         if Arg = "--target" and then I < Ada.Command_Line.Argument_Count then
            declare
               V : constant String := Ada.Command_Line.Argument (I + 1);
            begin
               if V'Length > Target_Arg'Length then
                  Ada.Text_IO.Put_Line ("Target name is too long: " & V);
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;
               Target_Len := V'Length;
               Target_Arg (1 .. Target_Len) := V;
            end;
            I := I + 2;
         elsif Arg = "--profile" and then I < Ada.Command_Line.Argument_Count then
            declare
               V : constant String := Ada.Command_Line.Argument (I + 1);
            begin
               Profile_Sel := Rujitsu_Obj.Parse_Profile (V);
               if Profile_Sel = Rujitsu_Obj.Profile_None then
                  Ada.Text_IO.Put_Line
                    ("Unknown profile (expected d800-tx19a, generic-tx19a, "
                     & "d800-fr80 or generic-fr80): " & V);
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;
               Profile_Given := True;
            end;
            I := I + 2;
         elsif Arg = "--base" and then I < Ada.Command_Line.Argument_Count then
            Base_Addr := Parse_U32 (Ada.Command_Line.Argument (I + 1));
            I := I + 2;
         elsif Arg = "--data-base" and then I < Ada.Command_Line.Argument_Count then
            Data_Base := Parse_U32 (Ada.Command_Line.Argument (I + 1));
            Data_Base_Given := True;
            I := I + 2;
         elsif Arg = "--image-mode" then
            Image_Mode := True;
            I := I + 1;
         elsif Arg = "-O" or else Arg = "--opt" then
            Optimize := True;
            I := I + 1;
         elsif Arg = "--opt=0" then
            Optimize := False;
            I := I + 1;
         elsif Arg = "--opt=1" then
            Optimize := True;
            I := I + 1;
         elsif Arg'Length > 6
           and then Arg (Arg'First .. Arg'First + 5) = "--opt="
         then
            Ada.Text_IO.Put_Line ("Invalid optimization level (expected 0 or 1): " & Arg);
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         elsif Arg = "--check" then
            Check_Mode := True;
            I := I + 1;
         elsif Arg = "--stats" then
            Stats_Mode := True;
            I := I + 1;
         elsif Arg = "--version" then
            Ada.Text_IO.Put_Line (Version_Text);
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Success);
            return;
         elsif Arg = "--help" or else Arg = "-h" then
            Put_Help;
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Success);
            return;
         elsif Arg = "--spec" and then I < Ada.Command_Line.Argument_Count then
            if Pkg_Count = 0 then
               Pkg_Count := 1;
            elsif Spec_Paths (Pkg_Count).Len > 0 then
               if Pkg_Count = Max_Packages then
                  Ada.Text_IO.Put_Line ("Too many packages (maximum is " & Img (Max_Packages) & ")");
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;
               Pkg_Count := Pkg_Count + 1;
            end if;
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Spec_Paths (Pkg_Count)) then
               Ada.Text_IO.Put_Line ("Specification path is empty or too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            I := I + 2;
         elsif Arg = "--body" and then I < Ada.Command_Line.Argument_Count then
            if Pkg_Count = 0 then
               Pkg_Count := 1;
            elsif Body_Paths (Pkg_Count).Len > 0 then
               if Pkg_Count = Max_Packages then
                  Ada.Text_IO.Put_Line ("Too many packages (maximum is " & Img (Max_Packages) & ")");
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;
               Pkg_Count := Pkg_Count + 1;
            end if;
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Body_Paths (Pkg_Count)) then
               Ada.Text_IO.Put_Line ("Body path is empty or too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            Body_Total := Body_Total + 1;
            I := I + 2;
         elsif Arg = "--out" and then I < Ada.Command_Line.Argument_Count then
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Out_Path) then
               Ada.Text_IO.Put_Line ("Output path is too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            I := I + 2;
         elsif Arg = "--emit-obj" and then I < Ada.Command_Line.Argument_Count then
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Emit_Path) then
               Ada.Text_IO.Put_Line ("Object path is too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            I := I + 2;
         elsif Arg = "--link" and then I < Ada.Command_Line.Argument_Count then
            if Link_Count = Max_Objects then
               Ada.Text_IO.Put_Line ("Too many object files (maximum is " & Img (Max_Objects) & ")");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            Link_Count := Link_Count + 1;
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Link_Paths (Link_Count)) then
               Ada.Text_IO.Put_Line ("Object path is empty or too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            I := I + 2;
         elsif Arg = "--map" and then I < Ada.Command_Line.Argument_Count then
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Map_Path) then
               Ada.Text_IO.Put_Line ("Map path is too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            I := I + 2;
         elsif Arg = "--entry" and then I < Ada.Command_Line.Argument_Count then
            if not Store_Path (Ada.Command_Line.Argument (I + 1), Entry_Path) then
               Ada.Text_IO.Put_Line ("Entry name is too long (maximum is 512 characters)");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            I := I + 2;
         else
            Ada.Text_IO.Put_Line ("Unknown or incomplete argument: " & Arg);
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
      end;
   end loop;

   --  Reject ambiguous mode combinations before touching any file.
   if Emit_Path.Len > 0 and then Link_Count > 0 then
      Ada.Text_IO.Put_Line ("--emit-obj and --link are mutually exclusive");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   if Profile_Given and then Target_Len > 0 then
      if Rujitsu_Obj.Target_Text (Rujitsu_Obj.Profile_Target (Profile_Sel)) /= Target_Arg (1 .. Target_Len) then
         Ada.Text_IO.Put_Line
           ("Profile " & Rujitsu_Obj.Profile_Text (Profile_Sel)
            & " does not match --target " & Target_Arg (1 .. Target_Len));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
   elsif Profile_Given then
      declare
         T : constant String := Rujitsu_Obj.Target_Text (Rujitsu_Obj.Profile_Target (Profile_Sel));
      begin
         if T'Length <= Target_Arg'Length then
            Target_Len := T'Length;
            Target_Arg (1 .. Target_Len) := T;
         end if;
      end;
   end if;

   if Target_Len > 0
     and then Rujitsu_Obj.Parse_Target (Target_Arg (1 .. Target_Len)) = Rujitsu_Obj.Target_None
   then
      Ada.Text_IO.Put_Line
        ("Unsupported target (expected tx19a or fr80): " & Target_Arg (1 .. Target_Len));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   if Check_Mode then
      if Emit_Path.Len > 0 or else Link_Count > 0 then
         Ada.Text_IO.Put_Line ("--check cannot be combined with --emit-obj or --link");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if Pkg_Count = 0 then
         Ada.Text_IO.Put_Line
           ("Usage: rujitsu_cli --check [--target <tx19a|fr80>] [--opt] [--stats] "
            & "[--spec <ads>] --body <adb> [...]");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
   elsif Emit_Path.Len > 0 then
      if Target_Len = 0 then
         Ada.Text_IO.Put_Line ("--emit-obj requires --target or --profile");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      elsif Pkg_Count = 0 then
         Ada.Text_IO.Put_Line ("--emit-obj requires at least one --spec or --body package");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
      if not Profile_Given then
         Profile_Sel := Rujitsu_Obj.Default_Profile (Rujitsu_Obj.Parse_Target (Target_Arg (1 .. Target_Len)));
      end if;
   elsif Link_Count > 0 then
      if Out_Path.Len = 0 then
         Ada.Text_IO.Put_Line ("--link requires --out");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
   elsif Target_Len = 0 or else Body_Total = 0 or else Out_Path.Len = 0 then
      Ada.Text_IO.Put_Line
        ("Usage: rujitsu_cli --target <tx19a|fr80> --base <addr> --out <bin> "
         & "[--profile <profile>] [--entry <name>] [--data-base <addr>] "
         & "[--image-mode] [--map <map>] [--opt] [--stats] "
         & "[--spec <ads>] --body <adb> [...]");
      Ada.Text_IO.Put_Line
        ("       rujitsu_cli --target <tx19a|fr80> --emit-obj <out.rjobj> "
         & "[--opt] [--stats] [--spec <ads>] --body <adb> [...]");
      Ada.Text_IO.Put_Line
        ("       rujitsu_cli --link <a.rjobj> [--link <b.rjobj> ...] --out <bin> "
         & "[--profile <profile>] [--entry <name>] [--map <map>] [--opt] [--stats]");
      Ada.Text_IO.Put_Line
        ("       rujitsu_cli --check [--target <tx19a|fr80>] [--opt] [--stats] "
         & "[--spec <ads>] --body <adb> [...]");
      Ada.Text_IO.Put_Line ("Run rujitsu_cli --help for the complete option list.");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   if Emit_Path.Len > 0 then
      for K in Package_Index loop
         if K < Pkg_Count then
            if Spec_Paths (K + 1).Len > 0 then
               Read_File_Into
                 (Spec_Paths (K + 1).Text (1 .. Spec_Paths (K + 1).Len), Sources (K).Spec);
            end if;
            if Body_Paths (K + 1).Len > 0 then
               Read_File_Into
                 (Body_Paths (K + 1).Text (1 .. Body_Paths (K + 1).Len), Sources (K).Body_Src);
            end if;
         end if;
      end loop;
   elsif Link_Count > 0 then
      for O in 1 .. Link_Count loop
         declare
            Read_OK : Boolean;
            Dec_St  : Rujitsu_Obj.Obj_Status;
         begin
            Read_Object_File
              (Link_Paths (O).Text (1 .. Link_Paths (O).Len), Obj_Buf, Read_OK);
            if not Read_OK then
               Ada.Text_IO.Put_Line
                 ("Cannot read object (too large or unreadable): "
                  & Link_Paths (O).Text (1 .. Link_Paths (O).Len));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            Rujitsu_Obj.Decode
              (Obj_Buf.Data (1 .. Obj_Buf.Len), Obj_Img.all, Dec_St);
            if Dec_St /= Obj_OK then
               Ada.Text_IO.Put_Line
                 (Link_Paths (O).Text (1 .. Link_Paths (O).Len)
                  & ": invalid rujitsu object: " & Dec_St'Image);
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if Obj_Img.Profile = Profile_None then
               Ada.Text_IO.Put_Line
                 (Link_Paths (O).Text (1 .. Link_Paths (O).Len)
                  & ": object has no target profile");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if not Obj_Img.IR_Valid then
               Ada.Text_IO.Put_Line
                 (Link_Paths (O).Text (1 .. Link_Paths (O).Len)
                  & ": object was not emitted from a validated IR module");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if O = 1 then
               Obj_Profile := Obj_Img.Profile;
               Obj_Target  := Rujitsu_Obj.Profile_Target (Obj_Profile);
            elsif Rujitsu_Obj.Profile_Target (Obj_Img.Profile) /= Obj_Target then
               Ada.Text_IO.Put_Line
                 (Link_Paths (O).Text (1 .. Link_Paths (O).Len)
                  & ": object profile " & Rujitsu_Obj.Profile_Text (Obj_Img.Profile)
                  & " is incompatible with " & Rujitsu_Obj.Target_Text (Obj_Target));
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if Profile_Given then
               if Rujitsu_Obj.Profile_Target (Profile_Sel) /= Obj_Target then
                  Ada.Text_IO.Put_Line
                    ("Requested profile " & Rujitsu_Obj.Profile_Text (Profile_Sel)
                     & " does not match object target " & Rujitsu_Obj.Target_Text (Obj_Target));
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;
            elsif Target_Len > 0 then
               if Rujitsu_Obj.Parse_Target (Target_Arg (1 .. Target_Len)) /= Obj_Target then
                  Ada.Text_IO.Put_Line
                    ("Requested target " & Target_Arg (1 .. Target_Len)
                     & " does not match object target " & Rujitsu_Obj.Target_Text (Obj_Target));
                  Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                  return;
               end if;
            end if;

            if Obj_Img.Package_Count = 0 then
               Ada.Text_IO.Put_Line
                 (Link_Paths (O).Text (1 .. Link_Paths (O).Len)
                  & ": object contains no packages");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if Pkg_Count + Obj_Img.Package_Count > Max_Packages then
               Ada.Text_IO.Put_Line ("Too many packages after linking (maximum is " & Img (Max_Packages) & ")");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            for P in 0 .. Obj_Img.Package_Count - 1 loop
               declare
                  Match : Natural := Pkg_Count;
                  Merge_Body : Boolean := False;
               begin
                  for K in 0 .. Pkg_Count - 1 loop
                     if Spec_Matches (Sources (K), Obj_Img.Packages (P)) then
                        Match := K;
                        exit;
                     end if;
                  end loop;
                  if Match < Pkg_Count then
                     --  A dependency specification may be carried by several
                     --  objects for separate compilation. Merge it once and
                     --  fill in the defining body when a later object has it.
                     if Obj_Img.Packages (P).Has_Body
                       and then Sources (Match).Body_Src.Len = 0
                     then
                        Merge_Body := True;
                     elsif Obj_Img.Packages (P).Has_Body
                       and then not Body_Matches (Sources (Match), Obj_Img.Packages (P))
                     then
                        Match := Pkg_Count;
                     end if;
                     if Match < Pkg_Count then
                        if Merge_Body then
                           Sources (Match).Body_Src.Len :=
                             Natural (Obj_Img.Packages (P).Body_Src.Len);
                           for J in 1 .. Natural (Obj_Img.Packages (P).Body_Src.Len) loop
                              Sources (Match).Body_Src.Text (J) :=
                                Obj_Img.Packages (P).Body_Src.Text (J);
                           end loop;
                           Store_Unit_Path
                             (Obj_Img.Packages (P).Name, ".adb", Body_Paths (Match + 1));
                        end if;
                     end if;
                  end if;
                  if Match = Pkg_Count then
                     Copy_Obj_Sources (Obj_Img.Packages (P), Sources (Pkg_Count));
                     Store_Unit_Path
                       (Obj_Img.Packages (P).Name, ".ads", Spec_Paths (Pkg_Count + 1));
                     Store_Unit_Path
                       (Obj_Img.Packages (P).Name, ".adb", Body_Paths (Pkg_Count + 1));
                     Pkg_Count := Pkg_Count + 1;
                  end if;
               end;
            end loop;
         end;
      end loop;
      if not Profile_Given then
         Profile_Sel := Obj_Profile;
      end if;
      if Target_Len = 0 then
         declare
            T : constant String := Rujitsu_Obj.Target_Text (Obj_Target);
         begin
            Target_Len := T'Length;
            Target_Arg (1 .. Target_Len) := T;
         end;
      end if;
   else
      for K in Package_Index loop
         if K < Pkg_Count then
            if Spec_Paths (K + 1).Len > 0 then
               Read_File_Into
                 (Spec_Paths (K + 1).Text (1 .. Spec_Paths (K + 1).Len), Sources (K).Spec);
            end if;
            if Body_Paths (K + 1).Len > 0 then
               Read_File_Into
                 (Body_Paths (K + 1).Text (1 .. Body_Paths (K + 1).Len), Sources (K).Body_Src);
            end if;
         end if;
      end loop;
      if not Profile_Given and then Target_Len > 0 then
         Profile_Sel := Rujitsu_Obj.Default_Profile (Rujitsu_Obj.Parse_Target (Target_Arg (1 .. Target_Len)));
      end if;
   end if;

   Compile_Packages
     (Sources.all, Pkg_Count, M.all, C_Res,
      Allow_External => Emit_Path.Len > 0);

   if C_Res.Err /= Front_OK then
      Report_Compile_Error (C_Res, Pkg_Count, Spec_Paths, Body_Paths);
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   declare
      V_Res : constant Rujitsu_IR_Verify.Verify_Result :=
        Rujitsu_IR_Verify.Verify_Module (M.all);
   begin
      if not V_Res.OK or else not Rujitsu_IR_Verify.Is_Valid_Module (M.all) then
         Ada.Text_IO.Put_Line ("IR verification failed after lowering");
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
         return;
      end if;
   end;

   Insts_Before := Count_IR_Instructions (M.all);

   if Optimize then
      declare
         Opt_OK : Boolean;
      begin
         Rujitsu_IR_Opt.Optimize_Module (M.all, Opt_Stats, Opt_OK);
         if not Opt_OK then
            Ada.Text_IO.Put_Line ("IR optimization failed verification");
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
         declare
            V_Res : constant Rujitsu_IR_Verify.Verify_Result :=
              Rujitsu_IR_Verify.Verify_Module (M.all);
         begin
            if not V_Res.OK or else not Rujitsu_IR_Verify.Is_Valid_Module (M.all) then
               Ada.Text_IO.Put_Line ("IR verification failed after optimization");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
         end;
      end;
   end if;

   if Check_Mode then
      if Stats_Mode then
         Put_Stats
           ((if Target_Len = 0 then "none" else Target_Arg (1 .. Target_Len)),
            Profile_Sel, Pkg_Count, M.all, Optimize, Insts_Before,
            Opt_Stats.Insts_After, Has_Code => False, Text_Bytes => 0,
            Entry_Off => 0);
      end if;
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Success);
      return;
   end if;

   if Emit_Path.Len > 0 then
      declare
         St   : Rujitsu_Obj.Obj_Status;
      begin
         Obj_Img.all := (others => <>);
         Obj_Img.Profile := Profile_Sel;
         Obj_Img.IR_Func_Count := M.Func_Count;
         Obj_Img.IR_Global_Count := M.Global_Count;
         Obj_Img.IR_Init_Len := Natural (M.Init_Len);
         Obj_Img.IR_Valid := True;
         Obj_Img.Package_Count := Pkg_Count;
         for K in 0 .. Pkg_Count - 1 loop
            Obj_Img.Packages (K).Name := C_Res.Pkg_Names (K);
            Obj_Img.Packages (K).Spec.Len := Sources (K).Spec.Len;
            Obj_Img.Packages (K).Spec.Text := Sources (K).Spec.Text;
            Obj_Img.Packages (K).Has_Spec := Sources (K).Spec.Len > 0;
            Obj_Img.Packages (K).Body_Src.Len := Sources (K).Body_Src.Len;
            Obj_Img.Packages (K).Body_Src.Text := Sources (K).Body_Src.Text;
            Obj_Img.Packages (K).Has_Body := Sources (K).Body_Src.Len > 0;
         end loop;
         Obj_Img.Symbol_Count := M.Func_Count;
         for Fi in Func_Id loop
            if Fi < M.Func_Count then
               Obj_Img.Symbols (Fi).Name := C_Res.Func_Names (Fi);
               Obj_Img.Symbols (Fi).Index := Fi;
               Obj_Img.Symbols (Fi).Is_Defined := True;
               if Fi = 0 then
                  Obj_Img.Entry_Name := C_Res.Func_Names (Fi);
                  Obj_Img.Has_Entry := True;
               end if;
            end if;
         end loop;
         Rujitsu_Obj.Encode (Obj_Img.all, Obj_Buf.all, St);
         if St /= Obj_OK then
            Ada.Text_IO.Put_Line ("Object encoding failed: " & St'Image);
            Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
            return;
         end if;
         Write_Object_File (Emit_Path.Text (1 .. Emit_Path.Len), Obj_Buf);
         Ada.Text_IO.Put_Line ("OBJECT " & Emit_Path.Text (1 .. Emit_Path.Len));
         Ada.Text_IO.Put_Line ("PROFILE " & Rujitsu_Obj.Profile_Text (Profile_Sel));
         for Fi in Func_Id loop
            if Fi < M.Func_Count then
               Ada.Text_IO.Put_Line ("SYMBOL " & C_Res.Func_Names (Fi).Text (1 .. C_Res.Func_Names (Fi).Len));
            end if;
         end loop;
         if Stats_Mode then
            Put_Stats
              ((if Target_Len = 0 then "none" else Target_Arg (1 .. Target_Len)),
               Profile_Sel, Pkg_Count, M.all, Optimize, Insts_Before,
               Opt_Stats.Insts_After, Has_Code => False, Text_Bytes => 0,
               Entry_Off => 0);
         end if;
         return;
      end;
   end if;

   Check_Entry (C_Res.Func_Names, M.Func_Count, Entry_Path, Entry_OK);
   if not Entry_OK then
      Ada.Text_IO.Put_Line
        ("Entry point not found or ambiguous: " & Entry_Path.Text (1 .. Entry_Path.Len));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   declare
      Needs_Image : Boolean := Image_Mode or else Data_Base_Given;
      Has_Assigned : Boolean := False;
      Data_Next : Long_Long_Integer := Long_Long_Integer (Data_Base);
      Data_Low  : Long_Long_Integer := Long_Long_Integer (Data_Base);
      Data_High : Long_Long_Integer := Long_Long_Integer (Data_Base);
   begin
      for G in Global_Id loop
         if G < M.Global_Count and then not M.Globals (G).Is_Volatile then
            Needs_Image := True;
         end if;
      end loop;

      if Needs_Image then
         for G in Global_Id loop
            if G < M.Global_Count
              and then not M.Globals (G).Is_Volatile
              and then M.Globals (G).Addr = 0
            then
               declare
                  Align_V : constant Long_Long_Integer :=
                    Long_Long_Integer (M.Globals (G).Align_Bytes);
                  Size_V  : constant Long_Long_Integer :=
                    Long_Long_Integer (M.Globals (G).Size_Bytes);
                  Aligned : Long_Long_Integer;
               begin
                  Aligned := ((Data_Next + Align_V - 1) / Align_V) * Align_V;
                  if Aligned > Long_Long_Integer (U32'Last) - (Size_V - 1) then
                     Ada.Text_IO.Put_Line ("Data section exceeds the 32-bit address space");
                     Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
                     return;
                  end if;
                  if not Has_Assigned then
                     Data_Low := Aligned;
                     Has_Assigned := True;
                  end if;
                  M.Globals (G).Addr := U32 (Aligned);
                  Data_Next := Aligned + Size_V;
                  Data_High := Data_Next;
               end;
            end if;
         end loop;
      end if;

      if Target_Arg (1 .. Target_Len) = "tx19a" then
         declare
            Offs : TX_CG.Func_Offset_Array;
            St   : TX_CG.Codegen_Status;
            Layout : Rujitsu_Image.Image_Layout;
            Map_Offs : Offset_View := (others => 0);
            Code_Size : Natural;
            Init_Addr : U32 := 0;
            Init_Len : Natural := 0;
         begin
            if Needs_Image then
               TX_CG.Compile_Image (M.all, Base_Addr, Code, Offs, Layout, St);
            else
               TX_CG.Compile_Module (M.all, Base_Addr, Code, Offs, St);
            end if;
            if St /= TX_CG.Codegen_OK then
               Ada.Text_IO.Put_Line ("TX19A codegen error: " & St'Image);
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if Needs_Image and then Has_Assigned
              and then Data_Low < Long_Long_Integer (Base_Addr) + Long_Long_Integer (Code.Len)
              and then Long_Long_Integer (Base_Addr) < Data_High
            then
               Ada.Text_IO.Put_Line ("Data section overlaps the code/load image");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            Write_Binary (Out_Path.Text (1 .. Out_Path.Len), Code);
            for Fi in Func_Id loop
               if Fi < M.Func_Count then
                  Put_Symbol_Line
                    (C_Res.Func_Names (Fi), Pkg_Count = 1,
                     Base_Addr + U32 (Offs (Fi)));
                  Map_Offs (Fi) := Offs (Fi);
               end if;
            end loop;
            if Needs_Image then
               Code_Size := Layout.Code_Size;
               Init_Addr := Layout.Init_ROM_Addr;
               Init_Len  := Natural (Layout.Init_Len);
               Ada.Text_IO.Put_Line ("STARTUP " & Hex_U32 (Base_Addr));
               Ada.Text_IO.Put_Line
                 ("ENTRY " & Hex_U32 (Base_Addr + U32 (Layout.Entry_Offset)));
               Ada.Text_IO.Put_Line
                 ("INIT_ROM " & Hex_U32 (Layout.Init_ROM_Addr) & " "
                  & Hex_U32 (U32 (Layout.Init_Len)));
            else
               Code_Size := Code.Len;
               for Fi in Func_Id loop
                  if Fi < M.Func_Count then
                     Map_Offs (Fi) := Offs (Fi);
                  end if;
               end loop;
            end if;
            if Map_Path.Len > 0 then
               Write_Map
                 (Map_Path.Text (1 .. Map_Path.Len), Profile_Sel, Base_Addr,
                  Code_Size, Init_Addr, Init_Len, Data_Base, M.all, C_Res, Map_Offs);
            end if;
            if Stats_Mode then
               Put_Stats
                 (Target_Arg (1 .. Target_Len), Profile_Sel, Pkg_Count, M.all,
                  Optimize, Insts_Before, Opt_Stats.Insts_After,
                  Has_Code => True, Text_Bytes => Code_Size,
                  Entry_Off => (if Needs_Image then Layout.Entry_Offset else 0));
            end if;
         end;
      elsif Target_Arg (1 .. Target_Len) = "fr80" then
         declare
            Offs : FR_CG.Func_Offset_Array;
            St   : FR_CG.Codegen_Status;
            Layout : Rujitsu_Image.Image_Layout;
            Map_Offs : Offset_View := (others => 0);
            Code_Size : Natural;
            Init_Addr : U32 := 0;
            Init_Len : Natural := 0;
         begin
            if Needs_Image then
               FR_CG.Compile_Image (M.all, Base_Addr, Code, Offs, Layout, St);
            else
               FR_CG.Compile_Module (M.all, Base_Addr, Code, Offs, St);
            end if;
            if St /= FR_CG.Codegen_OK then
               Ada.Text_IO.Put_Line ("FR80 codegen error: " & St'Image);
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            if Needs_Image and then Has_Assigned
              and then Data_Low < Long_Long_Integer (Base_Addr) + Long_Long_Integer (Code.Len)
              and then Long_Long_Integer (Base_Addr) < Data_High
            then
               Ada.Text_IO.Put_Line ("Data section overlaps the code/load image");
               Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
               return;
            end if;
            Write_Binary (Out_Path.Text (1 .. Out_Path.Len), Code);
            for Fi in Func_Id loop
               if Fi < M.Func_Count then
                  Put_Symbol_Line
                    (C_Res.Func_Names (Fi), Pkg_Count = 1,
                     Base_Addr + U32 (Offs (Fi)));
               end if;
            end loop;
            if Needs_Image then
               Code_Size := Layout.Code_Size;
               Init_Addr := Layout.Init_ROM_Addr;
               Init_Len  := Natural (Layout.Init_Len);
               Ada.Text_IO.Put_Line ("STARTUP " & Hex_U32 (Base_Addr));
               Ada.Text_IO.Put_Line
                 ("ENTRY " & Hex_U32 (Base_Addr + U32 (Layout.Entry_Offset)));
               Ada.Text_IO.Put_Line
                 ("INIT_ROM " & Hex_U32 (Layout.Init_ROM_Addr) & " "
                  & Hex_U32 (U32 (Layout.Init_Len)));
            else
               Code_Size := Code.Len;
            end if;
            for Fi in Func_Id loop
               if Fi < M.Func_Count then
                  Map_Offs (Fi) := Offs (Fi);
               end if;
            end loop;
            if Map_Path.Len > 0 then
               Write_Map
                 (Map_Path.Text (1 .. Map_Path.Len), Profile_Sel, Base_Addr,
                  Code_Size, Init_Addr, Init_Len, Data_Base, M.all, C_Res, Map_Offs);
            end if;
            if Stats_Mode then
               Put_Stats
                 (Target_Arg (1 .. Target_Len), Profile_Sel, Pkg_Count, M.all,
                  Optimize, Insts_Before, Opt_Stats.Insts_After,
                  Has_Code => True, Text_Bytes => Code_Size,
                  Entry_Off => (if Needs_Image then Layout.Entry_Offset else 0));
            end if;
         end;
      else
         Ada.Text_IO.Put_Line ("Unsupported target (expected tx19a or fr80): " & Target_Arg (1 .. Target_Len));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      end if;
   end;
   end Run_Main;

   --  Run the driver on a dedicated 32 MiB stack so full-capacity (64 KiB
   --  globals, 24 packages, 64 functions) SPARK-verified fixed-size IR and
   --  token-stream frames work portably across macOS, Linux and Windows.
   task Worker with Storage_Size => 32 * 1024 * 1024;

   task body Worker is
   begin
      Run_Main;
   exception
      when E : others =>
         Ada.Text_IO.Put_Line
           (Ada.Text_IO.Standard_Error,
            "rjt internal error: " & Ada.Exceptions.Exception_Information (E));
         Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end Worker;
begin
   null;
end Rujitsu_CLI;
