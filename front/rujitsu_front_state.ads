with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_Front_Lex; use Rujitsu_Front_Lex;

--  SPARK Silver+ symbol tables, parser cursor, and D800-IR emission helpers
--  for the Mini-SPARK v0 frontend (read-only Token_Stream kept separate from
--  mutable Parser_State for clean dataflow and fast GNATprove analysis).
package Rujitsu_Front_State with SPARK_Mode is

   Max_Types       : constant := 64;
   Max_Consts      : constant := 128;
   Max_Locals      : constant := 64;
   Max_Loop_Depth  : constant := 8;
   Max_Parse_Depth : constant := 96;

   Max_Packages  : constant := 24;
   Max_Context   : constant := 24;

   subtype Depth_T   is Natural range 0 .. Max_Parse_Depth;
   subtype Type_Idx  is Natural range 0 .. Max_Types - 1;
   subtype Const_Idx is Natural range 0 .. Max_Consts - 1;
   subtype Local_Idx is Natural range 0 .. Max_Locals - 1;
   subtype Loop_Idx  is Natural range 0 .. Max_Loop_Depth - 1;
   subtype Package_Idx is Natural range 0 .. Max_Packages - 1;
   subtype Package_Count_T is Natural range 0 .. Max_Packages;
   subtype Context_Idx is Natural range 0 .. Max_Context - 1;
   subtype Context_Count_T is Natural range 0 .. Max_Context;

   type Front_Error is
     (Front_OK,
      Front_Lex_Error,
      Front_Syntax_Error,
      Front_Forbidden_Construct,
      Front_Type_Error,
      Front_Undefined_Symbol,
      Front_Duplicate_Symbol,
      Front_Limit_Exceeded,
      Front_Recursion_Detected,
      Front_IR_Verify_Failed);

   subtype Array_Length is U32 range 0 .. Max_Global_Bytes;

   function Storage_Width (Kind : IR_Type) return Mem_Width is
     (case Kind is
         when Ty_U8 | Ty_Bool => Width_8,
         when Ty_U16 => Width_16,
         when others => Width_32);

   function Storage_Bytes (Kind : IR_Type) return U32 is
     (case Storage_Width (Kind) is
         when Width_8  => 1,
         when Width_16 => 2,
         when Width_32 => 4);

   Max_Record_Fields : constant := 16;
   subtype Field_Index is Natural range 0 .. Max_Record_Fields - 1;

   type Record_Field is record
      Name       : Ident_Name := Empty_Ident;
      Kind       : IR_Type    := Ty_U32;
      Offset     : U32        := 0;
      --  Declared size in bits of the field type (0 = natural storage).
      Size_Bits  : U32        := 0;
      --  Bit_Width = 0 marks a plain storage-unit field. Representation
      --  clauses set Bit_Offset/Bit_Width and select the shift/mask path.
      Bit_Offset : U32        := 0;
      Bit_Width  : U32        := 0;
   end record;

   type Record_Fields is array (Field_Index) of Record_Field;

   type Record_Layout is record
      Count     : Natural range 0 .. Max_Record_Fields := 0;
      Size      : U32 := 0;
      Alignment : U32 := 1;
      --  Size_Bits is zero until a representation clause fixes the backing
      --  word. Has_Rep then selects bit-field access for every field.
      Size_Bits : U32 := 0;
      Has_Rep   : Boolean := False;
      Fields    : Record_Fields := (others => <>);
   end record;

   type Type_Entry is record
      Name      : Ident_Name    := Empty_Ident;
      Kind      : IR_Type       := Ty_U32;
      Elements  : Array_Length  := 0;
      --  Declared Size in bits for modular field types such as U1/U3/U4.
      --  Zero means the natural storage width of Kind.
      Size_Bits : U32           := 0;
      Layout    : Record_Layout := (others => <>);
   end record;

   Word_Modulus : constant := 2 ** 32;
   subtype Universal_Int is Long_Long_Integer range -Word_Modulus .. Word_Modulus;

   function Fits_Integer_Type (Val : Universal_Int; Kind : IR_Type) return Boolean is
     (case Kind is
         when Ty_I32 => Val in -2 ** 31 .. 2 ** 31 - 1,
         when Ty_U8 => Val in 0 .. 255,
         when Ty_U16 => Val in 0 .. 65_535,
         when Ty_U32 | Ty_Addr32 => Val in 0 .. Word_Modulus - 1,
         when Ty_Bool => False);

   type Const_Entry is record
      Name         : Ident_Name := Empty_Ident;
      Kind         : IR_Type    := Ty_U32;
      Is_Universal : Boolean    := False;
      Val          : Universal_Int := 0;
   end record;

   type Param_Mode is (Param_In, Param_In_Out, Param_Out);
   type Param_Mode_Array is array (Param_Index) of Param_Mode;

   type Global_Sym is record
      Name        : Ident_Name := Empty_Ident;
      Kind        : IR_Type    := Ty_U32;
      Global_Idx  : Global_Id  := 0;
      Is_Volatile : Boolean    := False;
      Is_Array    : Boolean    := False;
      Elements    : Array_Length := 0;
      Is_Record   : Boolean    := False;
      Record_Type : Type_Idx   := 0;
      Is_Const    : Boolean    := False;
   end record;

   type Local_Entry is record
      Name     : Ident_Name := Empty_Ident;
      Kind     : IR_Type    := Ty_U32;
      VReg     : VReg_Id    := 0;
      Is_Const : Boolean    := False;
      Is_Array : Boolean    := False;
      Is_Record : Boolean   := False;
      Record_Type : Type_Idx := 0;
      Slot     : Slot_Id    := 0;
      --  out / in out parameters hold a Ty_Addr32 pointer in VReg; reads and
      --  writes go through Target_Kind with that pointer's width.
      Is_Param     : Boolean := False;
      Is_Out_Param : Boolean := False;
      Target_Kind  : IR_Type := Ty_U32;
   end record;

   type Param_Name_Array is array (Param_Index) of Ident_Name;

   type Func_Sym is record
      Name        : Ident_Name       := Empty_Ident;
      Defined     : Boolean          := False;
      Decl_Line   : Positive         := 1;
      Param_Names : Param_Name_Array := (others => Empty_Ident);
      Type_Names  : Param_Name_Array := (others => Empty_Ident);
      Return_Name : Ident_Name       := Empty_Ident;
      Param_Count : Param_Count_T    := 0;
      Param_Types : Param_Type_Array := (others => Ty_U32);
      Param_Modes : Param_Mode_Array := (others => Param_In);
      Param_Target_Types : Param_Type_Array := (others => Ty_U32);
      Has_Return  : Boolean          := False;
      Return_Type : IR_Type          := Ty_U32;
   end record;

   type Type_Table   is array (Type_Idx) of Type_Entry;
   type Const_Table  is array (Const_Idx) of Const_Entry;
   type Global_Table is array (Global_Id) of Global_Sym;
   type Local_Table  is array (Local_Idx) of Local_Entry;
   type Func_Table   is array (Func_Id) of Func_Sym;
   type Ghost_Subprogram_Table is array (Func_Id) of Ident_Name;
   type Loop_Stack   is array (Loop_Idx) of Block_Id;

   type Aspect_Info is record
      Is_Ghost    : Boolean := False;
      Is_Volatile : Boolean := False;
      Is_Imported : Boolean := False;
      Has_Size    : Boolean := False;
      Size_Bits   : U32     := 0;
      Has_Address : Boolean := False;
      Addr        : U32     := 0;
   end record;

   type Expr_Val is record
      Reg          : VReg_Id := 0;
      Kind         : IR_Type := Ty_U32;
      Is_Universal : Boolean := False;
      Const_Val    : Universal_Int := 0;
      --  A negative named number or a signed-only expression cannot participate
      --  in an implicit modular operation. Word_Modulus is outside every target type.
      Max_Modular_Operand : Universal_Int range 0 .. Word_Modulus := Word_Modulus;
   end record;

   function Universal_Value (Val : Universal_Int) return Expr_Val is
     ((Is_Universal => True, Const_Val => Val,
       Max_Modular_Operand => (if Val >= 0 then Val else Word_Modulus), others => <>));

   function Can_Materialize
     (Val : Expr_Val; Kind : IR_Type; Implicit_Context : Boolean) return Boolean;

   function Integer_Immediate (Val : Universal_Int; Kind : IR_Type) return U32;

   --  A package namespace becomes visible after its specification (or a
   --  body-only unit) has been pre-registered for the current compilation.
   type Package_Status is (Pkg_Reserved, Pkg_Spec_Parsed, Pkg_Body_Parsed);

   type Package_Entry is record
      Name   : Ident_Name     := Empty_Ident;
      Status : Package_Status := Pkg_Reserved;
   end record;

   type Package_Table is array (Package_Idx) of Package_Entry;
   type Context_Table is array (Context_Idx) of Ident_Name;

   type Parser_State is record
      Pos          : Token_Index                     := 0;
      Err          : Front_Error                     := Front_OK;
      Err_Line     : Positive                        := 1;
      Err_Col      : Positive                        := 1;
      Expected_Name : Ident_Name                     := Empty_Ident;
      Current_Pkg  : Ident_Name                      := Empty_Ident;
      Pkg_Count    : Package_Count_T                 := 0;
      Packages     : Package_Table                   := (others => <>);
      With_Count   : Context_Count_T                 := 0;
      Withs        : Context_Table                   := (others => Empty_Ident);
      Use_Count    : Context_Count_T                 := 0;
      Uses         : Context_Table                   := (others => Empty_Ident);
      Type_Count   : Natural range 0 .. Max_Types    := 0;
      Types        : Type_Table                      := (others => <>);
      Const_Count  : Natural range 0 .. Max_Consts   := 0;
      Consts       : Const_Table                     := (others => <>);
      Global_Count : Global_Count_T                  := 0;
      Globals      : Global_Table                    := (others => <>);
      Func_Count   : Func_Count_T                    := 0;
      Funcs        : Func_Table                      := (others => <>);
      Ghost_Count  : Func_Count_T                    := 0;
      Ghost_Subs   : Ghost_Subprogram_Table          := (others => Empty_Ident);
      In_Func      : Boolean                         := False;
      Cur_Func     : Func_Id                         := 0;
      Cur_BB       : Block_Id                        := 0;
      Cur_Closed   : Boolean                         := False;
      Local_Count  : Natural range 0 .. Max_Locals   := 0;
      Locals       : Local_Table                     := (others => <>);
      Loop_Depth   : Natural range 0 .. Max_Loop_Depth := 0;
      Loop_Exits   : Loop_Stack                      := (others => 0);
   end record;

   function Cur_Tok (Stream : Token_Stream; S : Parser_State) return Token is
     (if Stream.Count > 0 and then S.Pos < Stream.Count
      then Stream.Tokens (S.Pos)
      else (Kind => Tok_EOF, Ident => Empty_Ident, Int_Val => 0, Line => 1, Column => 1));

   function Peek_Tok (Stream : Token_Stream; S : Parser_State; Delta_P : Positive := 1) return Token is
     (if Stream.Count > 0
        and then Delta_P <= Max_Tokens
        and then S.Pos + Delta_P < Stream.Count
      then Stream.Tokens (S.Pos + Delta_P)
      else (Kind => Tok_EOF, Ident => Empty_Ident, Int_Val => 0, Line => 1, Column => 1));

   procedure Fail (Stream : Token_Stream; S : in out Parser_State; E : Front_Error)
   with
     Global => null,
     Pre    => E /= Front_OK,
     Post   => S.Err /= Front_OK and then S.Pos = S.Pos'Old;

   procedure Advance (Stream : Token_Stream; S : in out Parser_State)
   with
     Global => null,
     Post   =>
       (if Stream.Count > 0 and then S.Pos'Old + 1 < Stream.Count
        then S.Pos = S.Pos'Old + 1
        else S.Pos = S.Pos'Old);

   procedure Expect (Stream : Token_Stream; S : in out Parser_State; K : Token_Kind)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Qualified_Name
     (Stream : Token_Stream; S : in out Parser_State; Name : out Ident_Name)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   function Has_Dot (Name : Ident_Name) return Boolean
   with Global => null;

   function Prefix_Ident (Prefix, Name : Ident_Name) return Ident_Name
   with Global => null;

   procedure Qualify_Decl
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name;
      Qualified : out Ident_Name)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Reset_Context (S : in out Parser_State)
   with
     Global => null,
     Post   => S.Pos = S.Pos'Old and then S.With_Count = 0 and then S.Use_Count = 0;

   procedure Add_Package (S : in out Parser_State; Name : Ident_Name; Added : out Boolean)
   with
     Global => null,
     Post   =>
       S.Pos = S.Pos'Old
       and then S.Pkg_Count = S.Pkg_Count'Old + (if Added then 1 else 0);

   procedure Find_Package
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Index : out Package_Idx)
   with Global => null;

   function Is_Builtin_Package (Name : Ident_Name) return Boolean
   with Global => null;

   function Is_Known_Package (S : Parser_State; Name : Ident_Name) return Boolean
   with Global => null;

   function Has_With (S : Parser_State; Name : Ident_Name) return Boolean
   with Global => null;

   function Has_Use (S : Parser_State; Name : Ident_Name) return Boolean
   with Global => null;

   procedure Context_With (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Context_Use (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Begin_Package_Unit
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name; Is_Body : Boolean)
   with
     Global => null,
     Post   => S.Pos = S.Pos'Old;

   procedure Add_Type
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name; Kind : IR_Type;
      Elements : Array_Length := 0; Layout : Record_Layout := (others => <>);
      Size_Bits : U32 := 0)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Lookup_Type
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Elements : out Array_Length; Type_Index : out Type_Idx)
   with Global => null;

   procedure Lookup_Type
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Elements : out Array_Length; Type_Index : out Type_Idx; Canonical : out Ident_Name)
   with Global => null;

   procedure Lookup_Type_Canonical
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Canonical : out Ident_Name)
   with Global => null;

   procedure Lookup_Record_Field
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Local : out Local_Entry;
      Field : out Record_Field)
   with Global => null;

   procedure Lookup_Global_Record_Field
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Global_Sym;
      Field : out Record_Field)
   with Global => null;

   procedure Lookup_Type (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type)
   with Global => null;

   procedure Add_Const
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name; Kind : IR_Type; Is_Universal : Boolean; Val : Universal_Int)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Lookup_Const (S : Parser_State; Name : Ident_Name; Found : out Boolean; Entry_C : out Const_Entry)
   with Global => null;

   procedure Lookup_Global (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Global_Sym)
   with Global => null;

   procedure Lookup_Local (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Local_Entry)
   with Global => null;

   procedure Lookup_Func (S : Parser_State; Name : Ident_Name; Found : out Boolean; Id : out Func_Id)
   with Global => null;

   procedure Seed_Builtin_Types (Stream : Token_Stream; S : in out Parser_State)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Alloc_VReg
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Kind : IR_Type; Reg : out VReg_Id)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Alloc_Block
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; BB : out Block_Id)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Emit_IR
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Inst : Instruction)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Close_BB
     (S : in out Parser_State; Module : in out IR_Module; Term : Terminator)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Switch_BB (S : in out Parser_State; BB : Block_Id)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Parse_Const_Int
     (Stream : Token_Stream; S : in out Parser_State; Val : out Universal_Int)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Static_Integer
     (Stream : Token_Stream; S : in out Parser_State; Val : out Expr_Val)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Skip_Aspect_Expr
     (Stream : Token_Stream; S : in out Parser_State; Stop_At_With : Boolean := False)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Aspects (Stream : Token_Stream; S : in out Parser_State; Info : out Aspect_Info)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Pragma (Stream : Token_Stream; S : in out Parser_State)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Coerce_To_Type
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Val : in out Expr_Val; Target_T : IR_Type)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Widen_To_ALU
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Src : VReg_Id; Kind : IR_Type; Dst : out VReg_Id)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Narrow_From_ALU
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Src : VReg_Id; Kind : IR_Type; Dst : out VReg_Id)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Emit_Explicit_Cast
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Val : Expr_Val; Dst_T : IR_Type; Res : out Expr_Val)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Emit_Binary_ALU
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Tok_Op : Token_Kind; L_In, R_In : Expr_Val; Res : out Expr_Val)
   with Global => null, Post => S.Pos = S.Pos'Old;

   procedure Parse_Type_Decl (Stream : Token_Stream; S : in out Parser_State)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Rep_Clause (Stream : Token_Stream; S : in out Parser_State)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Subtype_Decl (Stream : Token_Stream; S : in out Parser_State)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Skip_Ghost_Body (Stream : Token_Stream; S : in out Parser_State)
   with Global => null, Post => S.Pos >= S.Pos'Old;

   procedure Parse_Package_Obj_Decl (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module)
   with Global => null, Post => S.Pos >= S.Pos'Old;

end Rujitsu_Front_State;
