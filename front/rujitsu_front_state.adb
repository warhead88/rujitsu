package body Rujitsu_Front_State with SPARK_Mode is

   procedure Fail (Stream : Token_Stream; S : in out Parser_State; E : Front_Error) is
   begin
      if S.Err = Front_OK then
         S.Err      := E;
         S.Err_Line := Cur_Tok (Stream, S).Line;
         S.Err_Col  := Cur_Tok (Stream, S).Column;
      end if;
   end Fail;

   procedure Advance (Stream : Token_Stream; S : in out Parser_State) is
   begin
      if Stream.Count > 0 and then S.Pos + 1 < Stream.Count then
         S.Pos := S.Pos + 1;
      end if;
   end Advance;

   procedure Expect (Stream : Token_Stream; S : in out Parser_State; K : Token_Kind) is
   begin
      if S.Err /= Front_OK then
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Tok_Forbidden then
         Fail (Stream, S, Front_Forbidden_Construct);
      elsif Cur_Tok (Stream, S).Kind = K then
         Advance (Stream, S);
      else
         Fail (Stream, S, Front_Syntax_Error);
      end if;
   end Expect;

   function Has_Dot (Name : Ident_Name) return Boolean is
   begin
      for I in 1 .. Name.Len loop
         if Name.Text (I) = '.' then
            return True;
         end if;
      end loop;
      return False;
   end Has_Dot;

   function Prefix_Ident (Prefix, Name : Ident_Name) return Ident_Name is
      Result : Ident_Name := Empty_Ident;
      Last   : constant Natural := Prefix.Len + 1 + Name.Len;
   begin
      if Prefix.Len = 0 or else Name.Len = 0 or else Last > Max_Ident_Len then
         return Empty_Ident;
      end if;
      Result.Text (1 .. Prefix.Len) := Prefix.Text (1 .. Prefix.Len);
      Result.Text (Prefix.Len + 1) := '.';
      Result.Text (Prefix.Len + 2 .. Last) := Name.Text (1 .. Name.Len);
      Result.Len := Last;
      return Result;
   end Prefix_Ident;

   procedure Qualify_Decl
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name;
      Qualified : out Ident_Name)
   is
      Candidate : Ident_Name;
   begin
      Qualified := Name;
      if S.Current_Pkg.Len = 0 or else Has_Dot (Name) then
         return;
      end if;
      Candidate := Prefix_Ident (S.Current_Pkg, Name);
      if Candidate.Len = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      Qualified := Candidate;
   end Qualify_Decl;

   procedure Reset_Context (S : in out Parser_State) is
   begin
      S.Current_Pkg := Empty_Ident;
      S.With_Count  := 0;
      S.Use_Count   := 0;
   end Reset_Context;

   procedure Add_Package (S : in out Parser_State; Name : Ident_Name; Added : out Boolean) is
   begin
      Added := False;
      if S.Pkg_Count = Max_Packages then
         return;
      end if;
      for I in Package_Idx loop
         if I < S.Pkg_Count and then Same_Ident (S.Packages (I).Name, Name) then
            return;
         end if;
      end loop;
      S.Packages (S.Pkg_Count) := (Name => Name, Status => Pkg_Reserved);
      S.Pkg_Count := S.Pkg_Count + 1;
      Added := True;
   end Add_Package;

   procedure Find_Package
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Index : out Package_Idx)
   is
   begin
      Found := False;
      Index := 0;
      for I in Package_Idx loop
         if I < S.Pkg_Count and then Same_Ident (S.Packages (I).Name, Name) then
            Found := True;
            Index := I;
            return;
         end if;
      end loop;
   end Find_Package;

   function Is_Builtin_Package (Name : Ident_Name) return Boolean is
     (Same_Ident (Name, Make_Ident ("INTERFACES"))
      or else Same_Ident (Name, Make_Ident ("SYSTEM"))
      or else Same_Ident (Name, Make_Ident ("RUJITSU_MEM")));

   function Is_Known_Package (S : Parser_State; Name : Ident_Name) return Boolean is
   begin
      for I in Package_Idx loop
         if I < S.Pkg_Count and then Same_Ident (S.Packages (I).Name, Name) then
            return True;
         end if;
      end loop;
      return Is_Builtin_Package (Name);
   end Is_Known_Package;

   function Has_With (S : Parser_State; Name : Ident_Name) return Boolean is
   begin
      for I in Context_Idx loop
         if I < S.With_Count and then Same_Ident (S.Withs (I), Name) then
            return True;
         end if;
      end loop;
      return False;
   end Has_With;

   function Has_Use (S : Parser_State; Name : Ident_Name) return Boolean is
   begin
      for I in Context_Idx loop
         if I < S.Use_Count and then Same_Ident (S.Uses (I), Name) then
            return True;
         end if;
      end loop;
      return False;
   end Has_Use;

   procedure Context_With (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name) is
   begin
      if not Is_Known_Package (S, Name) then
         Fail (Stream, S, Front_Undefined_Symbol);
         return;
      end if;
      if Has_With (S, Name) then
         return;
      end if;
      if S.With_Count = Max_Context then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      S.Withs (S.With_Count) := Name;
      S.With_Count := S.With_Count + 1;
   end Context_With;

   procedure Context_Use (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name) is
   begin
      if not Has_With (S, Name) then
         Fail (Stream, S, Front_Undefined_Symbol);
         return;
      end if;
      for I in Context_Idx loop
         if I < S.Use_Count and then Same_Ident (S.Uses (I), Name) then
            return;
         end if;
      end loop;
      if S.Use_Count = Max_Context then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      S.Uses (S.Use_Count) := Name;
      S.Use_Count := S.Use_Count + 1;
   end Context_Use;

   procedure Begin_Package_Unit
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name; Is_Body : Boolean)
   is
      Found : Boolean;
      Index : Package_Idx;
   begin
      S.Current_Pkg := Name;
      if S.Expected_Name.Len > 0 and then not Same_Ident (Name, S.Expected_Name) then
         Fail (Stream, S, Front_Syntax_Error);
         return;
      end if;
      Find_Package (S, Name, Found, Index);
      if not Found then
         Fail (Stream, S, Front_Undefined_Symbol);
         return;
      end if;
      if Is_Body then
         if S.Packages (Index).Status = Pkg_Body_Parsed then
            Fail (Stream, S, Front_Duplicate_Symbol);
            return;
         end if;
         S.Packages (Index).Status := Pkg_Body_Parsed;
      else
         if S.Packages (Index).Status /= Pkg_Reserved then
            Fail (Stream, S, Front_Duplicate_Symbol);
            return;
         end if;
         S.Packages (Index).Status := Pkg_Spec_Parsed;
      end if;
   end Begin_Package_Unit;

   procedure Parse_Qualified_Name
     (Stream : Token_Stream; S : in out Parser_State; Name : out Ident_Name)
   is
   begin
      Name := Empty_Ident;
      if S.Err /= Front_OK then
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Tok_Forbidden then
         Fail (Stream, S, Front_Forbidden_Construct);
         return;
      end if;
      if Cur_Tok (Stream, S).Kind /= Tok_Ident then
         Fail (Stream, S, Front_Syntax_Error);
         return;
      end if;
      Name := Cur_Tok (Stream, S).Ident;
      Advance (Stream, S);
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind = Tok_Dot
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         Advance (Stream, S);
         if Cur_Tok (Stream, S).Kind = Tok_Forbidden then
            Fail (Stream, S, Front_Forbidden_Construct);
            return;
         end if;
         if Cur_Tok (Stream, S).Kind /= Tok_Ident then
            Fail (Stream, S, Front_Syntax_Error);
            return;
         end if;
         declare
            Suffix : constant Ident_Name := Cur_Tok (Stream, S).Ident;
            Last   : constant Natural := Name.Len + 1 + Suffix.Len;
         begin
            if Last > Max_Ident_Len then
               Fail (Stream, S, Front_Limit_Exceeded);
               return;
            end if;
            Name.Text (Name.Len + 1) := '.';
            Name.Text (Name.Len + 2 .. Last) := Suffix.Text (1 .. Suffix.Len);
            Name.Len := Last;
         end;
         Advance (Stream, S);
      end loop;
   end Parse_Qualified_Name;

   procedure Add_Type
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name; Kind : IR_Type;
      Elements : Array_Length := 0; Layout : Record_Layout := (others => <>);
      Size_Bits : U32 := 0)
   is
   begin
      if S.Type_Count = Max_Types then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      S.Types (S.Type_Count) :=
        (Name => Name, Kind => Kind, Elements => Elements,
         Size_Bits => Size_Bits, Layout => Layout);
      S.Type_Count := S.Type_Count + 1;
   end Add_Type;

   function Prefix_Of (Name : Ident_Name) return Ident_Name is
      Result : Ident_Name := Empty_Ident;
   begin
      for I in 1 .. Name.Len loop
         if Name.Text (I) = '.' then
            if I > 1 then
               Result.Len := I - 1;
               Result.Text (1 .. I - 1) := Name.Text (1 .. I - 1);
            end if;
            return Result;
         end if;
      end loop;
      return Empty_Ident;
   end Prefix_Of;

   function Qualified_Prefix_Visible (S : Parser_State; Name : Ident_Name) return Boolean is
      Prefix : constant Ident_Name := Prefix_Of (Name);
   begin
      if Prefix.Len = 0 then
         return False;
      end if;
      return Same_Ident (Prefix, S.Current_Pkg)
        or else Has_With (S, Prefix)
        or else Is_Builtin_Package (Prefix);
   end Qualified_Prefix_Visible;

   procedure Search_Type_Exact
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Elements : out Array_Length; Type_Index : out Type_Idx; Canonical : out Ident_Name)
   is
   begin
      Found := False;
      Kind := Ty_U32;
      Elements := 0;
      Type_Index := 0;
      Canonical := Empty_Ident;
      for I in reverse Type_Idx loop
         if I < S.Type_Count and then Same_Ident (S.Types (I).Name, Name) then
            Found := True;
            Kind  := S.Types (I).Kind;
            Elements := S.Types (I).Elements;
            Type_Index := I;
            Canonical := S.Types (I).Name;
            return;
         end if;
      end loop;
   end Search_Type_Exact;

   procedure Lookup_Type
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Elements : out Array_Length; Type_Index : out Type_Idx; Canonical : out Ident_Name)
   is
      Candidate : Ident_Name;
   begin
      Kind := Ty_U32;
      Elements := 0;
      Type_Index := 0;
      Canonical := Name;
      Found := True;
      if Same_Ident (Name, Make_Ident ("INTERFACES.UNSIGNED_8")) then
         Kind := Ty_U8;
         return;
      elsif Same_Ident (Name, Make_Ident ("INTERFACES.UNSIGNED_16")) then
         Kind := Ty_U16;
         return;
      elsif Same_Ident (Name, Make_Ident ("INTERFACES.UNSIGNED_32")) then
         Kind := Ty_U32;
         return;
      elsif Same_Ident (Name, Make_Ident ("INTERFACES.INTEGER_32")) then
         Kind := Ty_I32;
         return;
      end if;

      if Has_Dot (Name) then
         Found := False;
         if Qualified_Prefix_Visible (S, Name) then
            Search_Type_Exact (S, Name, Found, Kind, Elements, Type_Index, Canonical);
         end if;
         return;
      end if;

      if S.Current_Pkg.Len > 0 then
         Candidate := Prefix_Ident (S.Current_Pkg, Name);
         if Candidate.Len > 0 then
            Search_Type_Exact (S, Candidate, Found, Kind, Elements, Type_Index, Canonical);
         end if;
      end if;
      if not Found then
         Search_Type_Exact (S, Name, Found, Kind, Elements, Type_Index, Canonical);
      end if;
      if not Found then
         for I in reverse Context_Idx loop
            if I < S.Use_Count then
               Candidate := Prefix_Ident (S.Uses (I), Name);
               if Candidate.Len > 0 then
                  Search_Type_Exact (S, Candidate, Found, Kind, Elements, Type_Index, Canonical);
               end if;
            end if;
            exit when Found;
         end loop;
      end if;
   end Lookup_Type;

   procedure Lookup_Type
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Elements : out Array_Length; Type_Index : out Type_Idx)
   is
      Canonical : Ident_Name;
   begin
      Lookup_Type (S, Name, Found, Kind, Elements, Type_Index, Canonical);
      --  Keep the canonical spelling live for callers that only need the shape.
      pragma Assert (Canonical.Len <= Max_Ident_Len);
   end Lookup_Type;

   procedure Lookup_Type
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Type_Index : out Type_Idx)
   is
      Elements : Array_Length;
   begin
      Lookup_Type (S, Name, Found, Kind, Elements, Type_Index);
      pragma Assert (Elements <= Max_Global_Bytes);
   end Lookup_Type;

   procedure Lookup_Type_Canonical
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type;
      Canonical : out Ident_Name)
   is
      Elements : Array_Length;
      Index    : Type_Idx;
   begin
      Lookup_Type (S, Name, Found, Kind, Elements, Index, Canonical);
      pragma Assert (Elements <= Max_Global_Bytes);
      pragma Assert (Index <= Type_Idx'Last);
   end Lookup_Type_Canonical;

   procedure Lookup_Type (S : Parser_State; Name : Ident_Name; Found : out Boolean; Kind : out IR_Type) is
      Elements : Array_Length;
      Index    : Type_Idx;
   begin
      Lookup_Type (S, Name, Found, Kind, Elements, Index);
      Found := Found and then Elements = 0
        and then (Index = 0 or else S.Types (Index).Layout.Count = 0);
   end Lookup_Type;

   procedure Add_Const
     (Stream : Token_Stream; S : in out Parser_State; Name : Ident_Name; Kind : IR_Type; Is_Universal : Boolean; Val : Universal_Int)
   is
   begin
      if S.Const_Count = Max_Consts then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      S.Consts (S.Const_Count) :=
        (Name => Name, Kind => Kind, Is_Universal => Is_Universal, Val => Val);
      S.Const_Count := S.Const_Count + 1;
   end Add_Const;

   procedure Search_Const_Exact
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Entry_C : out Const_Entry)
   is
   begin
      Found   := False;
      Entry_C := (others => <>);
      for I in reverse Const_Idx loop
         if I < S.Const_Count and then Same_Ident (S.Consts (I).Name, Name) then
            Found   := True;
            Entry_C := S.Consts (I);
            return;
         end if;
      end loop;
   end Search_Const_Exact;

   procedure Lookup_Const (S : Parser_State; Name : Ident_Name; Found : out Boolean; Entry_C : out Const_Entry) is
      Candidate : Ident_Name;
   begin
      Found   := False;
      Entry_C := (others => <>);
      if Has_Dot (Name) then
         if Qualified_Prefix_Visible (S, Name) then
            Search_Const_Exact (S, Name, Found, Entry_C);
         end if;
         return;
      end if;
      if S.Current_Pkg.Len > 0 then
         Candidate := Prefix_Ident (S.Current_Pkg, Name);
         if Candidate.Len > 0 then
            Search_Const_Exact (S, Candidate, Found, Entry_C);
         end if;
      end if;
      if not Found then
         Search_Const_Exact (S, Name, Found, Entry_C);
      end if;
      if not Found then
         for I in reverse Context_Idx loop
            if I < S.Use_Count then
               Candidate := Prefix_Ident (S.Uses (I), Name);
               if Candidate.Len > 0 then
                  Search_Const_Exact (S, Candidate, Found, Entry_C);
               end if;
            end if;
            exit when Found;
         end loop;
      end if;
   end Lookup_Const;

   procedure Search_Global_Exact
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Global_Sym)
   is
   begin
      Found := False;
      Sym   := (others => <>);
      for I in Global_Id loop
         if I < S.Global_Count and then Same_Ident (S.Globals (I).Name, Name) then
            Found := True;
            Sym   := S.Globals (I);
            return;
         end if;
      end loop;
   end Search_Global_Exact;

   procedure Lookup_Global (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Global_Sym) is
      Candidate : Ident_Name;
   begin
      Found := False;
      Sym   := (others => <>);
      if Has_Dot (Name) then
         if Qualified_Prefix_Visible (S, Name) then
            Search_Global_Exact (S, Name, Found, Sym);
         end if;
         return;
      end if;
      if S.Current_Pkg.Len > 0 then
         Candidate := Prefix_Ident (S.Current_Pkg, Name);
         if Candidate.Len > 0 then
            Search_Global_Exact (S, Candidate, Found, Sym);
         end if;
      end if;
      if not Found then
         Search_Global_Exact (S, Name, Found, Sym);
      end if;
      if not Found then
         for I in reverse Context_Idx loop
            if I < S.Use_Count then
               Candidate := Prefix_Ident (S.Uses (I), Name);
               if Candidate.Len > 0 then
                  Search_Global_Exact (S, Candidate, Found, Sym);
               end if;
            end if;
            exit when Found;
         end loop;
      end if;
   end Lookup_Global;

   procedure Lookup_Local (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Local_Entry) is
   begin
      Found := False;
      Sym   := (others => <>);
      for I in reverse Local_Idx loop
         if I < S.Local_Count and then Same_Ident (S.Locals (I).Name, Name) then
            Found := True;
            Sym   := S.Locals (I);
            return;
         end if;
      end loop;
   end Lookup_Local;

   procedure Lookup_Record_Field
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Local : out Local_Entry;
      Field : out Record_Field)
   is
   begin
      Found := False;
      Local := (others => <>);
      Field := (others => <>);
      for Dot in 1 .. Name.Len loop
         if Name.Text (Dot) = '.' then
            if Dot = 1 or else Dot = Name.Len then
               return;
            end if;
            declare
               Prefix : constant Ident_Name := Make_Ident (Name.Text (1 .. Dot - 1));
               Suffix : constant Ident_Name := Make_Ident (Name.Text (Dot + 1 .. Name.Len));
               Is_Local : Boolean;
            begin
               Lookup_Local (S, Prefix, Is_Local, Local);
               if Is_Local and then Local.Is_Record then
                  declare
                     Index  : constant Type_Idx := Local.Record_Type;
                     Layout : Record_Layout renames S.Types (Index).Layout;
                  begin
                     for F in Field_Index loop
                        if F < Layout.Count and then Same_Ident (Suffix, Layout.Fields (F).Name) then
                           Found := True;
                           Field := Layout.Fields (F);
                           return;
                        end if;
                     end loop;
                  end;
               end if;
            end;
            return;
         end if;
      end loop;
   end Lookup_Record_Field;

   procedure Lookup_Global_Record_Field
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Sym : out Global_Sym;
      Field : out Record_Field)
   is
   begin
      Found := False;
      Sym   := (others => <>);
      Field := (others => <>);
      for Dot in 1 .. Name.Len loop
         if Name.Text (Dot) = '.' then
            if Dot = 1 or else Dot = Name.Len then
               return;
            end if;
            declare
               Prefix   : constant Ident_Name := Make_Ident (Name.Text (1 .. Dot - 1));
               Suffix   : constant Ident_Name := Make_Ident (Name.Text (Dot + 1 .. Name.Len));
               Is_Glob  : Boolean;
               GSym     : Global_Sym;
            begin
               Lookup_Global (S, Prefix, Is_Glob, GSym);
               if Is_Glob and then GSym.Is_Record then
                  declare
                     Index  : constant Type_Idx := GSym.Record_Type;
                     Layout : Record_Layout renames S.Types (Index).Layout;
                  begin
                     for F in Field_Index loop
                        if F < Layout.Count and then Same_Ident (Suffix, Layout.Fields (F).Name) then
                           Found := True;
                           Sym   := GSym;
                           Field := Layout.Fields (F);
                           return;
                        end if;
                     end loop;
                  end;
               end if;
            end;
            return;
         end if;
      end loop;
   end Lookup_Global_Record_Field;

   procedure Search_Func_Exact
     (S : Parser_State; Name : Ident_Name; Found : out Boolean; Id : out Func_Id)
   is
   begin
      Found := False;
      Id    := 0;
      for I in Func_Id loop
         if I < S.Func_Count and then Same_Ident (S.Funcs (I).Name, Name) then
            Found := True;
            Id    := I;
            return;
         end if;
      end loop;
   end Search_Func_Exact;

   procedure Lookup_Func (S : Parser_State; Name : Ident_Name; Found : out Boolean; Id : out Func_Id) is
      Candidate : Ident_Name;
   begin
      Found := False;
      Id    := 0;
      if Has_Dot (Name) then
         if Qualified_Prefix_Visible (S, Name) then
            Search_Func_Exact (S, Name, Found, Id);
         end if;
         return;
      end if;
      if S.Current_Pkg.Len > 0 then
         Candidate := Prefix_Ident (S.Current_Pkg, Name);
         if Candidate.Len > 0 then
            Search_Func_Exact (S, Candidate, Found, Id);
         end if;
      end if;
      if not Found then
         Search_Func_Exact (S, Name, Found, Id);
      end if;
      if not Found then
         for I in reverse Context_Idx loop
            if I < S.Use_Count then
               Candidate := Prefix_Ident (S.Uses (I), Name);
               if Candidate.Len > 0 then
                  Search_Func_Exact (S, Candidate, Found, Id);
               end if;
            end if;
            exit when Found;
         end loop;
      end if;
   end Lookup_Func;

   procedure Seed_Builtin_Types (Stream : Token_Stream; S : in out Parser_State) is
   begin
      Add_Type (Stream, S, Make_Ident ("BOOLEAN"),     Ty_Bool);
      Add_Type (Stream, S, Make_Ident ("U8"),          Ty_U8,  Size_Bits => 8);
      Add_Type (Stream, S, Make_Ident ("UNSIGNED_8"),  Ty_U8,  Size_Bits => 8);
      Add_Type (Stream, S, Make_Ident ("U16"),         Ty_U16, Size_Bits => 16);
      Add_Type (Stream, S, Make_Ident ("UNSIGNED_16"), Ty_U16, Size_Bits => 16);
      Add_Type (Stream, S, Make_Ident ("U32"),         Ty_U32, Size_Bits => 32);
      Add_Type (Stream, S, Make_Ident ("UNSIGNED_32"), Ty_U32, Size_Bits => 32);
      Add_Type (Stream, S, Make_Ident ("I32"),         Ty_I32, Size_Bits => 32);
      Add_Type (Stream, S, Make_Ident ("INTEGER_32"),  Ty_I32, Size_Bits => 32);
      Add_Type (Stream, S, Make_Ident ("INTEGER"),     Ty_I32, Size_Bits => 32);
      Add_Type (Stream, S, Make_Ident ("NATURAL"),     Ty_I32, Size_Bits => 32);
      Add_Type (Stream, S, Make_Ident ("POSITIVE"),    Ty_I32, Size_Bits => 32);
   end Seed_Builtin_Types;

   procedure Alloc_VReg
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Kind : IR_Type; Reg : out VReg_Id)
   is
      Fi : constant Func_Id := S.Cur_Func;
   begin
      Reg := 0;
      if S.Err /= Front_OK then
         return;
      end if;
      if Module.Funcs (Fi).VReg_Count = Max_VRegs then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      Reg := Module.Funcs (Fi).VReg_Count;
      Module.Funcs (Fi).VReg_Types (Reg) := Kind;
      Module.Funcs (Fi).VReg_Count := Module.Funcs (Fi).VReg_Count + 1;
   end Alloc_VReg;

   procedure Alloc_Block
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; BB : out Block_Id)
   is
      Fi : constant Func_Id := S.Cur_Func;
   begin
      BB := 0;
      if S.Err /= Front_OK then
         return;
      end if;
      if Module.Funcs (Fi).Block_Count = Max_Blocks then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      BB := Module.Funcs (Fi).Block_Count;
      Module.Funcs (Fi).Blocks (BB) := (First_Inst => 0, Inst_Count => 0, Term => Make_Ret_Void);
      Module.Funcs (Fi).Block_Count := Module.Funcs (Fi).Block_Count + 1;
   end Alloc_Block;

   procedure Emit_IR
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Inst : Instruction)
   is
      Fi : constant Func_Id := S.Cur_Func;
   begin
      if S.Err /= Front_OK or else S.Cur_Closed then
         return;
      end if;
      if Module.Funcs (Fi).Inst_Count = Max_Insts
        or else Module.Funcs (Fi).Blocks (S.Cur_BB).Inst_Count = Max_Insts
      then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      if Module.Funcs (Fi).Blocks (S.Cur_BB).Inst_Count = 0 then
         Module.Funcs (Fi).Blocks (S.Cur_BB).First_Inst := Module.Funcs (Fi).Inst_Count;
      end if;
      Module.Funcs (Fi).Insts (Module.Funcs (Fi).Inst_Count) := Inst;
      Module.Funcs (Fi).Inst_Count := Module.Funcs (Fi).Inst_Count + 1;
      Module.Funcs (Fi).Blocks (S.Cur_BB).Inst_Count :=
        Module.Funcs (Fi).Blocks (S.Cur_BB).Inst_Count + 1;
   end Emit_IR;

   procedure Close_BB (S : in out Parser_State; Module : in out IR_Module; Term : Terminator) is
   begin
      if S.Err /= Front_OK or else S.Cur_Closed then
         return;
      end if;
      Module.Funcs (S.Cur_Func).Blocks (S.Cur_BB).Term := Term;
      S.Cur_Closed := True;
   end Close_BB;

   procedure Switch_BB (S : in out Parser_State; BB : Block_Id) is
   begin
      S.Cur_BB     := BB;
      S.Cur_Closed := False;
   end Switch_BB;

   procedure Fold_Universal
     (Stream : Token_Stream; S : in out Parser_State; Op : Token_Kind;
      Left, Right : Expr_Val; Res : out Expr_Val)
   with
     Global => null,
     Post   => S.Pos = S.Pos'Old
   is
      L : constant Universal_Int := Left.Const_Val;
      R : constant Universal_Int := Right.Const_Val;
      Value : Long_Long_Integer;
   begin
      Res := (others => <>);
      case Op is
         when Tok_Plus =>
            Value := L + R;
         when Tok_Minus =>
            Value := L - R;
         when Tok_Star =>
            if abs L > 65_536 and then abs R > 65_536 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Value := L * R;
         when others =>
            Fail (Stream, S, Front_Type_Error);
            return;
      end case;
      if Value not in Universal_Int then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Res :=
        (Is_Universal => True, Const_Val => Value,
         Max_Modular_Operand => Universal_Int'Max (Left.Max_Modular_Operand, Right.Max_Modular_Operand),
         others => <>);
   end Fold_Universal;

   procedure Parse_Static_Operand
     (Stream : Token_Stream; S : in out Parser_State; Val : out Expr_Val)
   with Global => null, Post => S.Pos >= S.Pos'Old
   is
      Base : Universal_Int;
   begin
      Val := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Tok_Int_Lit then
         Base := Universal_Int (Cur_Tok (Stream, S).Int_Val);
         Advance (Stream, S);
      elsif Cur_Tok (Stream, S).Kind = Tok_Ident then
         declare
            Name  : Ident_Name;
            Found : Boolean;
            Decl  : Const_Entry;
         begin
            Parse_Qualified_Name (Stream, S, Name);
            Lookup_Const (S, Name, Found, Decl);
            if not Found then
               Fail (Stream, S, Front_Undefined_Symbol);
               return;
            end if;
            Base := Decl.Val;
         end;
      else
         Fail (Stream, S, Front_Syntax_Error);
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Tok_StarStar then
         Advance (Stream, S);
         if Cur_Tok (Stream, S).Kind /= Tok_Int_Lit then
            Fail (Stream, S, Front_Syntax_Error);
            return;
         end if;
         declare
            Exponent : constant U32 := Cur_Tok (Stream, S).Int_Val;
         begin
            Advance (Stream, S);
            if Base /= 2 or else Exponent > 32 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Base := (if Exponent = 32 then Word_Modulus
                     else Universal_Int (Shift_Left (U32'(1), Natural (Exponent))));
         end;
      end if;
      Val := Universal_Value (Base);
   end Parse_Static_Operand;

   procedure Parse_Static_Integer
     (Stream : Token_Stream; S : in out Parser_State; Val : out Expr_Val)
   is
      Neg : constant Boolean := Cur_Tok (Stream, S).Kind = Tok_Minus;
   begin
      if Cur_Tok (Stream, S).Kind in Tok_Minus | Tok_Plus then
         Advance (Stream, S);
      end if;
      Parse_Static_Operand (Stream, S, Val);
      if Neg then
         Val.Const_Val := -Val.Const_Val;
      end if;
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind in Tok_Plus | Tok_Minus
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Op    : constant Token_Kind := Cur_Tok (Stream, S).Kind;
            Left  : constant Expr_Val := Val;
            Right : Expr_Val;
         begin
            Advance (Stream, S);
            Parse_Static_Operand (Stream, S, Right);
            if S.Err = Front_OK then
               Fold_Universal (Stream, S, Op, Left, Right, Val);
            end if;
         end;
      end loop;
   end Parse_Static_Integer;

   procedure Parse_Const_Int
     (Stream : Token_Stream; S : in out Parser_State; Val : out Universal_Int)
   is
      Expr : Expr_Val;
   begin
      Parse_Static_Integer (Stream, S, Expr);
      Val := Expr.Const_Val;
   end Parse_Const_Int;

   procedure Skip_Aspect_Expr
     (Stream : Token_Stream; S : in out Parser_State; Stop_At_With : Boolean := False)
   is
      Parens : Natural := 0;
   begin
      while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            K : constant Token_Kind := Cur_Tok (Stream, S).Kind;
         begin
            exit when K = Tok_EOF;
            if Parens = 0
              and then (K in Tok_Comma | Tok_Semi | Kw_Is or else (Stop_At_With and then K = Kw_With))
            then
               exit;
            end if;
            if K = Tok_LParen then
               if Parens < Natural'Last then
                  Parens := Parens + 1;
               end if;
            elsif K = Tok_RParen and then Parens > 0 then
               Parens := Parens - 1;
            end if;
            Advance (Stream, S);
         end;
      end loop;
   end Skip_Aspect_Expr;

   procedure Parse_Aspects (Stream : Token_Stream; S : in out Parser_State; Info : out Aspect_Info) is
   begin
      Info := (others => <>);
      if S.Err /= Front_OK or else Cur_Tok (Stream, S).Kind /= Kw_With then
         return;
      end if;
      Advance (Stream, S);

      while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Start_Pos : constant Token_Index := S.Pos;
            Asp_Name  : Ident_Name;
         begin
            Parse_Qualified_Name (Stream, S, Asp_Name);
            if S.Err /= Front_OK then
               return;
            end if;
            declare
               Name      : constant String := Asp_Name.Text (1 .. Asp_Name.Len);
               Has_Value : constant Boolean := Cur_Tok (Stream, S).Kind = Tok_Arrow;
            begin
               if Has_Value then
                  Advance (Stream, S);
               end if;

               if Name = "SPARK_MODE" then
                  if Has_Value then
                     if not Same_Ident (Cur_Tok (Stream, S).Ident, Make_Ident ("ON")) then
                        Fail (Stream, S, Front_Forbidden_Construct);
                        return;
                     end if;
                     Advance (Stream, S);
                  end if;
               elsif Name = "GHOST" or else Name = "IMPORT" or else Name = "VOLATILE"
                 or else Name = "VOLATILE_FULL_ACCESS" or else Name = "ASYNC_READERS"
                 or else Name = "ASYNC_WRITERS" or else Name = "EFFECTIVE_READS"
                 or else Name = "EFFECTIVE_WRITES" or else Name = "PURE"
               then
                  declare
                     Enabled : Boolean := True;
                  begin
                     if Has_Value then
                        if Cur_Tok (Stream, S).Kind not in Kw_True | Kw_False then
                           Fail (Stream, S, Front_Forbidden_Construct);
                           return;
                        end if;
                        Enabled := Cur_Tok (Stream, S).Kind = Kw_True;
                        Advance (Stream, S);
                     end if;
                     if Name = "GHOST" then
                        Info.Is_Ghost := Enabled;
                     elsif Name = "IMPORT" then
                        Info.Is_Imported := Enabled;
                     elsif Name = "VOLATILE" or else Name = "VOLATILE_FULL_ACCESS" then
                        Info.Is_Volatile := Info.Is_Volatile or else Enabled;
                     end if;
                  end;
               elsif Name = "ADDRESS" and then Has_Value then
                  declare
                     Addr_V : Universal_Int;
                  begin
                     if Cur_Tok (Stream, S).Kind = Tok_Ident and then Peek_Tok (Stream, S).Kind = Tok_Tick then
                        if not Same_Ident (Cur_Tok (Stream, S).Ident, Make_Ident ("SYSTEM"))
                          or else not Same_Ident (Peek_Tok (Stream, S, 2).Ident, Make_Ident ("TO_ADDRESS"))
                        then
                           Fail (Stream, S, Front_Forbidden_Construct);
                           return;
                        end if;
                        Advance (Stream, S);
                        Advance (Stream, S);
                        Advance (Stream, S);
                        Expect (Stream, S, Tok_LParen);
                        Parse_Const_Int (Stream, S, Addr_V);
                        Expect (Stream, S, Tok_RParen);
                     else
                        Parse_Const_Int (Stream, S, Addr_V);
                     end if;
                     if S.Err /= Front_OK or else not Fits_Integer_Type (Addr_V, Ty_Addr32) then
                        Fail (Stream, S, Front_Type_Error);
                        return;
                     end if;
                     Info.Has_Address := True;
                     Info.Addr        := U32 (Addr_V);
                  end;
               elsif Name = "SIZE" and then Has_Value then
                  declare
                     Size : Universal_Int;
                  begin
                     Parse_Const_Int (Stream, S, Size);
                     if Size <= 0 or else not Fits_Integer_Type (Size, Ty_U32) then
                        Fail (Stream, S, Front_Type_Error);
                        return;
                     end if;
                     Info.Has_Size  := True;
                     Info.Size_Bits := U32 (Size);
                  end;
               elsif Name = "ALIGNMENT" and then Has_Value then
                  --  Accepted so the same imported-object declaration can
                  --  carry the alignment evidence GNATprove needs for its
                  --  address-clause check.  The FR80 emitter still derives
                  --  access widths from the object type, and every modeled
                  --  D800 register/SDRAM window is naturally aligned.
                  declare
                     Align : Universal_Int;
                  begin
                     Parse_Const_Int (Stream, S, Align);
                     if Align <= 0
                       or else not Fits_Integer_Type (Align, Ty_U32)
                     then
                        Fail (Stream, S, Front_Type_Error);
                        return;
                     end if;
                  end;
               elsif Name = "PRE" or else Name = "POST" or else Name = "CONTRACT_CASES"
                 or else Name = "GLOBAL" or else Name = "DEPENDS" or else Name = "ALWAYS_TERMINATES"
               then
                  if Has_Value then
                     Skip_Aspect_Expr (Stream, S);
                  end if;
               else
                  Fail (Stream, S, Front_Forbidden_Construct);
                  return;
               end if;
            end;

            if Cur_Tok (Stream, S).Kind = Tok_Comma then
               Advance (Stream, S);
            else
               exit;
            end if;
            exit when S.Pos <= Start_Pos;
         end;
      end loop;
   end Parse_Aspects;

   procedure Parse_Pragma (Stream : Token_Stream; S : in out Parser_State) is
      Name : Ident_Name;
   begin
      Expect (Stream, S, Kw_Pragma);
      Parse_Qualified_Name (Stream, S, Name);
      if S.Err /= Front_OK then
         return;
      end if;
      if Same_Ident (Name, Make_Ident ("SPARK_MODE")) then
         if Cur_Tok (Stream, S).Kind = Tok_LParen then
            Advance (Stream, S);
            if not Same_Ident (Cur_Tok (Stream, S).Ident, Make_Ident ("ON")) then
               Fail (Stream, S, Front_Forbidden_Construct);
               return;
            end if;
            Advance (Stream, S);
            Expect (Stream, S, Tok_RParen);
         end if;
         Expect (Stream, S, Tok_Semi);
         return;
      end if;
      if not (Same_Ident (Name, Make_Ident ("ASSERT"))
              or else Same_Ident (Name, Make_Ident ("LOOP_INVARIANT"))
              or else Same_Ident (Name, Make_Ident ("LOOP_VARIANT")))
      then
         Fail (Stream, S, Front_Forbidden_Construct);
         return;
      end if;
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Tok_Semi
        and then Cur_Tok (Stream, S).Kind /= Tok_EOF
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         Advance (Stream, S);
      end loop;
      Expect (Stream, S, Tok_Semi);
   end Parse_Pragma;

   function Can_Materialize (Val : Expr_Val; Kind : IR_Type; Implicit_Context : Boolean) return Boolean is
     (if Implicit_Context and then Kind in Ty_U8 | Ty_U16 | Ty_U32 | Ty_Addr32
      then Fits_Integer_Type (Val.Max_Modular_Operand, Kind)
      else Fits_Integer_Type (Val.Const_Val, Kind));

   function Integer_Immediate (Val : Universal_Int; Kind : IR_Type) return U32 is
     (case Kind is
         when Ty_U8 => U32 (U8'Mod (Val)),
         when Ty_U16 => U32 (U16'Mod (Val)),
         when others => U32'Mod (Val));

   procedure Coerce_To_Type
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Val : in out Expr_Val; Target_T : IR_Type)
   is
      R : VReg_Id;
   begin
      if S.Err /= Front_OK then
         return;
      end if;
      if Val.Is_Universal then
         if not Can_Materialize (Val, Target_T, Implicit_Context => True) then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
         Alloc_VReg (Stream, S, Module, Target_T, R);
         Emit_IR (Stream, S, Module, Make_Const (R, Integer_Immediate (Val.Const_Val, Target_T)));
         Val := (Reg => R, Kind => Target_T, others => <>);
      elsif Val.Kind /= Target_T then
         Fail (Stream, S, Front_Type_Error);
      end if;
   end Coerce_To_Type;

   procedure Widen_To_ALU
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Src : VReg_Id; Kind : IR_Type; Dst : out VReg_Id)
   is
   begin
      Dst := Src;
      if S.Err /= Front_OK then
         return;
      end if;
      if Kind = Ty_U8 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Dst);
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_ZExt8, Src));
      elsif Kind = Ty_U16 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Dst);
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_ZExt16, Src));
      end if;
   end Widen_To_ALU;

   procedure Narrow_From_ALU
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Src : VReg_Id; Kind : IR_Type; Dst : out VReg_Id)
   is
   begin
      Dst := Src;
      if S.Err /= Front_OK then
         return;
      end if;
      if Kind = Ty_U8 then
         Alloc_VReg (Stream, S, Module, Ty_U8, Dst);
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_Trunc8, Src));
      elsif Kind = Ty_U16 then
         Alloc_VReg (Stream, S, Module, Ty_U16, Dst);
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_Trunc16, Src));
      end if;
   end Narrow_From_ALU;

   procedure Emit_Explicit_Cast
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Val : Expr_Val; Dst_T : IR_Type; Res : out Expr_Val)
   is
      V   : constant Expr_Val := Val;
      Dst : VReg_Id;
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if V.Is_Universal then
         if not Can_Materialize (V, Dst_T, Implicit_Context => False) then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
         Alloc_VReg (Stream, S, Module, Dst_T, Dst);
         Emit_IR (Stream, S, Module, Make_Const (Dst, Integer_Immediate (V.Const_Val, Dst_T)));
         Res := (Reg => Dst, Kind => Dst_T, others => <>);
         return;
      end if;
      if V.Kind = Dst_T then
         Res := V;
         return;
      end if;
      Alloc_VReg (Stream, S, Module, Dst_T, Dst);
      if S.Err /= Front_OK then
         return;
      end if;
      if V.Kind = Ty_U8 and then Dst_T in Ty_U16 | Ty_U32 | Ty_I32 then
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_ZExt8, V.Reg));
      elsif V.Kind = Ty_U16 and then Dst_T in Ty_U32 | Ty_I32 then
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_ZExt16, V.Reg));
      elsif V.Kind in Ty_U16 | Ty_U32 | Ty_I32 and then Dst_T = Ty_U8 then
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_Trunc8, V.Reg));
      elsif V.Kind in Ty_U32 | Ty_I32 and then Dst_T = Ty_U16 then
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_Trunc16, V.Reg));
      elsif Is_Word32_Type (V.Kind) and then Is_Word32_Type (Dst_T) then
         Emit_IR (Stream, S, Module, Make_Cast (Dst, Cast_Bitcast32, V.Reg));
      else
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Res := (Reg => Dst, Kind => Dst_T, others => <>);
   end Emit_Explicit_Cast;

   procedure Emit_Binary_ALU
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module; Tok_Op : Token_Kind; L_In, R_In : Expr_Val; Res : out Expr_Val)
   is
      L : Expr_Val := L_In;
      R : Expr_Val := R_In;
      T : IR_Type;
      LW, RW, Tmp, Out_R : VReg_Id;
      Op : BinOp_Kind;
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if L.Is_Universal and then R.Is_Universal then
         Fold_Universal (Stream, S, Tok_Op, L, R, Res);
         return;
      elsif L.Is_Universal then
         T := R.Kind;
         Coerce_To_Type (Stream, S, Module, L, T);
      elsif R.Is_Universal then
         T := L.Kind;
         Coerce_To_Type (Stream, S, Module, R, T);
      elsif L.Kind = R.Kind then
         T := L.Kind;
      else
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;

      if S.Err /= Front_OK then
         return;
      end if;

      if T = Ty_Bool and then Tok_Op in Kw_And | Kw_Or | Kw_Xor then
         declare
            L32, R32, T32, Zero_R : VReg_Id;
         begin
            Op := (if Tok_Op = Kw_And then Bin_And elsif Tok_Op = Kw_Or then Bin_Or else Bin_Xor);
            Alloc_VReg (Stream, S, Module, Ty_U32, L32);
            Emit_IR (Stream, S, Module, Make_Cast (L32, Cast_ZExt8, L.Reg));
            Alloc_VReg (Stream, S, Module, Ty_U32, R32);
            Emit_IR (Stream, S, Module, Make_Cast (R32, Cast_ZExt8, R.Reg));
            Alloc_VReg (Stream, S, Module, Ty_U32, T32);
            Emit_IR (Stream, S, Module, Make_BinOp (T32, Op, L32, R32));
            Alloc_VReg (Stream, S, Module, Ty_U32, Zero_R);
            Emit_IR (Stream, S, Module, Make_Const (Zero_R, 0));
            Alloc_VReg (Stream, S, Module, Ty_Bool, Out_R);
            Emit_IR (Stream, S, Module, Make_Cmp (Out_R, Cmp_Ne, T32, Zero_R));
            Res := (Reg => Out_R, Kind => Ty_Bool, others => <>);
            return;
         end;
      end if;

      if not Is_Integer_Type (T) then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;

      case Tok_Op is
         when Tok_Plus  => Op := Bin_Add;
         when Tok_Minus => Op := Bin_Sub;
         when Tok_Star  => Op := Bin_Mul;
         when Tok_Slash => Op := (if T = Ty_I32 then Bin_SDiv else Bin_UDiv);
         when Kw_Rem    => Op := (if T = Ty_I32 then Bin_SRem else Bin_URem);
         when Kw_Mod =>
            if T = Ty_I32 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Op := Bin_URem;
         when Kw_And => Op := Bin_And;
         when Kw_Or  => Op := Bin_Or;
         when Kw_Xor => Op := Bin_Xor;
         when others =>
            Fail (Stream, S, Front_Syntax_Error);
            return;
      end case;

      if T = Ty_I32 then
         Alloc_VReg (Stream, S, Module, Ty_I32, Out_R);
         Emit_IR (Stream, S, Module, Make_BinOp (Out_R, Op, L.Reg, R.Reg));
         Res := (Reg => Out_R, Kind => Ty_I32, others => <>);
      else
         Widen_To_ALU (Stream, S, Module, L.Reg, T, LW);
         Widen_To_ALU (Stream, S, Module, R.Reg, T, RW);
         Alloc_VReg (Stream, S, Module, Ty_U32, Tmp);
         Emit_IR (Stream, S, Module, Make_BinOp (Tmp, Op, LW, RW));
         Narrow_From_ALU (Stream, S, Module, Tmp, T, Out_R);
         Res := (Reg => Out_R, Kind => T, others => <>);
      end if;
   end Emit_Binary_ALU;

   function Align_Up (Size, Alignment : U32) return U32 is
     (((Size + Alignment - 1) / Alignment) * Alignment)
   with
     Pre  => Size <= Max_Slot_Size - 4 and then Alignment in 1 | 2 | 4,
     Post => Align_Up'Result >= Size
       and then Align_Up'Result <= Size + Alignment - 1
       and then Align_Up'Result mod Alignment = 0;

   procedure Parse_Record_Layout
     (Stream : Token_Stream; S : in out Parser_State; Layout : out Record_Layout)
   with
     Global => null,
     Post   => S.Pos >= S.Pos'Old
       and then
         (if S.Err = Front_OK then
            Layout.Count > 0
            and then Layout.Size in 1 .. Max_Slot_Size
            and then Layout.Alignment in 1 | 2 | 4
            and then Layout.Size mod Layout.Alignment = 0
            and then
              (for all F in Field_Index =>
                 (if F < Layout.Count then
                    Layout.Fields (F).Offset mod Storage_Bytes (Layout.Fields (F).Kind) = 0
                    and then Layout.Fields (F).Offset <= Layout.Size
                    and then Storage_Bytes (Layout.Fields (F).Kind) <= Layout.Size - Layout.Fields (F).Offset)))
   is
   begin
      Layout := (others => <>);
      Expect (Stream, S, Kw_Record);
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         pragma Loop_Invariant (Layout.Alignment in 1 | 2 | 4);
         pragma Loop_Invariant (Layout.Size <= 7 * U32 (Layout.Count));
         pragma Loop_Invariant
           (for all F in Field_Index =>
              (if F < Layout.Count then
                 Layout.Fields (F).Offset mod Storage_Bytes (Layout.Fields (F).Kind) = 0
                 and then Layout.Fields (F).Offset <= Layout.Size
                 and then Storage_Bytes (Layout.Fields (F).Kind) <= Layout.Size - Layout.Fields (F).Offset));
         exit when S.Err /= Front_OK
           or else Cur_Tok (Stream, S).Kind = Kw_End
           or else S.Pos + 1 >= Stream.Count;
         declare
            Start : constant Token_Index := S.Pos;
            F_Name, T_Name : Ident_Name;
            Kind : IR_Type;
            Found : Boolean;
            Comp_Idx : Type_Idx;
            Bytes, Offset : U32;
         begin
            if Layout.Count = Max_Record_Fields then
               Fail (Stream, S, Front_Limit_Exceeded);
               return;
            end if;
            Parse_Qualified_Name (Stream, S, F_Name);
            Expect (Stream, S, Tok_Colon);
            Parse_Qualified_Name (Stream, S, T_Name);
            Lookup_Type (S, T_Name, Found, Kind, Comp_Idx);
            if not Found then
               Fail (Stream, S, Front_Undefined_Symbol);
               return;
            end if;
            Expect (Stream, S, Tok_Semi);
            Bytes := Storage_Bytes (Kind);
            Offset := Align_Up (Layout.Size, Bytes);
            Layout.Fields (Layout.Count) :=
              (Name => F_Name, Kind => Kind, Offset => Offset,
               Size_Bits => S.Types (Comp_Idx).Size_Bits, others => <>);
            Layout.Count := Layout.Count + 1;
            Layout.Size  := Offset + Bytes;
            Layout.Alignment := U32'Max (Layout.Alignment, Bytes);
            if S.Pos <= Start then
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
         end;
      end loop;
      if Layout.Count = 0 then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Expect (Stream, S, Kw_End);
      Expect (Stream, S, Kw_Record);
      Layout.Size := Align_Up (Layout.Size, Layout.Alignment);
   end Parse_Record_Layout;

   procedure Parse_Type_Decl (Stream : Token_Stream; S : in out Parser_State) is
      T_Name : Ident_Name;
      T_Q    : Ident_Name;
      Info   : Aspect_Info;
   begin
      Expect (Stream, S, Kw_Type);
      Parse_Qualified_Name (Stream, S, T_Name);
      Qualify_Decl (Stream, S, T_Name, T_Q);
      Expect (Stream, S, Kw_Is);
      if S.Err /= Front_OK then
         return;
      end if;

      if Cur_Tok (Stream, S).Kind = Kw_Private then
         --  A public view of a private type is an opaque scalar handle here.
         --  The full record/array declaration in the private part is added
         --  later and overrides this entry for the package body.
         Advance (Stream, S);
         Add_Type (Stream, S, T_Q, Ty_U32);
      elsif Cur_Tok (Stream, S).Kind = Tok_Forbidden then
         Fail (Stream, S, Front_Forbidden_Construct);
         return;
      elsif Cur_Tok (Stream, S).Kind = Kw_Record then
         declare
            Layout : Record_Layout;
         begin
            Parse_Record_Layout (Stream, S, Layout);
            if S.Err = Front_OK then
               Add_Type (Stream, S, T_Q, Ty_U32, Layout => Layout);
            end if;
         end;
      elsif Cur_Tok (Stream, S).Kind = Kw_Array then
         declare
            Lo, Hi    : Universal_Int;
            Name      : Ident_Name;
            Component : IR_Type;
            Found     : Boolean;
         begin
            Advance (Stream, S);
            Expect (Stream, S, Tok_LParen);
            if Cur_Tok (Stream, S).Kind = Tok_Ident and then Peek_Tok (Stream, S).Kind = Kw_Range then
               Parse_Qualified_Name (Stream, S, Name);
               Lookup_Type (S, Name, Found, Component);
               if not Found or else Component /= Ty_I32 then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               Expect (Stream, S, Kw_Range);
            end if;
            Parse_Const_Int (Stream, S, Lo);
            Expect (Stream, S, Tok_DotDot);
            Parse_Const_Int (Stream, S, Hi);
            Expect (Stream, S, Tok_RParen);
            Expect (Stream, S, Kw_Of);
            Parse_Qualified_Name (Stream, S, Name);
            Lookup_Type (S, Name, Found, Component);
            if S.Err /= Front_OK then
               return;
            end if;
            if not Found or else Lo /= 0 or else Hi < 0
              or else Hi >= Max_Global_Bytes / Universal_Int (Storage_Bytes (Component))
            then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Add_Type (Stream, S, T_Q, Component, U32 (Hi + 1));
         end;
      elsif Cur_Tok (Stream, S).Kind = Kw_Mod then
         declare
            Mod_V : Universal_Int;
            Bits  : Natural := 0;
            Kind  : IR_Type;
         begin
            Advance (Stream, S);
            Parse_Const_Int (Stream, S, Mod_V);
            if S.Err /= Front_OK then
               return;
            end if;
            if Mod_V < 2 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            declare
               type Power_Table is array (1 .. 32) of Universal_Int;
               Powers : constant Power_Table :=
                 (2,               4,               8,               16,
                  32,              64,              128,             256,
                  512,             1_024,           2_048,           4_096,
                  8_192,           16_384,          32_768,          65_536,
                  131_072,         262_144,         524_288,         1_048_576,
                  2_097_152,       4_194_304,       8_388_608,       16_777_216,
                  33_554_432,      67_108_864,      134_217_728,     268_435_456,
                  536_870_912,     1_073_741_824,   2_147_483_648,   4_294_967_296);
            begin
               for K in 1 .. 32 loop
                  pragma Loop_Invariant (Bits <= 32);
                  if Mod_V = Powers (K) then
                     Bits := K;
                  end if;
               end loop;
            end;
            if Bits = 0 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            if Bits <= 8 then
               Kind := Ty_U8;
            elsif Bits <= 16 then
               Kind := Ty_U16;
            else
               Kind := Ty_U32;
            end if;
            Add_Type (Stream, S, T_Q, Kind, Size_Bits => U32 (Bits));
         end;
      elsif Cur_Tok (Stream, S).Kind = Kw_Range then
         declare
            Lo_V, Hi_V : Universal_Int;
         begin
            Advance (Stream, S);
            Parse_Const_Int (Stream, S, Lo_V);
            Expect (Stream, S, Tok_DotDot);
            Parse_Const_Int (Stream, S, Hi_V);
            if S.Err /= Front_OK or else Lo_V > Hi_V
              or else not Fits_Integer_Type (Lo_V, Ty_I32) or else not Fits_Integer_Type (Hi_V, Ty_I32)
            then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Add_Type (Stream, S, T_Q, Ty_I32, Size_Bits => 32);
         end;
      elsif Cur_Tok (Stream, S).Kind = Kw_New then
         declare
            Base_N : Ident_Name;
            Found  : Boolean;
            Base_T : IR_Type;
            Base_Idx : Type_Idx;
         begin
            Advance (Stream, S);
            Parse_Qualified_Name (Stream, S, Base_N);
            Lookup_Type (S, Base_N, Found, Base_T, Base_Idx);
            if not Found then
               Fail (Stream, S, Front_Undefined_Symbol);
               return;
            end if;
            Add_Type (Stream, S, T_Q, Base_T, Size_Bits => S.Types (Base_Idx).Size_Bits);
         end;
      elsif Cur_Tok (Stream, S).Kind = Tok_LParen then
         declare
            Idx : U32 := 0;
         begin
            Advance (Stream, S);
            Add_Type (Stream, S, T_Q, Ty_U8, Size_Bits => 8);
            while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
               pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
               pragma Loop_Variant (Increases => S.Pos);
               declare
                  P0    : constant Token_Index := S.Pos;
                  Lit_N : Ident_Name;
                  Lit_Q : Ident_Name;
               begin
                  if Idx > 255 then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  Parse_Qualified_Name (Stream, S, Lit_N);
                  Qualify_Decl (Stream, S, Lit_N, Lit_Q);
                  Add_Const (Stream, S, Lit_Q, Ty_U8, False, Universal_Int (Idx));
                  Idx := Idx + 1;
                  if Cur_Tok (Stream, S).Kind = Tok_Comma then
                     Advance (Stream, S);
                  else
                     exit;
                  end if;
                  exit when S.Pos <= P0;
               end;
            end loop;
            Expect (Stream, S, Tok_RParen);
         end;
      else
         Fail (Stream, S, Front_Syntax_Error);
         return;
      end if;

      Parse_Aspects (Stream, S, Info);
      if S.Err = Front_OK then
         if Info.Has_Address or else Info.Is_Imported or else Info.Is_Volatile then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
         if Info.Has_Size then
            declare
               Found      : Boolean;
               Kind       : IR_Type;
               Type_Idx_V : Type_Idx;
               Bits       : U32;
            begin
               Lookup_Type (S, T_Q, Found, Kind, Type_Idx_V);
               Bits := (if S.Types (Type_Idx_V).Size_Bits > 0
                        then S.Types (Type_Idx_V).Size_Bits
                        elsif S.Types (Type_Idx_V).Layout.Count > 0
                        then S.Types (Type_Idx_V).Layout.Size * 8
                        else Storage_Bytes (Kind) * 8);
               if not Found or else Info.Size_Bits /= Bits then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
            end;
         end if;
      end if;
      Expect (Stream, S, Tok_Semi);
   end Parse_Type_Decl;

   procedure Parse_Rep_Clause (Stream : Token_Stream; S : in out Parser_State) is
      T_Name, F_Name : Ident_Name;
      Found          : Boolean;
      Kind           : IR_Type;
      TIdx           : Type_Idx;
      Layout         : Record_Layout;
      Size_V         : Universal_Int;
      Off_V          : Universal_Int;
      Lo_V, Hi_V     : Universal_Int;
      Start_Bit      : Universal_Int;
      End_Bit        : Universal_Int;
      Width_Bits     : Universal_Int;
      Backing_Bits   : U32;
   begin
      Expect (Stream, S, Kw_For);
      if S.Err /= Front_OK then
         return;
      end if;
      Parse_Qualified_Name (Stream, S, T_Name);
      Lookup_Type (S, T_Name, Found, Kind, TIdx);
      if S.Err /= Front_OK then
         return;
      end if;
      if not Found then
         Fail (Stream, S, Front_Undefined_Symbol);
         return;
      end if;
      Layout := S.Types (TIdx).Layout;

      if Cur_Tok (Stream, S).Kind = Tok_Tick then
         Advance (Stream, S);
         if Cur_Tok (Stream, S).Kind /= Tok_Ident
           or else not Same_Ident (Cur_Tok (Stream, S).Ident, Make_Ident ("SIZE"))
         then
            Fail (Stream, S, Front_Syntax_Error);
            return;
         end if;
         Advance (Stream, S);
         Expect (Stream, S, Kw_Use);
         Parse_Const_Int (Stream, S, Size_V);
         Expect (Stream, S, Tok_Semi);
         if S.Err /= Front_OK then
            return;
         end if;
         if Layout.Count > 0 then
            if Size_V not in 8 | 16 | 32 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Backing_Bits := U32 (Size_V);
            if Layout.Size_Bits > 0 and then Backing_Bits /= Layout.Size_Bits then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            for F in Field_Index loop
               if F < Layout.Count and then Layout.Fields (F).Bit_Width > 0 then
                  if Layout.Fields (F).Bit_Offset + Layout.Fields (F).Bit_Width > Backing_Bits then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
               end if;
            end loop;
            Layout.Size_Bits := Backing_Bits;
            Layout.Size      := Backing_Bits / 8;
            Layout.Alignment := Layout.Size;
         else
            if Size_V /= Universal_Int (Storage_Bytes (Kind) * 8) then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
         end if;
         if S.Types (TIdx).Layout.Count > 0 then
            S.Types (TIdx).Layout := Layout;
         end if;
         return;
      end if;

      Expect (Stream, S, Kw_Use);
      Expect (Stream, S, Kw_Record);
      if S.Err /= Front_OK then
         return;
      end if;
      if Layout.Count = 0 then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;

      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Kw_End
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            P0      : constant Token_Index := S.Pos;
            Field_I : Natural := Layout.Count;
            Duplicate : Boolean := False;
         begin
            Parse_Qualified_Name (Stream, S, F_Name);
            for F in Field_Index loop
               if F < Layout.Count and then Same_Ident (F_Name, Layout.Fields (F).Name) then
                  Field_I := F;
                  Duplicate := Layout.Fields (F).Bit_Width > 0;
               end if;
            end loop;
            if Field_I = Layout.Count then
               Fail (Stream, S, Front_Undefined_Symbol);
               return;
            end if;
            if Duplicate then
               Fail (Stream, S, Front_Duplicate_Symbol);
               return;
            end if;

            if Cur_Tok (Stream, S).Kind /= Tok_Ident
              or else not Same_Ident (Cur_Tok (Stream, S).Ident, Make_Ident ("AT"))
            then
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
            Advance (Stream, S);
            Parse_Const_Int (Stream, S, Off_V);
            Expect (Stream, S, Kw_Range);
            Parse_Const_Int (Stream, S, Lo_V);
            Expect (Stream, S, Tok_DotDot);
            Parse_Const_Int (Stream, S, Hi_V);
            Expect (Stream, S, Tok_Semi);
            if S.Err /= Front_OK then
               return;
            end if;

            if Off_V not in 0 .. 3
              or else Lo_V not in 0 .. 31
              or else Hi_V not in 0 .. 31
              or else Hi_V < Lo_V
            then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Width_Bits := Hi_V - Lo_V + 1;
            Start_Bit  := Off_V * 8 + Lo_V;
            End_Bit    := Start_Bit + Width_Bits;
            if End_Bit > 32 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            if Layout.Size_Bits > 0 and then End_Bit > Universal_Int (Layout.Size_Bits) then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;

            declare
               Field : constant Record_Field := Layout.Fields (Field_I);
               Updated : Record_Field;
               Type_Bits : constant Universal_Int :=
                 (if Field.Size_Bits > 0
                  then Universal_Int (Field.Size_Bits)
                  else Universal_Int (Storage_Bytes (Field.Kind) * 8));
            begin
               if Field.Kind not in Ty_U8 | Ty_U16 | Ty_U32
                 or else Width_Bits /= Type_Bits
               then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               for F in Field_Index loop
                  if F < Layout.Count and then F /= Field_I
                    and then Layout.Fields (F).Bit_Width > 0
                  then
                     declare
                        O_Start : constant U32 := Layout.Fields (F).Bit_Offset;
                        O_Width : constant U32 := Layout.Fields (F).Bit_Width;
                     begin
                        if O_Width = 0 or else O_Width > 32 or else O_Start > 32
                          or else O_Width > 32 - O_Start
                        then
                           Fail (Stream, S, Front_Type_Error);
                           return;
                        end if;
                        if Start_Bit < Universal_Int (O_Start + O_Width)
                          and then Universal_Int (O_Start) < End_Bit
                        then
                           Fail (Stream, S, Front_Type_Error);
                           return;
                        end if;
                     end;
                  end if;
               end loop;
               Updated := Field;
               Updated.Bit_Offset := U32 (Start_Bit);
               Updated.Bit_Width  := U32 (Width_Bits);
               Layout.Fields (Field_I) := Updated;
            end;
            exit when S.Pos <= P0;
         end;
      end loop;

      if S.Err /= Front_OK then
         return;
      end if;
      for F in Field_Index loop
         if F < Layout.Count and then Layout.Fields (F).Bit_Width = 0 then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
      end loop;
      Expect (Stream, S, Kw_End);
      Expect (Stream, S, Kw_Record);
      Expect (Stream, S, Tok_Semi);
      if S.Err /= Front_OK then
         return;
      end if;

      if Layout.Size_Bits = 0 then
         Backing_Bits := 0;
         for F in Field_Index loop
            if F < Layout.Count and then Layout.Fields (F).Bit_Width > 0
              and then Layout.Fields (F).Bit_Offset <= 32
              and then Layout.Fields (F).Bit_Width <= 32 - Layout.Fields (F).Bit_Offset
            then
               declare
                  End_B : constant U32 :=
                    Layout.Fields (F).Bit_Offset + Layout.Fields (F).Bit_Width;
               begin
                  if End_B > Backing_Bits then
                     Backing_Bits := End_B;
                  end if;
               end;
            end if;
         end loop;
         if Backing_Bits <= 8 then
            Backing_Bits := 8;
         elsif Backing_Bits <= 16 then
            Backing_Bits := 16;
         else
            Backing_Bits := 32;
         end if;
         Layout.Size_Bits := Backing_Bits;
      end if;
      for F in Field_Index loop
         if F < Layout.Count and then Layout.Fields (F).Bit_Width > 0
           and then (Layout.Fields (F).Bit_Offset > Layout.Size_Bits
                     or else Layout.Fields (F).Bit_Width > Layout.Size_Bits
                     or else Layout.Fields (F).Bit_Offset
                       > Layout.Size_Bits - Layout.Fields (F).Bit_Width)
         then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
      end loop;
      Layout.Has_Rep   := True;
      Layout.Size      := Layout.Size_Bits / 8;
      Layout.Alignment := Layout.Size;
      S.Types (TIdx).Layout := Layout;
   end Parse_Rep_Clause;

   procedure Parse_Subtype_Decl (Stream : Token_Stream; S : in out Parser_State) is
      S_Name, Base_N : Ident_Name;
      S_Q            : Ident_Name;
      Found          : Boolean;
      Base_T         : IR_Type;
      Info           : Aspect_Info;
   begin
      Expect (Stream, S, Kw_Subtype);
      Parse_Qualified_Name (Stream, S, S_Name);
      Qualify_Decl (Stream, S, S_Name, S_Q);
      Expect (Stream, S, Kw_Is);
      Parse_Qualified_Name (Stream, S, Base_N);
      Lookup_Type (S, Base_N, Found, Base_T);
      if S.Err /= Front_OK then
         return;
      end if;
      if not Found then
         Fail (Stream, S, Front_Undefined_Symbol);
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Kw_Range then
         declare
            Lo_V, Hi_V : Universal_Int;
         begin
            Advance (Stream, S);
            Parse_Const_Int (Stream, S, Lo_V);
            Expect (Stream, S, Tok_DotDot);
            Parse_Const_Int (Stream, S, Hi_V);
            if not Fits_Integer_Type (Lo_V, Base_T) or else not Fits_Integer_Type (Hi_V, Base_T) then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
         end;
      end if;
      Add_Type (Stream, S, S_Q, Base_T);
      Parse_Aspects (Stream, S, Info);
      if S.Err = Front_OK
        and then (Info.Has_Address or else Info.Has_Size or else Info.Is_Imported or else Info.Is_Volatile)
      then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Expect (Stream, S, Tok_Semi);
   end Parse_Subtype_Decl;

   procedure Skip_Ghost_Body (Stream : Token_Stream; S : in out Parser_State) is
      Depth : Natural range 0 .. Max_Tokens := 1;
      Parens : Natural range 0 .. Max_Tokens := 0;
      Started : Boolean := False;
   begin
      while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            K : constant Token_Kind := Cur_Tok (Stream, S).Kind;
            Consumed : Boolean := False;
         begin
            if K = Tok_LParen then
               if Parens = Max_Tokens then
                  Fail (Stream, S, Front_Limit_Exceeded);
                  return;
               end if;
               Parens := Parens + 1;
            elsif K = Tok_RParen then
               if Parens = 0 then
                  Fail (Stream, S, Front_Syntax_Error);
                  return;
               end if;
               Parens := Parens - 1;
            elsif Parens = 0 then
               if K in Kw_Function | Kw_Procedure | Kw_Package | Kw_Record then
                  Fail (Stream, S, Front_Forbidden_Construct);
                  return;
               elsif K = Kw_Begin and then not Started then
                  Started := True;
               elsif K in Kw_If | Kw_Loop | Kw_Case | Kw_Begin then
                  if Depth = Max_Tokens then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  Depth := Depth + 1;
               elsif K = Kw_End then
                  if not Started or else Depth = 0 then
                     Fail (Stream, S, Front_Syntax_Error);
                     return;
                  end if;
                  Advance (Stream, S);
                  if Depth > 1 and then Cur_Tok (Stream, S).Kind in Kw_If | Kw_Loop | Kw_Case then
                     Advance (Stream, S);
                  end if;
                  if Cur_Tok (Stream, S).Kind = Tok_Ident then
                     Advance (Stream, S);
                  end if;
                  Expect (Stream, S, Tok_Semi);
                  Depth := Depth - 1;
                  if Depth = 0 then
                     return;
                  end if;
                  Consumed := True;
               end if;
            end if;
            if not Consumed then
               Advance (Stream, S);
            end if;
         end;
      end loop;
      Fail (Stream, S, Front_Syntax_Error);
   end Skip_Ghost_Body;

   procedure Append_Init_Byte
     (Stream : Token_Stream; S : in out Parser_State;
      Module : in out IR_Module; B : U8)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
   begin
      if Module.Init_Len = Max_Init_Bytes then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      Module.Init_Pool (Module.Init_Len) := B;
      Module.Init_Len := Module.Init_Len + 1;
   end Append_Init_Byte;

   procedure Append_Init_Value
     (Stream : Token_Stream; S : in out Parser_State;
      Module : in out IR_Module; Val : U32; Bytes : U32)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
   begin
      case Bytes is
         when 1 =>
            Append_Init_Byte (Stream, S, Module, U8 (Val and 16#FF#));
         when 2 =>
            Append_Init_Byte (Stream, S, Module, U8 (Shift_Right (Val, 8) and 16#FF#));
            Append_Init_Byte (Stream, S, Module, U8 (Val and 16#FF#));
         when 4 =>
            Append_Init_Byte (Stream, S, Module, U8 (Shift_Right (Val, 24) and 16#FF#));
            Append_Init_Byte (Stream, S, Module, U8 (Shift_Right (Val, 16) and 16#FF#));
            Append_Init_Byte (Stream, S, Module, U8 (Shift_Right (Val, 8) and 16#FF#));
            Append_Init_Byte (Stream, S, Module, U8 (Val and 16#FF#));
         when others =>
            Fail (Stream, S, Front_Type_Error);
      end case;
   end Append_Init_Value;

   procedure Declare_Global
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Name : Ident_Name; Kind : IR_Type;
      Is_Array : Boolean; Elements : Array_Length;
      Is_Record : Boolean; Record_Type : Type_Idx;
      Section : Section_Kind; Size_Bytes : U32; Align_Bytes : U32;
      Addr : U32; Is_Volatile : Boolean; Has_Init : Boolean;
      Init_Offset : Init_Len_T; Init_Size : Init_Len_T;
      Is_Const : Boolean := False)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
   begin
      if S.Global_Count = Max_Globals or else Module.Global_Count = Max_Globals then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      if Size_Bytes not in 1 .. 65_536
        or else Align_Bytes not in 1 | 2 | 4
        or else Addr mod Align_Bytes /= 0
        or else Addr > U32'Last - (Size_Bytes - 1)
        or else (if Has_Init then
                    Size_Bytes > U32 (Init_Len_T'Last)
                    or else Init_Size /= Init_Len_T (Size_Bytes)
                 else Init_Size /= 0)
      then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      declare
         GIdx : constant Global_Id := Module.Global_Count;
      begin
         Module.Globals (GIdx) :=
           (Section     => Section,
            Addr        => Addr,
            Size_Bytes  => Size_Bytes,
            Align_Bytes => Align_Bytes,
            Has_Init    => Has_Init,
            Init_Offset => Init_Offset,
            Init_Size   => Init_Size,
            Is_Volatile => Is_Volatile);
         Module.Global_Count := Module.Global_Count + 1;
         S.Globals (S.Global_Count) :=
           (Name        => Name,
            Kind        => Kind,
            Global_Idx  => GIdx,
            Is_Volatile => Is_Volatile,
            Is_Array    => Is_Array,
            Elements    => Elements,
            Is_Record   => Is_Record,
            Record_Type => Record_Type,
            Is_Const    => Is_Const);
         S.Global_Count := S.Global_Count + 1;
      end;
   end Declare_Global;

   procedure Parse_Static_Array_Aggregate
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Component : IR_Type; Elements : Array_Length)
   with Global => null, Post => S.Pos >= S.Pos'Old
   is
      Bytes : constant U32 := Storage_Bytes (Component);
      Val   : Expr_Val;
      Count : Natural := 0;
   begin
      if Elements = 0 then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Expect (Stream, S, Tok_LParen);
      if S.Err /= Front_OK then
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Kw_Others then
         Advance (Stream, S);
         Expect (Stream, S, Tok_Arrow);
         Parse_Static_Integer (Stream, S, Val);
         Expect (Stream, S, Tok_RParen);
         if S.Err /= Front_OK then
            return;
         end if;
         if not Can_Materialize (Val, Component, Implicit_Context => True) then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
         declare
            Imm : constant U32 := Integer_Immediate (Val.Const_Val, Component);
         begin
            for K in 0 .. Elements - 1 loop
               pragma Loop_Invariant (K <= Elements);
               pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
               Append_Init_Value (Stream, S, Module, Imm, Bytes);
               exit when S.Err /= Front_OK;
            end loop;
         end;
         return;
      end if;

      while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
         pragma Loop_Invariant (Count <= Natural (Elements));
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Start : constant Token_Index := S.Pos;
         begin
            Parse_Static_Integer (Stream, S, Val);
            if S.Err /= Front_OK then
               return;
            end if;
            if Count = Natural (Elements) then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            if not Can_Materialize (Val, Component, Implicit_Context => True) then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Append_Init_Value
              (Stream, S, Module, Integer_Immediate (Val.Const_Val, Component), Bytes);
            Count := Count + 1;
            exit when Cur_Tok (Stream, S).Kind /= Tok_Comma;
            Advance (Stream, S);
            exit when S.Pos <= Start;
         end;
      end loop;
      if S.Err /= Front_OK then
         return;
      end if;
      Expect (Stream, S, Tok_RParen);
      if Count /= Natural (Elements) then
         Fail (Stream, S, Front_Type_Error);
      end if;
   end Parse_Static_Array_Aggregate;

   procedure Parse_Static_Record_Aggregate
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Layout : Record_Layout)
   with Global => null, Post => S.Pos >= S.Pos'Old
   is
      Seen      : array (Field_Index) of Boolean := (others => False);
      Has_Others : Boolean := False;
      Word      : U32 := 0;
      F_Name    : Ident_Name;
      Field_I   : Natural;
      Val       : Expr_Val;
      Mask      : U32;
   begin
      if not Layout.Has_Rep or else Layout.Size not in 1 | 2 | 4 then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Expect (Stream, S, Tok_LParen);
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Tok_RParen
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Start : constant Token_Index := S.Pos;
         begin
            if Cur_Tok (Stream, S).Kind = Kw_Others then
               Advance (Stream, S);
               Expect (Stream, S, Tok_Arrow);
               Parse_Static_Integer (Stream, S, Val);
               if S.Err /= Front_OK then
                  return;
               end if;
               if Val.Const_Val /= 0 then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               Has_Others := True;
            else
               Parse_Qualified_Name (Stream, S, F_Name);
               Field_I := Layout.Count;
               for F in Field_Index loop
                  if F < Layout.Count and then Same_Ident (F_Name, Layout.Fields (F).Name) then
                     Field_I := F;
                  end if;
               end loop;
               if Field_I = Layout.Count then
                  Fail (Stream, S, Front_Undefined_Symbol);
                  return;
               end if;
               if Seen (Field_I) then
                  Fail (Stream, S, Front_Duplicate_Symbol);
                  return;
               end if;
               Expect (Stream, S, Tok_Arrow);
               Parse_Static_Integer (Stream, S, Val);
               if S.Err /= Front_OK then
                  return;
               end if;
               declare
                  Field : constant Record_Field := Layout.Fields (Field_I);
               begin
                  if Field.Bit_Width = 0 or else Field.Bit_Width > 32
                    or else Field.Bit_Offset > 32
                    or else Field.Bit_Width > 32 - Field.Bit_Offset
                    or else not Can_Materialize (Val, Field.Kind, Implicit_Context => True)
                  then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  Mask := (if Field.Bit_Width = 32 then 16#FFFF_FFFF#
                           else Shift_Left (U32'(1), Natural (Field.Bit_Width)) - 1);
                  Word := Word
                    or Shift_Left
                         (Integer_Immediate (Val.Const_Val, Field.Kind) and Mask,
                          Natural (Field.Bit_Offset));
                  Seen (Field_I) := True;
               end;
            end if;
            if Cur_Tok (Stream, S).Kind = Tok_Comma then
               Advance (Stream, S);
            else
               exit;
            end if;
            exit when S.Pos <= Start;
         end;
      end loop;
      if S.Err /= Front_OK then
         return;
      end if;
      Expect (Stream, S, Tok_RParen);
      if S.Err /= Front_OK then
         return;
      end if;
      if not Has_Others then
         for F in Field_Index loop
            if F < Layout.Count and then not Seen (F) then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
         end loop;
      end if;
      case Layout.Size is
         when 1 => Word := Word and 16#FF#;
         when 2 => Word := Word and 16#FFFF#;
         when others => null;
      end case;
      Append_Init_Value (Stream, S, Module, Word, Layout.Size);
   end Parse_Static_Record_Aggregate;


   procedure Parse_String_Array_Init
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Component : IR_Type; Elements : Array_Length)
   with Global => null, Post => S.Pos >= S.Pos'Old
   is
      Lit : constant Token := Cur_Tok (Stream, S);
   begin
      if Lit.Kind /= Tok_String_Lit or else Component /= Ty_U8 then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      if U32 (Lit.Ident.Len) > Elements then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      for I in 1 .. Lit.Ident.Len loop
         pragma Loop_Invariant (I <= Lit.Ident.Len);
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         Append_Init_Byte
           (Stream, S, Module, U8 (Character'Pos (Lit.Ident.Text (I))));
         exit when S.Err /= Front_OK;
      end loop;
      if S.Err /= Front_OK then
         return;
      end if;
      for I in Array_Length (U32 (Lit.Ident.Len) + 1) .. Elements loop
         pragma Loop_Invariant (I <= Elements);
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         Append_Init_Byte (Stream, S, Module, 0);
         exit when S.Err /= Front_OK;
      end loop;
      if S.Err = Front_OK then
         Advance (Stream, S);
      end if;
   end Parse_String_Array_Init;

   procedure Parse_Package_Obj_Decl
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module)
   is
      Name : Ident_Name;
      Decl_Name : Ident_Name;
      Info : Aspect_Info;
      Init_Off : Init_Len_T;
      All_Zero : Boolean;
      Start_Pos : constant Token_Index := S.Pos;
   begin
      Parse_Qualified_Name (Stream, S, Name);
      Qualify_Decl (Stream, S, Name, Decl_Name);
      Expect (Stream, S, Tok_Colon);
      if S.Err /= Front_OK then
         return;
      end if;

      if Cur_Tok (Stream, S).Kind = Kw_Constant then
         Advance (Stream, S);
         if Cur_Tok (Stream, S).Kind = Tok_Assign then
            declare
               V : Universal_Int;
            begin
               Advance (Stream, S);
               Parse_Const_Int (Stream, S, V);
               Parse_Aspects (Stream, S, Info);
               if S.Err = Front_OK
                 and then (Info.Has_Address or else Info.Has_Size or else Info.Is_Imported or else Info.Is_Volatile)
               then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               Expect (Stream, S, Tok_Semi);
               if not Info.Is_Ghost then
                  Add_Const (Stream, S, Decl_Name, Ty_U32, True, V);
               end if;
            end;
         else
            declare
               T_Name : Ident_Name;
               Found  : Boolean;
               CT     : IR_Type;
               Elements : Array_Length;
               TIdx   : Type_Idx;
               Layout : Record_Layout;
               V      : Expr_Val;
               Value  : Universal_Int;
               Size_B : U32;
               Align_B : U32;
            begin
               Parse_Qualified_Name (Stream, S, T_Name);
               Lookup_Type (S, T_Name, Found, CT, Elements, TIdx);
               if not Found then
                  Fail (Stream, S, Front_Undefined_Symbol);
                  return;
               end if;
               Layout := S.Types (TIdx).Layout;
               Expect (Stream, S, Tok_Assign);
               if Elements > 0 or else Layout.Count > 0 then
                  Init_Off := Module.Init_Len;
                  if Elements > 0 then
                     Size_B := Elements * Storage_Bytes (CT);
                     Align_B := Storage_Bytes (CT);
                     if Cur_Tok (Stream, S).Kind = Tok_String_Lit then
                        Parse_String_Array_Init (Stream, S, Module, CT, Elements);
                     else
                        Parse_Static_Array_Aggregate (Stream, S, Module, CT, Elements);
                     end if;
                  else
                     Size_B := Layout.Size;
                     Align_B := Layout.Alignment;
                     Parse_Static_Record_Aggregate (Stream, S, Module, Layout);
                  end if;
                  Parse_Aspects (Stream, S, Info);
                  if S.Err = Front_OK
                    and then (Info.Has_Address or else Info.Has_Size
                              or else Info.Is_Imported or else Info.Is_Volatile)
                  then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  Expect (Stream, S, Tok_Semi);
                  if S.Err /= Front_OK then
                     return;
                  end if;
                  if Size_B > U32 (Init_Len_T'Last) then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  if not Info.Is_Ghost then
                     Declare_Global
                       (Stream, S, Module, Decl_Name, CT,
                        Is_Array => Elements > 0, Elements => Elements,
                        Is_Record => Layout.Count > 0, Record_Type => TIdx,
                        Section => Sec_Rodata, Size_Bytes => Size_B, Align_Bytes => Align_B,
                        Addr => 0, Is_Volatile => False,
                        Has_Init => True, Init_Offset => Init_Off,
                        Init_Size => Init_Len_T (Size_B), Is_Const => True);
                                 end if;
               else
                  Parse_Static_Integer (Stream, S, V);
                  if not Can_Materialize (V, CT, Implicit_Context => True) then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  Parse_Aspects (Stream, S, Info);
                  if S.Err = Front_OK
                    and then (Info.Has_Address or else Info.Has_Size or else Info.Is_Imported or else Info.Is_Volatile)
                  then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  Expect (Stream, S, Tok_Semi);
                  Value := (if CT = Ty_I32 then V.Const_Val
                            else Universal_Int (Integer_Immediate (V.Const_Val, CT)));
                  if not Info.Is_Ghost then
                     Add_Const (Stream, S, Decl_Name, CT, False, Value);
                  end if;
               end if;
            end;
         end if;
      else
         declare
            T_Name : Ident_Name;
            Found  : Boolean;
            GT     : IR_Type;
            Elements : Array_Length;
            TIdx   : Type_Idx;
            Layout : Record_Layout;
            Size_B : U32;
            Align_B : U32;
            Section : Section_Kind;
            Has_Init : Boolean;
            Val    : Expr_Val;
         begin
            Parse_Qualified_Name (Stream, S, T_Name);
            Lookup_Type (S, T_Name, Found, GT, Elements, TIdx);
            if not Found then
               Fail (Stream, S, Front_Undefined_Symbol);
               return;
            end if;
            Layout := S.Types (TIdx).Layout;
            Parse_Aspects (Stream, S, Info);
            if S.Err /= Front_OK then
               return;
            end if;

            if Info.Has_Address or else Info.Is_Imported or else Info.Is_Volatile then
               --  Imported volatile MMIO object: scalar, fixed array or
               --  representation-clause record at an explicit address.
               Expect (Stream, S, Tok_Semi);
               if S.Err /= Front_OK then
                  return;
               end if;
               if Info.Is_Ghost then
                  return;
               end if;
               if not Info.Has_Address or else not Info.Is_Imported or else not Info.Is_Volatile
                 or else Info.Has_Size
               then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               if Elements > 0 then
                  Size_B  := Elements * Storage_Bytes (GT);
                  Align_B := Storage_Bytes (GT);
               elsif Layout.Count > 0 then
                  Size_B  := Layout.Size;
                  Align_B := Layout.Alignment;
               else
                  Size_B  := Storage_Bytes (GT);
                  Align_B := Storage_Bytes (GT);
               end if;
               if Size_B not in 1 .. 65_536 or else Align_B not in 1 | 2 | 4 then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               if Info.Addr mod Align_B /= 0 then
                  Fail (Stream, S, Front_Type_Error);
                  return;
               end if;
               Declare_Global
                 (Stream, S, Module, Decl_Name, GT,
                  Is_Array => Elements > 0, Elements => Elements,
                  Is_Record => Layout.Count > 0, Record_Type => TIdx,
                  Section => Sec_Data, Size_Bytes => Size_B, Align_Bytes => Align_B,
                  Addr => Info.Addr, Is_Volatile => True,
                  Has_Init => False, Init_Offset => 0, Init_Size => 0);
               return;
            end if;

            if Info.Has_Size then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            if Elements > 0 then
               Size_B  := Elements * Storage_Bytes (GT);
               Align_B := Storage_Bytes (GT);
            elsif Layout.Count > 0 then
               Size_B  := Layout.Size;
               Align_B := Layout.Alignment;
            else
               Size_B  := Storage_Bytes (GT);
               Align_B := Storage_Bytes (GT);
            end if;

            Init_Off := Module.Init_Len;
            if Cur_Tok (Stream, S).Kind = Tok_Assign then
               Advance (Stream, S);
               if Elements > 0 then
                  Parse_Static_Array_Aggregate (Stream, S, Module, GT, Elements);
               elsif Layout.Count > 0 then
                  Parse_Static_Record_Aggregate (Stream, S, Module, Layout);
               else
                  Parse_Static_Integer (Stream, S, Val);
                  if S.Err /= Front_OK then
                     return;
                  end if;
                  if not Can_Materialize (Val, GT, Implicit_Context => True) then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  if Val.Const_Val /= 0 then
                     Append_Init_Value
                       (Stream, S, Module, Integer_Immediate (Val.Const_Val, GT),
                        Storage_Bytes (GT));
                  end if;
               end if;
               Parse_Aspects (Stream, S, Info);
               if S.Err /= Front_OK then
                  return;
               end if;
            end if;

            --  The all-zero decision is derived from the bytes actually
            --  appended to the initializer pool, so the static aggregate
            --  parsers need no extra hint output parameter.
            All_Zero := True;
            for K in Init_Index loop
               pragma Loop_Invariant (K <= Init_Index'Last);
               if K >= Init_Off and then K < Module.Init_Len then
                  if Module.Init_Pool (K) /= 0 then
                     All_Zero := False;
                  end if;
               end if;
            end loop;

            Expect (Stream, S, Tok_Semi);
            if S.Err /= Front_OK then
               return;
            end if;
            if Info.Is_Ghost then
               Module.Init_Len := Init_Off;
               return;
            end if;
            if Info.Has_Address or else Info.Has_Size or else Info.Is_Imported or else Info.Is_Volatile then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;

            if All_Zero then
               Module.Init_Len := Init_Off;
               Section  := Sec_Bss;
               Has_Init := False;
            else
               if Size_B > U32 (Init_Len_T'Last) then
                  Fail (Stream, S, Front_Limit_Exceeded);
                  return;
               end if;
               Section  := Sec_Data;
               Has_Init := True;
            end if;
            Declare_Global
              (Stream, S, Module, Decl_Name, GT,
               Is_Array => Elements > 0, Elements => Elements,
               Is_Record => Layout.Count > 0, Record_Type => TIdx,
               Section => Section, Size_Bytes => Size_B, Align_Bytes => Align_B,
               Addr => 0, Is_Volatile => False,
               Has_Init => Has_Init, Init_Offset => Init_Off,
               Init_Size => (if Has_Init then Init_Len_T (Size_B) else 0));
         end;
      end if;
      pragma Assert (S.Pos >= Start_Pos);
   end Parse_Package_Obj_Decl;

end Rujitsu_Front_State;
