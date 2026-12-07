with Rujitsu_Types;       use Rujitsu_Types;
with Rujitsu_Front_State; use Rujitsu_Front_State;

package body Rujitsu_Front_Lower with SPARK_Mode is

   procedure Parse_Expr
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old;

   function Record_Backing_Type (Layout : Record_Layout) return IR_Type is
     (if Layout.Size = 1 then Ty_U8
      elsif Layout.Size = 2 then Ty_U16
      else Ty_U32);

   function Field_Mask (Bits : U32) return U32 is
     (if Bits >= 32 then 16#FFFF_FFFF#
      elsif Bits = 0 then 0
      else Shift_Left (U32'(1), Natural (Bits)) - 1);

   procedure Emit_Addr_Offset
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Base : VReg_Id; Off : U32; Dst : out VReg_Id)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
   begin
      if Off = 0 then
         Dst := Base;
         return;
      end if;
      declare
         Idx_R : VReg_Id;
      begin
         Alloc_VReg (Stream, S, Module, Ty_U32, Idx_R);
         Emit_IR (Stream, S, Module, Make_Const (Idx_R, Off));
         Alloc_VReg (Stream, S, Module, Ty_Addr32, Dst);
         Emit_IR (Stream, S, Module, Make_Ptr_Add (Dst, Base, Idx_R));
      end;
   end Emit_Addr_Offset;

   procedure Emit_Record_Field_Read
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Base : VReg_Id; Layout : Record_Layout; Field : Record_Field;
      Is_Volatile : Boolean; Res : out Expr_Val)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
      Back  : constant IR_Type  := Record_Backing_Type (Layout);
      Word, Wide, Shifted, Masked : VReg_Id;
   begin
      Res := (others => <>);
      if Field.Bit_Width = 0 or else Field.Bit_Width > 32 or else Field.Bit_Offset > 31
        or else Field.Bit_Width > 32 - Field.Bit_Offset
      then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Alloc_VReg (Stream, S, Module, Back, Word);
      Emit_IR (Stream, S, Module, Make_Load (Word, Storage_Width (Back), Base, Is_Volatile));
      if Back = Ty_U8 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Wide);
         Emit_IR (Stream, S, Module, Make_Cast (Wide, Cast_ZExt8, Word));
      elsif Back = Ty_U16 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Wide);
         Emit_IR (Stream, S, Module, Make_Cast (Wide, Cast_ZExt16, Word));
      else
         Wide := Word;
      end if;

      if Field.Bit_Offset > 0 then
         declare
            Shift_R : VReg_Id;
         begin
            Alloc_VReg (Stream, S, Module, Ty_U32, Shift_R);
            Emit_IR (Stream, S, Module, Make_Const (Shift_R, Field.Bit_Offset));
            Alloc_VReg (Stream, S, Module, Ty_U32, Shifted);
            Emit_IR (Stream, S, Module, Make_BinOp (Shifted, Bin_Lshr, Wide, Shift_R));
         end;
      else
         Shifted := Wide;
      end if;
      if Field.Bit_Width < 32 then
         declare
            Mask_R : VReg_Id;
         begin
            Alloc_VReg (Stream, S, Module, Ty_U32, Mask_R);
            Emit_IR (Stream, S, Module, Make_Const (Mask_R, Field_Mask (Field.Bit_Width)));
            Alloc_VReg (Stream, S, Module, Ty_U32, Masked);
            Emit_IR (Stream, S, Module, Make_BinOp (Masked, Bin_And, Shifted, Mask_R));
         end;
      else
         Masked := Shifted;
      end if;

      case Field.Kind is
         when Ty_U8 =>
            declare
               Trunc : VReg_Id;
            begin
               Alloc_VReg (Stream, S, Module, Ty_U8, Trunc);
               Emit_IR (Stream, S, Module, Make_Cast (Trunc, Cast_Trunc8, Masked));
               Res := (Reg => Trunc, Kind => Ty_U8, others => <>);
            end;
         when Ty_U16 =>
            declare
               Trunc : VReg_Id;
            begin
               Alloc_VReg (Stream, S, Module, Ty_U16, Trunc);
               Emit_IR (Stream, S, Module, Make_Cast (Trunc, Cast_Trunc16, Masked));
               Res := (Reg => Trunc, Kind => Ty_U16, others => <>);
            end;
         when Ty_U32 =>
            Res := (Reg => Masked, Kind => Ty_U32, others => <>);
         when others =>
            Fail (Stream, S, Front_Type_Error);
      end case;
   end Emit_Record_Field_Read;

   procedure Emit_Record_Field_Write
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Base : VReg_Id; Layout : Record_Layout; Field : Record_Field;
      Val : VReg_Id; Is_Volatile : Boolean)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
      Back : constant IR_Type := Record_Backing_Type (Layout);
      Word, Wide, Val_Wide, Result_R : VReg_Id;
      Mask : U32;
   begin
      if Field.Bit_Width = 0 or else Field.Bit_Width > 32 or else Field.Bit_Offset > 31
        or else Field.Bit_Width > 32 - Field.Bit_Offset
      then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Widen_To_ALU (Stream, S, Module, Val, Field.Kind, Val_Wide);
      if Field.Bit_Width = 32 then
         --  A full-width field replaces the whole backing word.
         if Back = Ty_U8 then
            Alloc_VReg (Stream, S, Module, Ty_U8, Result_R);
            Emit_IR (Stream, S, Module, Make_Cast (Result_R, Cast_Trunc8, Val_Wide));
         elsif Back = Ty_U16 then
            Alloc_VReg (Stream, S, Module, Ty_U16, Result_R);
            Emit_IR (Stream, S, Module, Make_Cast (Result_R, Cast_Trunc16, Val_Wide));
         else
            Result_R := Val_Wide;
         end if;
         Emit_IR
           (Stream, S, Module,
            Make_Store (Storage_Width (Back), Base, Result_R, Is_Volatile));
         return;
      end if;

      Alloc_VReg (Stream, S, Module, Back, Word);
      Emit_IR (Stream, S, Module, Make_Load (Word, Storage_Width (Back), Base, Is_Volatile));
      if Back = Ty_U8 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Wide);
         Emit_IR (Stream, S, Module, Make_Cast (Wide, Cast_ZExt8, Word));
      elsif Back = Ty_U16 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Wide);
         Emit_IR (Stream, S, Module, Make_Cast (Wide, Cast_ZExt16, Word));
      else
         Wide := Word;
      end if;

      Mask := Field_Mask (Field.Bit_Width);
      declare
         Mask_R, Not_R, Clear_R, Val_Mask_R,
         Shift_R, Shifted_R, Merged : VReg_Id;
      begin
         Alloc_VReg (Stream, S, Module, Ty_U32, Mask_R);
         Emit_IR (Stream, S, Module, Make_Const (Mask_R, Mask));
         Alloc_VReg (Stream, S, Module, Ty_U32, Val_Mask_R);
         Emit_IR (Stream, S, Module, Make_BinOp (Val_Mask_R, Bin_And, Val_Wide, Mask_R));

         Alloc_VReg (Stream, S, Module, Ty_U32, Not_R);
         Emit_IR
           (Stream, S, Module,
            Make_Const (Not_R, not Shift_Left (Mask, Natural (Field.Bit_Offset))));
         Alloc_VReg (Stream, S, Module, Ty_U32, Clear_R);
         Emit_IR (Stream, S, Module, Make_BinOp (Clear_R, Bin_And, Wide, Not_R));

         if Field.Bit_Offset > 0 then
            Alloc_VReg (Stream, S, Module, Ty_U32, Shift_R);
            Emit_IR (Stream, S, Module, Make_Const (Shift_R, Field.Bit_Offset));
            Alloc_VReg (Stream, S, Module, Ty_U32, Shifted_R);
            Emit_IR (Stream, S, Module, Make_BinOp (Shifted_R, Bin_Shl, Val_Mask_R, Shift_R));
         else
            Shifted_R := Val_Mask_R;
         end if;
         Alloc_VReg (Stream, S, Module, Ty_U32, Merged);
         Emit_IR (Stream, S, Module, Make_BinOp (Merged, Bin_Or, Clear_R, Shifted_R));

         if Back = Ty_U8 then
            Alloc_VReg (Stream, S, Module, Ty_U8, Result_R);
            Emit_IR (Stream, S, Module, Make_Cast (Result_R, Cast_Trunc8, Merged));
         elsif Back = Ty_U16 then
            Alloc_VReg (Stream, S, Module, Ty_U16, Result_R);
            Emit_IR (Stream, S, Module, Make_Cast (Result_R, Cast_Trunc16, Merged));
         else
            Result_R := Merged;
         end if;
         Emit_IR
           (Stream, S, Module,
            Make_Store (Storage_Width (Back), Base, Result_R, Is_Volatile));
      end;
   end Emit_Record_Field_Write;

   procedure Emit_Record_Zero
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Base : VReg_Id; Layout : Record_Layout)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
   begin
      if Layout.Has_Rep then
         declare
            Back : constant IR_Type := Record_Backing_Type (Layout);
            Zero_R : VReg_Id;
         begin
            Alloc_VReg (Stream, S, Module, Back, Zero_R);
            Emit_IR (Stream, S, Module, Make_Const (Zero_R, 0));
            Emit_IR
              (Stream, S, Module,
               Make_Store (Storage_Width (Back), Base, Zero_R));
         end;
      else
         for F in Field_Index loop
            if F < Layout.Count then
               declare
                  Field : Record_Field renames Layout.Fields (F);
                  Addr, Zero_R : VReg_Id;
               begin
                  Emit_Addr_Offset (Stream, S, Module, Base, Field.Offset, Addr);
                  Alloc_VReg (Stream, S, Module, Field.Kind, Zero_R);
                  Emit_IR (Stream, S, Module, Make_Const (Zero_R, 0));
                  Emit_IR
                    (Stream, S, Module,
                     Make_Store (Storage_Width (Field.Kind), Addr, Zero_R));
               end;
            end if;
         end loop;
      end if;
   end Emit_Record_Zero;

   procedure Emit_Record_Field_Store
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Base : VReg_Id; Layout : Record_Layout; Field : Record_Field;
      Val : VReg_Id; Is_Volatile : Boolean)
   with Global => null, Post => S.Pos = S.Pos'Old
   is
   begin
      if Field.Bit_Width > 0 then
         Emit_Record_Field_Write (Stream, S, Module, Base, Layout, Field, Val, Is_Volatile);
      else
         declare
            Addr : VReg_Id;
         begin
            Emit_Addr_Offset (Stream, S, Module, Base, Field.Offset, Addr);
            Emit_IR
              (Stream, S, Module,
               Make_Store (Storage_Width (Field.Kind), Addr, Val, Is_Volatile));
         end;
      end if;
   end Emit_Record_Field_Store;

   function Shift_Operator (Name : Ident_Name) return BinOp_Kind is
      Text : constant String := Name.Text (1 .. Name.Len);
   begin
      if Text = "SHIFT_LEFT" or else Text = "INTERFACES.SHIFT_LEFT" then
         return Bin_Shl;
      elsif Text = "SHIFT_RIGHT" or else Text = "INTERFACES.SHIFT_RIGHT" then
         return Bin_Lshr;
      elsif Text = "SHIFT_RIGHT_ARITHMETIC" or else Text = "INTERFACES.SHIFT_RIGHT_ARITHMETIC" then
         return Bin_Ashr;
      else
         return Bin_Add;
      end if;
   end Shift_Operator;

   type Mem_Read_Kind is (Mem_Read_None, Mem_Read_U8, Mem_Read_U16, Mem_Read_U32);
   type Mem_Write_Kind is (Mem_Write_None, Mem_Write_U8, Mem_Write_U16, Mem_Write_U32, Mem_Barrier);

   function Match_Mem_Read (S : Parser_State; Name : Ident_Name) return Mem_Read_Kind is
      Text : constant String := Name.Text (1 .. Name.Len);
   begin
      if Has_With (S, Make_Ident ("RUJITSU_MEM")) then
         if Text = "RUJITSU_MEM.READ_U8" then
            return Mem_Read_U8;
         elsif Text = "RUJITSU_MEM.READ_U16" then
            return Mem_Read_U16;
         elsif Text = "RUJITSU_MEM.READ_U32" then
            return Mem_Read_U32;
         end if;
      end if;
      if Has_Use (S, Make_Ident ("RUJITSU_MEM")) then
         if Text = "READ_U8" then
            return Mem_Read_U8;
         elsif Text = "READ_U16" then
            return Mem_Read_U16;
         elsif Text = "READ_U32" then
            return Mem_Read_U32;
         end if;
      end if;
      return Mem_Read_None;
   end Match_Mem_Read;

   function Match_Mem_Stmt (S : Parser_State; Name : Ident_Name) return Mem_Write_Kind is
      Text : constant String := Name.Text (1 .. Name.Len);
   begin
      if Has_With (S, Make_Ident ("RUJITSU_MEM")) then
         if Text = "RUJITSU_MEM.WRITE_U8" then
            return Mem_Write_U8;
         elsif Text = "RUJITSU_MEM.WRITE_U16" then
            return Mem_Write_U16;
         elsif Text = "RUJITSU_MEM.WRITE_U32" then
            return Mem_Write_U32;
         elsif Text = "RUJITSU_MEM.BARRIER_MMIO" then
            return Mem_Barrier;
         end if;
      end if;
      if Has_Use (S, Make_Ident ("RUJITSU_MEM")) then
         if Text = "WRITE_U8" then
            return Mem_Write_U8;
         elsif Text = "WRITE_U16" then
            return Mem_Write_U16;
         elsif Text = "WRITE_U32" then
            return Mem_Write_U32;
         elsif Text = "BARRIER_MMIO" then
            return Mem_Barrier;
         end if;
      end if;
      return Mem_Write_None;
   end Match_Mem_Stmt;

   procedure Emit_Ada_Shift
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Op     : BinOp_Kind;
      L, R   : Expr_Val;
      Res    : out Expr_Val)
   is
      Src     : VReg_Id := L.Reg;
      Tmp, Out_Reg, Limit, Within : VReg_Id;
      Shift_BB, Wide_BB, Join_BB : Block_Id;
      ALU_Type : constant IR_Type := (if Op = Bin_Ashr then Ty_I32 else Ty_U32);
   begin
      Res := (others => <>);
      if L.Kind not in Ty_U8 | Ty_U16 | Ty_U32
        and then (L.Kind /= Ty_I32 or else Op /= Bin_Ashr)
      then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;

      if Op = Bin_Ashr and then L.Kind /= Ty_I32 then
         Alloc_VReg (Stream, S, Module, Ty_I32, Src);
         Emit_IR
           (Stream, S, Module,
            Make_Cast (Src,
                       (case L.Kind is
                           when Ty_U8 => Cast_SExt8,
                           when Ty_U16 => Cast_SExt16,
                           when others => Cast_Bitcast32),
                       L.Reg));
      elsif Op /= Bin_Ashr then
         Widen_To_ALU (Stream, S, Module, L.Reg, L.Kind, Src);
      end if;
      Alloc_VReg (Stream, S, Module, ALU_Type, Tmp);
      Alloc_VReg (Stream, S, Module, Ty_U32, Limit);
      Emit_IR (Stream, S, Module, Make_Const (Limit, 31));
      Alloc_VReg (Stream, S, Module, Ty_Bool, Within);
      Emit_IR (Stream, S, Module, Make_Cmp (Within, Cmp_ULe, R.Reg, Limit));
      Alloc_Block (Stream, S, Module, Shift_BB);
      Alloc_Block (Stream, S, Module, Wide_BB);
      Alloc_Block (Stream, S, Module, Join_BB);
      Close_BB (S, Module, Make_Branch (Within, Shift_BB, Wide_BB));

      Switch_BB (S, Shift_BB);
      Emit_IR (Stream, S, Module, Make_BinOp (Tmp, Op, Src, R.Reg));
      Close_BB (S, Module, Make_Jump (Join_BB));

      Switch_BB (S, Wide_BB);
      --  Ada discards all original bits for a shift of 32 or more.
      if Op = Bin_Ashr then
         Emit_IR (Stream, S, Module, Make_BinOp (Tmp, Op, Src, Limit));
      else
         Emit_IR (Stream, S, Module, Make_Const (Tmp, 0));
      end if;
      Close_BB (S, Module, Make_Jump (Join_BB));

      Switch_BB (S, Join_BB);
      if Op = Bin_Ashr and then L.Kind = Ty_U32 then
         Alloc_VReg (Stream, S, Module, Ty_U32, Out_Reg);
         Emit_IR (Stream, S, Module, Make_Cast (Out_Reg, Cast_Bitcast32, Tmp));
      else
         Narrow_From_ALU (Stream, S, Module, Tmp, L.Kind, Out_Reg);
      end if;
      Res := (Reg => Out_Reg, Kind => L.Kind, others => <>);
   end Emit_Ada_Shift;

   procedure Parse_Array_Element
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Local  : Local_Entry;
      Depth  : Depth_T;
      Addr   : out VReg_Id)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Index            : Expr_Val;
      Base, Size, Offs : VReg_Id;
      Bytes            : constant U32 := Storage_Bytes (Local.Kind);
   begin
      Addr := 0;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      Expect (Stream, S, Tok_LParen);
      Parse_Expr (Stream, S, Module, Depth - 1, Index);
      Expect (Stream, S, Tok_RParen);
      if Index.Kind /= Ty_I32 and then not Index.Is_Universal then
         if Index.Kind in Ty_U8 | Ty_U16 | Ty_U32 | Ty_Addr32 then
            declare
               Idx : constant Expr_Val := Index;
            begin
               Emit_Explicit_Cast (Stream, S, Module, Idx, Ty_I32, Index);
            end;
         else
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
      else
         Coerce_To_Type (Stream, S, Module, Index, Ty_I32);
      end if;
      if S.Err /= Front_OK then
         return;
      end if;
      Offs := Index.Reg;
      if Bytes > 1 then
         Alloc_VReg (Stream, S, Module, Ty_I32, Size);
         Emit_IR (Stream, S, Module, Make_Const (Size, Bytes));
         Alloc_VReg (Stream, S, Module, Ty_I32, Offs);
         Emit_IR (Stream, S, Module, Make_BinOp (Offs, Bin_Mul, Index.Reg, Size));
      end if;
      Alloc_VReg (Stream, S, Module, Ty_Addr32, Base);
      Emit_IR (Stream, S, Module, Make_Frame_Addr (Base, Local.Slot));
      Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
      Emit_IR (Stream, S, Module, Make_Ptr_Add (Addr, Base, Offs));
   end Parse_Array_Element;

   procedure Parse_Indexed_Global
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Sym : Global_Sym; Depth : Depth_T; Addr : out VReg_Id)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Index            : Expr_Val;
      Base, Size, Offs : VReg_Id;
      Bytes            : constant U32 := Storage_Bytes (Sym.Kind);
   begin
      Addr := 0;
      if not Sym.Is_Array then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      Expect (Stream, S, Tok_LParen);
      Parse_Expr (Stream, S, Module, Depth - 1, Index);
      Expect (Stream, S, Tok_RParen);
      if S.Err /= Front_OK then
         return;
      end if;
      if Index.Kind /= Ty_I32 and then not Index.Is_Universal then
         if Index.Kind in Ty_U8 | Ty_U16 | Ty_U32 | Ty_Addr32 then
            declare
               Idx : constant Expr_Val := Index;
            begin
               Emit_Explicit_Cast (Stream, S, Module, Idx, Ty_I32, Index);
            end;
         else
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
      else
         Coerce_To_Type (Stream, S, Module, Index, Ty_I32);
      end if;
      if S.Err /= Front_OK then
         return;
      end if;
      Offs := Index.Reg;
      if Bytes > 1 then
         Alloc_VReg (Stream, S, Module, Ty_I32, Size);
         Emit_IR (Stream, S, Module, Make_Const (Size, Bytes));
         Alloc_VReg (Stream, S, Module, Ty_I32, Offs);
         Emit_IR (Stream, S, Module, Make_BinOp (Offs, Bin_Mul, Index.Reg, Size));
      end if;
      Alloc_VReg (Stream, S, Module, Ty_Addr32, Base);
      Emit_IR (Stream, S, Module, Make_Global_Addr (Base, Sym.Global_Idx, 0));
      Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
      Emit_IR (Stream, S, Module, Make_Ptr_Add (Addr, Base, Offs));
   end Parse_Indexed_Global;

   procedure Parse_Lvalue_Address
     (Stream    : Token_Stream;
      S         : in out Parser_State;
      Module    : in out IR_Module;
      Depth     : Depth_T;
      Addr      : out VReg_Id;
      Copy_Reg  : out VReg_Id;
      Copy_Kind : out IR_Type;
      Has_Copy  : out Boolean)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Name : Ident_Name;
   begin
      Addr      := 0;
      Copy_Reg  := 0;
      Copy_Kind := Ty_U32;
      Has_Copy  := False;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      if Cur_Tok (Stream, S).Kind /= Tok_Ident then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;
      Parse_Qualified_Name (Stream, S, Name);
      if S.Err /= Front_OK then
         return;
      end if;

      declare
         Found  : Boolean;
         Loc    : Local_Entry;
         Field  : Record_Field;
      begin
         Lookup_Record_Field (S, Name, Found, Loc, Field);
         if Found then
            if Field.Bit_Width > 0 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
            Emit_IR (Stream, S, Module, Make_Frame_Addr (Addr, Loc.Slot, Field.Offset));
            if Cur_Tok (Stream, S).Kind not in Tok_Comma | Tok_RParen then
               Fail (Stream, S, Front_Type_Error);
            end if;
            return;
         end if;
      end;

      declare
         Found : Boolean;
         Loc   : Local_Entry;
      begin
         Lookup_Local (S, Name, Found, Loc);
         if Found then
            if Loc.Is_Out_Param then
               Addr := Loc.VReg;
            elsif Loc.Is_Array then
               Parse_Array_Element (Stream, S, Module, Loc, Depth - 1, Addr);
            elsif Loc.Is_Record then
               Fail (Stream, S, Front_Type_Error);
               return;
            elsif Loc.Is_Const then
               Fail (Stream, S, Front_Type_Error);
               return;
            else
               declare
                  Fi : constant Func_Id := S.Cur_Func;
                  Slot_Index : Slot_Id;
               begin
                  if Module.Funcs (Fi).Slot_Count = Max_Slots then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  Slot_Index := Module.Funcs (Fi).Slot_Count;
                  Module.Funcs (Fi).Slots (Slot_Index) :=
                    (Size_Bytes => Storage_Bytes (Loc.Kind),
                     Align_Bytes => Storage_Bytes (Loc.Kind));
                  Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                  Emit_IR
                    (Stream, S, Module,
                     Make_Frame_Addr (Addr, Slot_Index, 0));
                  Emit_IR
                    (Stream, S, Module,
                     Make_Store (Storage_Width (Loc.Kind), Addr, Loc.VReg));
                  Module.Funcs (Fi).Slot_Count := Slot_Index + 1;
                  Copy_Reg  := Loc.VReg;
                  Copy_Kind := Loc.Kind;
                  Has_Copy  := True;
               end;
            end if;
            if Cur_Tok (Stream, S).Kind not in Tok_Comma | Tok_RParen then
               Fail (Stream, S, Front_Type_Error);
            end if;
            return;
         end if;
      end;

      declare
         Found : Boolean;
         Sym   : Global_Sym;
         Field : Record_Field;
      begin
         Lookup_Global_Record_Field (S, Name, Found, Sym, Field);
         if Found then
            if Field.Bit_Width > 0 or else Sym.Is_Const or else Sym.Is_Volatile then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
            Emit_IR
              (Stream, S, Module,
               Make_Global_Addr (Addr, Sym.Global_Idx, Field.Offset));
            if Cur_Tok (Stream, S).Kind not in Tok_Comma | Tok_RParen then
               Fail (Stream, S, Front_Type_Error);
            end if;
            return;
         end if;
      end;

      declare
         Found : Boolean;
         Sym   : Global_Sym;
      begin
         Lookup_Global (S, Name, Found, Sym);
         if not Found then
            Fail (Stream, S, Front_Undefined_Symbol);
            return;
         end if;
         if Sym.Is_Const or else Sym.Is_Volatile then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
         if Sym.Is_Array then
            if Cur_Tok (Stream, S).Kind /= Tok_LParen then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Parse_Indexed_Global (Stream, S, Module, Sym, Depth - 1, Addr);
         elsif Sym.Is_Record then
            Fail (Stream, S, Front_Type_Error);
            return;
         else
            Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
            Emit_IR (Stream, S, Module, Make_Global_Addr (Addr, Sym.Global_Idx, 0));
         end if;
         if S.Err = Front_OK
           and then Cur_Tok (Stream, S).Kind not in Tok_Comma | Tok_RParen
         then
            Fail (Stream, S, Front_Type_Error);
         end if;
      end;
   end Parse_Lvalue_Address;

   procedure Parse_Actual_Argument
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Callee : Func_Id; Index : Param_Index; Depth : Depth_T;
      Arg : out VReg_Id;
      Copy_Reg : out VReg_Id; Copy_Kind : out IR_Type; Has_Copy : out Boolean)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Start_Pos : constant Token_Index := S.Pos;
   begin
      Arg       := 0;
      Copy_Reg  := 0;
      Copy_Kind := Ty_U32;
      Has_Copy  := False;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      if S.Funcs (Callee).Param_Modes (Index) = Param_In then
         declare
            A_Val : Expr_Val;
         begin
            Parse_Expr (Stream, S, Module, Depth - 1, A_Val);
            Coerce_To_Type (Stream, S, Module, A_Val, S.Funcs (Callee).Param_Types (Index));
            Arg := A_Val.Reg;
         end;
      else
         Parse_Lvalue_Address
           (Stream, S, Module, Depth - 1, Arg, Copy_Reg, Copy_Kind, Has_Copy);
      end if;
      pragma Assert (S.Pos >= Start_Pos);
   end Parse_Actual_Argument;

   procedure Parse_Primary
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      declare
         T : constant Token := Cur_Tok (Stream, S);
      begin
         if T.Kind = Tok_Forbidden or else T.Kind = Kw_New then
            Fail (Stream, S, Front_Forbidden_Construct);
            return;
         elsif T.Kind = Tok_Int_Lit then
            Advance (Stream, S);
            Res := Universal_Value (Universal_Int (T.Int_Val));
         elsif T.Kind = Kw_True or else T.Kind = Kw_False then
            declare
               R : VReg_Id;
            begin
               Advance (Stream, S);
               Alloc_VReg (Stream, S, Module, Ty_Bool, R);
               Emit_IR (Stream, S, Module, Make_Const (R, (if T.Kind = Kw_True then 1 else 0)));
               Res := (Reg => R, Kind => Ty_Bool, others => <>);
            end;
         elsif T.Kind = Tok_LParen then
            Advance (Stream, S);
            Parse_Expr (Stream, S, Module, Depth - 1, Res);
            Expect (Stream, S, Tok_RParen);
         elsif T.Kind = Tok_Ident then
            declare
               Name     : Ident_Name;
               Declared : Boolean;
               F_Id     : Func_Id;
               Op       : BinOp_Kind;
            begin
               Parse_Qualified_Name (Stream, S, Name);
               if S.Err /= Front_OK then
                  return;
               end if;

               declare
                  Found : Boolean;
                  Loc   : Local_Entry;
                  Field : Record_Field;
                  Addr, Loaded : VReg_Id;
               begin
                  Lookup_Record_Field (S, Name, Found, Loc, Field);
                  if Found then
                     if S.Types (Loc.Record_Type).Layout.Has_Rep then
                        declare
                           Layout_C : constant Record_Layout := S.Types (Loc.Record_Type).Layout;
                        begin
                           Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                           Emit_IR (Stream, S, Module, Make_Frame_Addr (Addr, Loc.Slot, 0));
                           Emit_Record_Field_Read
                             (Stream, S, Module, Addr, Layout_C, Field, False, Res);
                        end;
                     else
                        Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                        Emit_IR (Stream, S, Module, Make_Frame_Addr (Addr, Loc.Slot, Field.Offset));
                        Alloc_VReg (Stream, S, Module, Field.Kind, Loaded);
                        Emit_IR (Stream, S, Module, Make_Load (Loaded, Storage_Width (Field.Kind), Addr));
                        Res := (Reg => Loaded, Kind => Field.Kind, others => <>);
                     end if;
                     return;
                  end if;
               end;

               declare
                  Found : Boolean;
                  Loc   : Local_Entry;
                  Addr, Loaded : VReg_Id;
               begin
                  Lookup_Local (S, Name, Found, Loc);
                  if Found then
                     if Loc.Is_Out_Param then
                        Alloc_VReg (Stream, S, Module, Loc.Target_Kind, Loaded);
                        Emit_IR
                          (Stream, S, Module,
                           Make_Load (Loaded, Storage_Width (Loc.Target_Kind), Loc.VReg));
                        Res := (Reg => Loaded, Kind => Loc.Target_Kind, others => <>);
                        return;
                     elsif Loc.Is_Record then
                        Fail (Stream, S, Front_Forbidden_Construct);
                        return;
                     elsif Loc.Is_Array then
                        Parse_Array_Element (Stream, S, Module, Loc, Depth - 1, Addr);
                        Alloc_VReg (Stream, S, Module, Loc.Kind, Loaded);
                        Emit_IR (Stream, S, Module, Make_Load (Loaded, Storage_Width (Loc.Kind), Addr));
                     else
                        Loaded := Loc.VReg;
                     end if;
                     Res := (Reg => Loaded, Kind => Loc.Kind, others => <>);
                     return;
                  end if;
               end;

               Lookup_Func (S, Name, Declared, F_Id);
               Op := Shift_Operator (Name);
               if not Declared
                 and then Op in Bin_Shl | Bin_Lshr | Bin_Ashr
                 and then Cur_Tok (Stream, S).Kind = Tok_LParen
               then
                  declare
                     L_Val, R_Val, Cast_R : Expr_Val;
                  begin
                     Advance (Stream, S);
                     Parse_Expr (Stream, S, Module, Depth - 1, L_Val);
                     Expect (Stream, S, Tok_Comma);
                     Parse_Expr (Stream, S, Module, Depth - 1, R_Val);
                     Expect (Stream, S, Tok_RParen);
                     if S.Err /= Front_OK then
                        return;
                     end if;
                     if L_Val.Is_Universal then
                        Coerce_To_Type (Stream, S, Module, L_Val, Ty_U32);
                     end if;
                     if R_Val.Is_Universal then
                        Coerce_To_Type (Stream, S, Module, R_Val, Ty_U32);
                     elsif R_Val.Kind /= Ty_U32 then
                        Emit_Explicit_Cast (Stream, S, Module, R_Val, Ty_U32, Cast_R);
                        R_Val := Cast_R;
                     end if;
                     if S.Err /= Front_OK then
                        return;
                     end if;
                     Emit_Ada_Shift (Stream, S, Module, Op, L_Val, R_Val, Res);
                     return;
                  end;
               end if;

               declare
                  Mem_Rd : constant Mem_Read_Kind := Match_Mem_Read (S, Name);
               begin
                  if not Declared
                    and then Mem_Rd /= Mem_Read_None
                    and then Cur_Tok (Stream, S).Kind = Tok_LParen
                  then
                     declare
                        Addr_V : Expr_Val;
                        Ptr_R, Out_R : VReg_Id;
                        Dst_T : constant IR_Type :=
                          (case Mem_Rd is
                              when Mem_Read_U8  => Ty_U8,
                              when Mem_Read_U16 => Ty_U16,
                              when others       => Ty_U32);
                        W : constant Mem_Width :=
                          (case Mem_Rd is
                              when Mem_Read_U8  => Width_8,
                              when Mem_Read_U16 => Width_16,
                              when others       => Width_32);
                     begin
                        Advance (Stream, S);
                        Parse_Expr (Stream, S, Module, Depth - 1, Addr_V);
                        Expect (Stream, S, Tok_RParen);
                        Coerce_To_Type (Stream, S, Module, Addr_V, Ty_U32);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        Alloc_VReg (Stream, S, Module, Ty_Addr32, Ptr_R);
                        Emit_IR (Stream, S, Module, Make_Cast (Ptr_R, Cast_Bitcast32, Addr_V.Reg));
                        Alloc_VReg (Stream, S, Module, Dst_T, Out_R);
                        Emit_IR (Stream, S, Module, Make_Load (Out_R, W, Ptr_R, Is_Volatile => True));
                        Res := (Reg => Out_R, Kind => Dst_T, others => <>);
                        return;
                     end;
                  end if;
               end;

               declare
                  Is_T  : Boolean;
                  Dst_T : IR_Type;
               begin
                  Lookup_Type (S, Name, Is_T, Dst_T);
                  if Is_T and then Cur_Tok (Stream, S).Kind = Tok_LParen then
                     declare
                        Inner : Expr_Val;
                     begin
                        Advance (Stream, S);
                        Parse_Expr (Stream, S, Module, Depth - 1, Inner);
                        Expect (Stream, S, Tok_RParen);
                        Emit_Explicit_Cast (Stream, S, Module, Inner, Dst_T, Res);
                        return;
                     end;
                  end if;
               end;

               declare
                  Found : Boolean;
                  C_Ent : Const_Entry;
                  R     : VReg_Id;
               begin
                  Lookup_Const (S, Name, Found, C_Ent);
                  if Found then
                     if C_Ent.Is_Universal then
                        Res := Universal_Value (C_Ent.Val);
                     else
                        Alloc_VReg (Stream, S, Module, C_Ent.Kind, R);
                        Emit_IR (Stream, S, Module, Make_Const (R, U32'Mod (C_Ent.Val)));
                        Res := (Reg => R, Kind => C_Ent.Kind, others => <>);
                     end if;
                     return;
                  end if;
               end;

               declare
                  Found : Boolean;
                  GSym  : Global_Sym;
                  Field : Record_Field;
                  Addr_R, Val_R : VReg_Id;
               begin
                  Lookup_Global_Record_Field (S, Name, Found, GSym, Field);
                  if Found then
                     if S.Types (GSym.Record_Type).Layout.Has_Rep then
                        declare
                           Layout_C : constant Record_Layout := S.Types (GSym.Record_Type).Layout;
                        begin
                           Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr_R);
                           Emit_IR
                             (Stream, S, Module,
                              Make_Global_Addr (Addr_R, GSym.Global_Idx, 0));
                           Emit_Record_Field_Read
                             (Stream, S, Module, Addr_R, Layout_C,
                              Field, GSym.Is_Volatile, Res);
                        end;
                     else
                        Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr_R);
                        Emit_IR
                          (Stream, S, Module,
                           Make_Global_Addr (Addr_R, GSym.Global_Idx, Field.Offset));
                        Alloc_VReg (Stream, S, Module, Field.Kind, Val_R);
                        Emit_IR
                          (Stream, S, Module,
                           Make_Load (Val_R, Storage_Width (Field.Kind), Addr_R,
                                      GSym.Is_Volatile));
                        Res := (Reg => Val_R, Kind => Field.Kind, others => <>);
                     end if;
                     return;
                  end if;
               end;

               declare
                  Found : Boolean;
                  GSym  : Global_Sym;
                  Addr_R, Val_R : VReg_Id;
                  W     : Mem_Width;
               begin
                  Lookup_Global (S, Name, Found, GSym);
                  if Found then
                     if GSym.Is_Record then
                        Fail (Stream, S, Front_Forbidden_Construct);
                        return;
                     elsif GSym.Is_Array then
                        Parse_Indexed_Global (Stream, S, Module, GSym, Depth - 1, Addr_R);
                        Alloc_VReg (Stream, S, Module, GSym.Kind, Val_R);
                        Emit_IR
                          (Stream, S, Module,
                           Make_Load (Val_R, Storage_Width (GSym.Kind), Addr_R,
                                      GSym.Is_Volatile));
                        Res := (Reg => Val_R, Kind => GSym.Kind, others => <>);
                        return;
                     end if;
                     W := (case GSym.Kind is
                              when Ty_U8 | Ty_Bool => Width_8,
                              when Ty_U16          => Width_16,
                              when others          => Width_32);
                     Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr_R);
                     Emit_IR (Stream, S, Module, Make_Global_Addr (Addr_R, GSym.Global_Idx, 0));
                     Alloc_VReg (Stream, S, Module, GSym.Kind, Val_R);
                     Emit_IR (Stream, S, Module, Make_Load (Val_R, W, Addr_R, GSym.Is_Volatile));
                     Res := (Reg => Val_R, Kind => GSym.Kind, others => <>);
                     return;
                  end if;
               end;

               declare
                  Args      : Call_Arg_Array := (others => 0);
                  ACnt      : Param_Count_T  := 0;
                  Dst_R     : VReg_Id;
                  Copy_Regs : Call_Arg_Array := (others => 0);
                  Copy_Kinds : Param_Type_Array := (others => Ty_U32);
                  Has_Copy  : array (Param_Index) of Boolean := (others => False);
               begin
                  if not Declared then
                     Fail (Stream, S, Front_Undefined_Symbol);
                     return;
                  end if;
                  if not S.Funcs (F_Id).Has_Return then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  if Cur_Tok (Stream, S).Kind = Tok_LParen then
                     Advance (Stream, S);
                     if Cur_Tok (Stream, S).Kind = Tok_RParen then
                        Fail (Stream, S, Front_Syntax_Error);
                        return;
                     else
                        while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
                           pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                           pragma Loop_Variant (Increases => S.Pos);
                           declare
                              Start_P : constant Token_Index := S.Pos;
                              A_Reg   : VReg_Id;
                              C_Reg   : VReg_Id;
                              C_Kind  : IR_Type;
                              C_Has   : Boolean;
                           begin
                              if ACnt = Max_Params then
                                 Fail (Stream, S, Front_Type_Error);
                                 return;
                              end if;
                              if ACnt >= S.Funcs (F_Id).Param_Count then
                                 Fail (Stream, S, Front_Type_Error);
                                 return;
                              end if;
                              Parse_Actual_Argument
                                (Stream, S, Module, F_Id, ACnt, Depth - 1,
                                 A_Reg, C_Reg, C_Kind, C_Has);
                              if S.Err /= Front_OK then
                                 return;
                              end if;
                              Args (ACnt) := A_Reg;
                              Copy_Regs (ACnt) := C_Reg;
                              Copy_Kinds (ACnt) := C_Kind;
                              Has_Copy (ACnt) := C_Has;
                              ACnt := ACnt + 1;
                              if Cur_Tok (Stream, S).Kind = Tok_Comma then
                                 Advance (Stream, S);
                              else
                                 exit;
                              end if;
                              exit when S.Pos <= Start_P;
                           end;
                        end loop;
                     end if;
                     Expect (Stream, S, Tok_RParen);
                  end if;
                  if ACnt /= S.Funcs (F_Id).Param_Count then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  Alloc_VReg (Stream, S, Module, S.Funcs (F_Id).Return_Type, Dst_R);
                  Emit_IR (Stream, S, Module, Make_Call (True, Dst_R, F_Id, ACnt, Args));
                  for P in Param_Index loop
                     if P < ACnt and then Has_Copy (P) then
                        Emit_IR
                          (Stream, S, Module,
                           Make_Load (Copy_Regs (P), Storage_Width (Copy_Kinds (P)), Args (P)));
                     end if;
                  end loop;
                  Res := (Reg => Dst_R, Kind => S.Funcs (F_Id).Return_Type, others => <>);
                  return;
               end;
            end;
         else
            Fail (Stream, S, Front_Syntax_Error);
         end if;
      end;
   end Parse_Primary;

   procedure Parse_Factor
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      if Cur_Tok (Stream, S).Kind = Kw_Not then
         declare
            Sub : Expr_Val;
            Tmp, Mask_R, W_R, Out_R : VReg_Id;
         begin
            Advance (Stream, S);
            Parse_Primary (Stream, S, Module, Depth - 1, Sub);
            if S.Err /= Front_OK then
               return;
            end if;
            if Sub.Is_Universal then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            if Sub.Kind = Ty_Bool then
               Alloc_VReg (Stream, S, Module, Ty_Bool, Tmp);
               Emit_IR (Stream, S, Module, Make_Const (Tmp, 0));
               Alloc_VReg (Stream, S, Module, Ty_Bool, Out_R);
               Emit_IR (Stream, S, Module, Make_Cmp (Out_R, Cmp_Eq, Sub.Reg, Tmp));
               Res := (Reg => Out_R, Kind => Ty_Bool, others => <>);
            elsif Sub.Kind in Ty_U8 | Ty_U16 | Ty_U32 then
               Widen_To_ALU (Stream, S, Module, Sub.Reg, Sub.Kind, W_R);
               Alloc_VReg (Stream, S, Module, Ty_U32, Mask_R);
               Emit_IR (Stream, S, Module, Make_Const (Mask_R, 16#FFFF_FFFF#));
               Alloc_VReg (Stream, S, Module, Ty_U32, Tmp);
               Emit_IR (Stream, S, Module, Make_BinOp (Tmp, Bin_Xor, W_R, Mask_R));
               Narrow_From_ALU (Stream, S, Module, Tmp, Sub.Kind, Out_R);
               Res := (Reg => Out_R, Kind => Sub.Kind, others => <>);
            else
               Fail (Stream, S, Front_Type_Error);
            end if;
         end;
      elsif Cur_Tok (Stream, S).Kind = Kw_Abs then
         declare
            Sub : Expr_Val;
            Z_R, Cmp_R, Neg_R, Out_R : VReg_Id;
            Neg_BB, Done_BB : Block_Id;
         begin
            Advance (Stream, S);
            Parse_Primary (Stream, S, Module, Depth - 1, Sub);
            if S.Err /= Front_OK then
               return;
            end if;
            if Sub.Is_Universal then
               Res := Universal_Value (abs Sub.Const_Val);
               Res.Max_Modular_Operand := Word_Modulus;
               return;
            end if;
            if Sub.Kind /= Ty_I32 then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Alloc_VReg (Stream, S, Module, Ty_I32, Out_R);
            Emit_IR (Stream, S, Module, Make_Copy (Out_R, Sub.Reg));
            Alloc_VReg (Stream, S, Module, Ty_I32, Z_R);
            Emit_IR (Stream, S, Module, Make_Const (Z_R, 0));
            Alloc_VReg (Stream, S, Module, Ty_Bool, Cmp_R);
            Emit_IR (Stream, S, Module, Make_Cmp (Cmp_R, Cmp_SLt, Sub.Reg, Z_R));
            Alloc_Block (Stream, S, Module, Neg_BB);
            Alloc_Block (Stream, S, Module, Done_BB);
            Close_BB (S, Module, Make_Branch (Cmp_R, Neg_BB, Done_BB));
            Switch_BB (S, Neg_BB);
            Alloc_VReg (Stream, S, Module, Ty_I32, Neg_R);
            Emit_IR (Stream, S, Module, Make_BinOp (Neg_R, Bin_Sub, Z_R, Sub.Reg));
            Emit_IR (Stream, S, Module, Make_Copy (Out_R, Neg_R));
            Close_BB (S, Module, Make_Jump (Done_BB));
            Switch_BB (S, Done_BB);
            Res := (Reg => Out_R, Kind => Ty_I32, others => <>);
         end;
      else
         Parse_Primary (Stream, S, Module, Depth - 1, Res);
      end if;
   end Parse_Factor;

   procedure Parse_Term
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Parse_Factor (Stream, S, Module, Depth - 1, Res);
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind in Tok_Star | Tok_Slash | Kw_Rem | Kw_Mod
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Op      : constant Token_Kind := Cur_Tok (Stream, S).Kind;
            Lhs_Val : constant Expr_Val   := Res;
            Rhs     : Expr_Val;
         begin
            Advance (Stream, S);
            Parse_Factor (Stream, S, Module, Depth - 1, Rhs);
            Emit_Binary_ALU (Stream, S, Module, Op, Lhs_Val, Rhs, Res);
         end;
      end loop;
   end Parse_Term;

   procedure Parse_Simple_Expr
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Unary_Neg : Boolean := False;
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      if Cur_Tok (Stream, S).Kind = Tok_Minus then
         Unary_Neg := True;
         Advance (Stream, S);
      elsif Cur_Tok (Stream, S).Kind = Tok_Plus then
         Advance (Stream, S);
      end if;

      Parse_Term (Stream, S, Module, Depth - 1, Res);
      if S.Err /= Front_OK then
         return;
      end if;

      if Unary_Neg then
         if Res.Is_Universal then
            Res.Const_Val := -Res.Const_Val;
         else
            declare
               Zero_V : constant Expr_Val := Universal_Value (0);
               Cur_V  : constant Expr_Val := Res;
            begin
               Emit_Binary_ALU (Stream, S, Module, Tok_Minus, Zero_V, Cur_V, Res);
            end;
         end if;
      end if;

      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind in Tok_Plus | Tok_Minus
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Op      : constant Token_Kind := Cur_Tok (Stream, S).Kind;
            Lhs_Val : constant Expr_Val   := Res;
            Rhs     : Expr_Val;
         begin
            Advance (Stream, S);
            Parse_Term (Stream, S, Module, Depth - 1, Rhs);
            Emit_Binary_ALU (Stream, S, Module, Op, Lhs_Val, Rhs, Res);
         end;
      end loop;
   end Parse_Simple_Expr;

   procedure Parse_Relation
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Parse_Simple_Expr (Stream, S, Module, Depth - 1, Res);
      if S.Err /= Front_OK then
         return;
      end if;

      if Cur_Tok (Stream, S).Kind in Tok_Eq | Tok_Ne | Tok_Lt | Tok_Le | Tok_Gt | Tok_Ge then
         declare
            Op   : constant Token_Kind := Cur_Tok (Stream, S).Kind;
            L    : Expr_Val := Res;
            R    : Expr_Val;
            T    : IR_Type;
            Pred : Cmp_Pred;
            Dst  : VReg_Id;
         begin
            Advance (Stream, S);
            Parse_Simple_Expr (Stream, S, Module, Depth - 1, R);
            if S.Err /= Front_OK then
               return;
            end if;
            if L.Is_Universal and then R.Is_Universal then
               --  The IR has no universal integer representation. An explicit type
               --  selects signed or modular comparison without losing the source sign.
               Fail (Stream, S, Front_Type_Error);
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

            case Op is
               when Tok_Eq => Pred := Cmp_Eq;
               when Tok_Ne => Pred := Cmp_Ne;
               when Tok_Lt => Pred := (if T = Ty_I32 then Cmp_SLt else Cmp_ULt);
               when Tok_Le => Pred := (if T = Ty_I32 then Cmp_SLe else Cmp_ULe);
               when Tok_Gt => Pred := (if T = Ty_I32 then Cmp_SGt else Cmp_UGt);
               when Tok_Ge => Pred := (if T = Ty_I32 then Cmp_SGe else Cmp_UGe);
               when others => Pred := Cmp_Eq;
            end case;
            if Op not in Tok_Eq | Tok_Ne and then T = Ty_Bool then
               Fail (Stream, S, Front_Type_Error);
               return;
            end if;
            Alloc_VReg (Stream, S, Module, Ty_Bool, Dst);
            Emit_IR (Stream, S, Module, Make_Cmp (Dst, Pred, L.Reg, R.Reg));
            Res := (Reg => Dst, Kind => Ty_Bool, others => <>);
         end;
      end if;
   end Parse_Relation;

   procedure Parse_Expr
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T;
      Res    : out Expr_Val)
   is
      Prev_Op    : Token_Kind := Tok_EOF;
      Prev_Short : Boolean := False;
   begin
      Res := (others => <>);
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Parse_Relation (Stream, S, Module, Depth - 1, Res);

      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind in Kw_And | Kw_Or | Kw_Xor
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Op : constant Token_Kind := Cur_Tok (Stream, S).Kind;
            Short : constant Boolean :=
              (Op = Kw_And and then Peek_Tok (Stream, S).Kind = Kw_Then)
              or else (Op = Kw_Or and then Peek_Tok (Stream, S).Kind = Kw_Else);
         begin
            if Prev_Op /= Tok_EOF and then (Op /= Prev_Op or else Short /= Prev_Short) then
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
            Prev_Op := Op;
            Prev_Short := Short;
            Advance (Stream, S);
            if Short then
               declare
                  Res_R   : VReg_Id;
                  Rhs_BB  : Block_Id;
                  Done_BB : Block_Id;
                  Rhs     : Expr_Val;
               begin
                  Advance (Stream, S);
                  Coerce_To_Type (Stream, S, Module, Res, Ty_Bool);
                  Alloc_VReg (Stream, S, Module, Ty_Bool, Res_R);
                  Emit_IR (Stream, S, Module, Make_Copy (Res_R, Res.Reg));
                  Alloc_Block (Stream, S, Module, Rhs_BB);
                  Alloc_Block (Stream, S, Module, Done_BB);
                  Close_BB
                    (S, Module, (if Op = Kw_And then Make_Branch (Res.Reg, Rhs_BB, Done_BB)
                                 else Make_Branch (Res.Reg, Done_BB, Rhs_BB)));
                  Switch_BB (S, Rhs_BB);
                  Parse_Relation (Stream, S, Module, Depth - 1, Rhs);
                  Coerce_To_Type (Stream, S, Module, Rhs, Ty_Bool);
                  Emit_IR (Stream, S, Module, Make_Copy (Res_R, Rhs.Reg));
                  Close_BB (S, Module, Make_Jump (Done_BB));
                  Switch_BB (S, Done_BB);
                  Res := (Reg => Res_R, Kind => Ty_Bool, others => <>);
               end;
            else
               declare
                  Lhs_Val : constant Expr_Val := Res;
                  Rhs     : Expr_Val;
               begin
                  Parse_Relation (Stream, S, Module, Depth - 1, Rhs);
                  Emit_Binary_ALU (Stream, S, Module, Op, Lhs_Val, Rhs, Res);
               end;
            end if;
         end;
      end loop;
   end Parse_Expr;

   procedure Parse_Stmt_List
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old;

   procedure Parse_If_Stmt
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Cond            : Expr_Val;
      Then_BB         : Block_Id;
      Next_BB         : Block_Id;
      Join_BB         : Block_Id;
      Any_Fallthrough : Boolean := False;
   begin
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Expect (Stream, S, Kw_If);
      Alloc_Block (Stream, S, Module, Join_BB);

      Parse_Expr (Stream, S, Module, Depth - 1, Cond);
      Coerce_To_Type (Stream, S, Module, Cond, Ty_Bool);
      Expect (Stream, S, Kw_Then);

      Alloc_Block (Stream, S, Module, Then_BB);
      Alloc_Block (Stream, S, Module, Next_BB);
      Close_BB (S, Module, Make_Branch (Cond.Reg, Then_BB, Next_BB));

      Switch_BB (S, Then_BB);
      Parse_Stmt_List (Stream, S, Module, Depth - 1);
      if not S.Cur_Closed then
         Any_Fallthrough := True;
         Close_BB (S, Module, Make_Jump (Join_BB));
      end if;

      Switch_BB (S, Next_BB);
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind = Kw_Elsif
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            E_Cond : Expr_Val;
            E_Then : Block_Id;
            E_Next : Block_Id;
         begin
            Advance (Stream, S);
            Parse_Expr (Stream, S, Module, Depth - 1, E_Cond);
            Coerce_To_Type (Stream, S, Module, E_Cond, Ty_Bool);
            Expect (Stream, S, Kw_Then);
            Alloc_Block (Stream, S, Module, E_Then);
            Alloc_Block (Stream, S, Module, E_Next);
            Close_BB (S, Module, Make_Branch (E_Cond.Reg, E_Then, E_Next));
            Switch_BB (S, E_Then);
            Parse_Stmt_List (Stream, S, Module, Depth - 1);
            if not S.Cur_Closed then
               Any_Fallthrough := True;
               Close_BB (S, Module, Make_Jump (Join_BB));
            end if;
            Switch_BB (S, E_Next);
         end;
      end loop;

      if S.Err = Front_OK and then Cur_Tok (Stream, S).Kind = Kw_Else then
         Advance (Stream, S);
         Parse_Stmt_List (Stream, S, Module, Depth - 1);
         if not S.Cur_Closed then
            Any_Fallthrough := True;
            Close_BB (S, Module, Make_Jump (Join_BB));
         end if;
      else
         Any_Fallthrough := True;
         Close_BB (S, Module, Make_Jump (Join_BB));
      end if;

      Expect (Stream, S, Kw_End);
      Expect (Stream, S, Kw_If);
      Expect (Stream, S, Tok_Semi);
      if Any_Fallthrough then
         Switch_BB (S, Join_BB);
      else
         Switch_BB (S, Join_BB);
         Close_BB (S, Module, Make_Jump (Join_BB));
      end if;
   end Parse_If_Stmt;

   procedure Parse_Case_Bound
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Kind   : IR_Type;
      Bound  : out VReg_Id;
      Value  : out Universal_Int)
   with Post => S.Pos >= S.Pos'Old
   is
      Val : Expr_Val;
   begin
      Bound := 0;
      Value := 0;
      if Cur_Tok (Stream, S).Kind in Kw_True | Kw_False then
         if Kind /= Ty_Bool then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
         Value := (if Cur_Tok (Stream, S).Kind = Kw_True then 1 else 0);
         Advance (Stream, S);
         Alloc_VReg (Stream, S, Module, Ty_Bool, Bound);
         Emit_IR (Stream, S, Module, Make_Const (Bound, U32 (Value)));
      else
         Parse_Static_Integer (Stream, S, Val);
         Value :=
           (case Kind is
               when Ty_U8 => Val.Const_Val mod 256,
               when Ty_U16 => Val.Const_Val mod 65_536,
               when Ty_U32 | Ty_Addr32 => Val.Const_Val mod Word_Modulus,
               when Ty_I32 | Ty_Bool => Val.Const_Val);
         Coerce_To_Type (Stream, S, Module, Val, Kind);
         Bound := Val.Reg;
      end if;
   end Parse_Case_Bound;

   procedure Parse_Case_Stmt
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      type Choice_Range is record
         Low, High : Universal_Int := 0;
      end record;
      type Choice_Table is array (Block_Id) of Choice_Range;
      Choices         : Choice_Table := (others => <>);
      Choice_Count    : Block_Count_T := 0;
      Selector        : Expr_Val;
      Join_BB         : Block_Id;
      Any_Fallthrough : Boolean := False;
      Has_Others      : Boolean := False;
   begin
      if S.Err /= Front_OK then
         return;
      elsif Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Expect (Stream, S, Kw_Case);
      Parse_Expr (Stream, S, Module, Depth - 1, Selector);
      if Selector.Is_Universal then
         Coerce_To_Type (Stream, S, Module, Selector, Ty_I32);
      end if;
      Expect (Stream, S, Kw_Is);
      Alloc_Block (Stream, S, Module, Join_BB);

      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind = Kw_When
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Arm_BB    : Block_Id;
            Next_BB   : Block_Id := 0;
            Start_Pos : constant Token_Index := S.Pos;
         begin
            Advance (Stream, S);
            Alloc_Block (Stream, S, Module, Arm_BB);
            if Cur_Tok (Stream, S).Kind = Kw_Others then
               Advance (Stream, S);
               Has_Others := True;
               Close_BB (S, Module, Make_Jump (Arm_BB));
            else
               while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
                  pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                  pragma Loop_Variant (Increases => S.Pos);
                  declare
                     Choice_Pos : constant Token_Index := S.Pos;
                     Lo, Hi, Test, Upper_Test : VReg_Id;
                     Upper_BB : Block_Id;
                     Low, High : Universal_Int;
                  begin
                     Parse_Case_Bound (Stream, S, Module, Selector.Kind, Lo, Low);
                     High := Low;
                     Alloc_Block (Stream, S, Module, Next_BB);
                     Alloc_VReg (Stream, S, Module, Ty_Bool, Test);
                     if Cur_Tok (Stream, S).Kind = Tok_DotDot then
                        if Selector.Kind = Ty_Bool then
                           Fail (Stream, S, Front_Type_Error);
                           return;
                        end if;
                        Advance (Stream, S);
                        Parse_Case_Bound (Stream, S, Module, Selector.Kind, Hi, High);
                        Alloc_Block (Stream, S, Module, Upper_BB);
                        Alloc_VReg (Stream, S, Module, Ty_Bool, Upper_Test);
                        Emit_IR
                          (Stream, S, Module,
                           Make_Cmp (Test, (if Selector.Kind = Ty_I32 then Cmp_SGe else Cmp_UGe),
                                     Selector.Reg, Lo));
                        Close_BB (S, Module, Make_Branch (Test, Upper_BB, Next_BB));
                        Switch_BB (S, Upper_BB);
                        Emit_IR
                          (Stream, S, Module,
                           Make_Cmp (Upper_Test, (if Selector.Kind = Ty_I32 then Cmp_SLe else Cmp_ULe),
                                     Selector.Reg, Hi));
                        Close_BB (S, Module, Make_Branch (Upper_Test, Arm_BB, Next_BB));
                     else
                        Emit_IR (Stream, S, Module, Make_Cmp (Test, Cmp_Eq, Selector.Reg, Lo));
                        Close_BB (S, Module, Make_Branch (Test, Arm_BB, Next_BB));
                     end if;
                     if S.Err = Front_OK and then Low <= High then
                        for K in Block_Id loop
                           if K < Choice_Count and then Choices (K).Low <= High and then Low <= Choices (K).High then
                              Fail (Stream, S, Front_Syntax_Error);
                              return;
                           end if;
                        end loop;
                        if Choice_Count = Max_Blocks then
                           Fail (Stream, S, Front_Limit_Exceeded);
                           return;
                        end if;
                        Choices (Choice_Count) := (Low => Low, High => High);
                        Choice_Count := Choice_Count + 1;
                     end if;
                     Switch_BB (S, Next_BB);
                     exit when Cur_Tok (Stream, S).Kind /= Tok_Bar;
                     Advance (Stream, S);
                     exit when S.Pos <= Choice_Pos;
                  end;
               end loop;
            end if;

            Expect (Stream, S, Tok_Arrow);
            Switch_BB (S, Arm_BB);
            Parse_Stmt_List (Stream, S, Module, Depth - 1);
            if not S.Cur_Closed then
               Any_Fallthrough := True;
               Close_BB (S, Module, Make_Jump (Join_BB));
            end if;
            exit when Has_Others or else S.Pos <= Start_Pos;
            Switch_BB (S, Next_BB);
         end;
      end loop;

      if S.Err = Front_OK and then not Has_Others then
         Fail (Stream, S, Front_Syntax_Error);
         return;
      end if;
      Expect (Stream, S, Kw_End);
      Expect (Stream, S, Kw_Case);
      Expect (Stream, S, Tok_Semi);
      Switch_BB (S, Join_BB);
      if not Any_Fallthrough then
         Close_BB (S, Module, Make_Jump (Join_BB));
      end if;
   end Parse_Case_Stmt;

   procedure Parse_For_Loop
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T)
   with
     Global             => null,
     Subprogram_Variant => (Decreases => Depth),
     Post               => S.Pos >= S.Pos'Old
   is
      Var_Name  : Ident_Name;
      Is_Rev    : Boolean := False;
      Lo_Val    : Expr_Val;
      Hi_Val    : Expr_Val;
      Loop_T    : IR_Type;
      Iter_R    : VReg_Id;
      Lim_R     : VReg_Id;
      Step_R    : VReg_Id;
      Cmp_R     : VReg_Id;
      Step_Res  : Expr_Val;
      Pre_BB, Body_BB, Step_BB, Exit_BB : Block_Id;
      Saved_Loc : constant Natural := S.Local_Count;
      Saved_LD  : constant Natural := S.Loop_Depth;
   begin
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Expect (Stream, S, Kw_For);
      Parse_Qualified_Name (Stream, S, Var_Name);
      Expect (Stream, S, Kw_In);
      if Cur_Tok (Stream, S).Kind = Kw_Reverse then
         Is_Rev := True;
         Advance (Stream, S);
      end if;
      Parse_Simple_Expr (Stream, S, Module, Depth - 1, Lo_Val);
      Expect (Stream, S, Tok_DotDot);
      Parse_Simple_Expr (Stream, S, Module, Depth - 1, Hi_Val);
      Expect (Stream, S, Kw_Loop);
      if S.Err /= Front_OK then
         return;
      end if;

      if Lo_Val.Is_Universal and then Hi_Val.Is_Universal then
         Loop_T := Ty_I32;
      elsif Lo_Val.Is_Universal then
         Loop_T := Hi_Val.Kind;
      elsif Hi_Val.Is_Universal then
         Loop_T := Lo_Val.Kind;
      elsif Lo_Val.Kind = Hi_Val.Kind then
         Loop_T := Lo_Val.Kind;
      else
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;

      if not Is_Integer_Type (Loop_T) then
         Fail (Stream, S, Front_Type_Error);
         return;
      end if;

      Coerce_To_Type (Stream, S, Module, Lo_Val, Loop_T);
      Coerce_To_Type (Stream, S, Module, Hi_Val, Loop_T);
      if S.Err /= Front_OK then
         return;
      end if;

      if S.Local_Count = Max_Locals or else S.Loop_Depth = Max_Loop_Depth then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      Alloc_VReg (Stream, S, Module, Loop_T, Iter_R);
      Alloc_VReg (Stream, S, Module, Loop_T, Lim_R);
      Alloc_VReg (Stream, S, Module, Loop_T, Step_R);
      Alloc_VReg (Stream, S, Module, Ty_Bool, Cmp_R);
      Alloc_Block (Stream, S, Module, Pre_BB);
      Alloc_Block (Stream, S, Module, Body_BB);
      Alloc_Block (Stream, S, Module, Step_BB);
      Alloc_Block (Stream, S, Module, Exit_BB);
      if S.Err /= Front_OK then
         return;
      end if;

      Emit_IR
        (Stream, S, Module,
         Make_Cmp (Cmp_R, (if Loop_T = Ty_I32 then Cmp_SLe else Cmp_ULe), Lo_Val.Reg, Hi_Val.Reg));
      Close_BB (S, Module, Make_Branch (Cmp_R, Pre_BB, Exit_BB));

      Switch_BB (S, Pre_BB);
      if Is_Rev then
         Emit_IR (Stream, S, Module, Make_Copy (Iter_R, Hi_Val.Reg));
         Emit_IR (Stream, S, Module, Make_Copy (Lim_R, Lo_Val.Reg));
      else
         Emit_IR (Stream, S, Module, Make_Copy (Iter_R, Lo_Val.Reg));
         Emit_IR (Stream, S, Module, Make_Copy (Lim_R, Hi_Val.Reg));
      end if;
      Emit_IR (Stream, S, Module, Make_Const (Step_R, 1));
      Close_BB (S, Module, Make_Jump (Body_BB));

      if S.Local_Count = Max_Locals or else S.Loop_Depth = Max_Loop_Depth then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      S.Locals (S.Local_Count) := (Name => Var_Name, Kind => Loop_T, VReg => Iter_R, Is_Const => True, others => <>);
      S.Local_Count := S.Local_Count + 1;
      S.Loop_Exits (S.Loop_Depth) := Exit_BB;
      S.Loop_Depth := S.Loop_Depth + 1;

      Switch_BB (S, Body_BB);
      Parse_Stmt_List (Stream, S, Module, Depth - 1);
      Close_BB (S, Module, Make_Jump (Step_BB));

      Switch_BB (S, Step_BB);
      Emit_IR (Stream, S, Module, Make_Cmp (Cmp_R, Cmp_Eq, Iter_R, Lim_R));
      declare
         Inc_BB : Block_Id;
      begin
         Alloc_Block (Stream, S, Module, Inc_BB);
         Close_BB (S, Module, Make_Branch (Cmp_R, Exit_BB, Inc_BB));
         Switch_BB (S, Inc_BB);
         Emit_Binary_ALU
           (Stream, S, Module,
            (if Is_Rev then Tok_Minus else Tok_Plus),
            (Reg => Iter_R, Kind => Loop_T, others => <>),
            (Reg => Step_R, Kind => Loop_T, others => <>),
            Step_Res);
         Emit_IR (Stream, S, Module, Make_Copy (Iter_R, Step_Res.Reg));
         Close_BB (S, Module, Make_Jump (Body_BB));
      end;

      S.Loop_Depth  := Saved_LD;
      S.Local_Count := Saved_Loc;

      Expect (Stream, S, Kw_End);
      Expect (Stream, S, Kw_Loop);
      Expect (Stream, S, Tok_Semi);
      Switch_BB (S, Exit_BB);
   end Parse_For_Loop;

   procedure Parse_Stmt_List
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module;
      Depth  : Depth_T)
   is
   begin
      if S.Err /= Front_OK then
         return;
      end if;
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;

      while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Start_P : constant Token_Index := S.Pos;
            K       : constant Token_Kind  := Cur_Tok (Stream, S).Kind;
         begin
            exit when K in Kw_End | Kw_Elsif | Kw_Else | Kw_When | Tok_EOF;

            if K = Tok_Forbidden or else K = Kw_New then
               Fail (Stream, S, Front_Forbidden_Construct);
               return;
            elsif K = Kw_Null then
               Advance (Stream, S);
               Expect (Stream, S, Tok_Semi);

            elsif K = Kw_Pragma then
               Parse_Pragma (Stream, S);

            elsif K = Kw_Return then
               Advance (Stream, S);
               if Cur_Tok (Stream, S).Kind = Tok_Semi then
                  if S.Funcs (S.Cur_Func).Has_Return then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  Advance (Stream, S);
                  Close_BB (S, Module, Make_Ret_Void);
               else
                  declare
                     Val : Expr_Val;
                  begin
                     if not S.Funcs (S.Cur_Func).Has_Return then
                        Fail (Stream, S, Front_Type_Error);
                        return;
                     end if;
                     Parse_Expr (Stream, S, Module, Depth - 1, Val);
                     Coerce_To_Type (Stream, S, Module, Val, S.Funcs (S.Cur_Func).Return_Type);
                     Expect (Stream, S, Tok_Semi);
                     Close_BB (S, Module, Make_Ret_Val (Val.Reg));
                  end;
               end if;

            elsif K = Kw_If then
               Parse_If_Stmt (Stream, S, Module, Depth - 1);

            elsif K = Kw_Case then
               Parse_Case_Stmt (Stream, S, Module, Depth - 1);

            elsif K = Kw_While then
               declare
                  Hdr_BB, Body_BB, Exit_BB : Block_Id;
                  Cond     : Expr_Val;
                  Saved_LD : constant Natural := S.Loop_Depth;
               begin
                  if S.Loop_Depth = Max_Loop_Depth then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  Advance (Stream, S);
                  Alloc_Block (Stream, S, Module, Hdr_BB);
                  Alloc_Block (Stream, S, Module, Body_BB);
                  Alloc_Block (Stream, S, Module, Exit_BB);
                  Close_BB (S, Module, Make_Jump (Hdr_BB));
                  Switch_BB (S, Hdr_BB);
                  Parse_Expr (Stream, S, Module, Depth - 1, Cond);
                  Coerce_To_Type (Stream, S, Module, Cond, Ty_Bool);
                  Expect (Stream, S, Kw_Loop);
                  Close_BB (S, Module, Make_Branch (Cond.Reg, Body_BB, Exit_BB));
                  if S.Loop_Depth = Max_Loop_Depth then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  S.Loop_Exits (S.Loop_Depth) := Exit_BB;
                  S.Loop_Depth := S.Loop_Depth + 1;
                  Switch_BB (S, Body_BB);
                  Parse_Stmt_List (Stream, S, Module, Depth - 1);
                  Close_BB (S, Module, Make_Jump (Hdr_BB));
                  S.Loop_Depth := Saved_LD;
                  Expect (Stream, S, Kw_End);
                  Expect (Stream, S, Kw_Loop);
                  Expect (Stream, S, Tok_Semi);
                  Switch_BB (S, Exit_BB);
               end;

            elsif K = Kw_Loop then
               declare
                  Body_BB, Exit_BB : Block_Id;
                  Saved_LD : constant Natural := S.Loop_Depth;
               begin
                  if S.Loop_Depth = Max_Loop_Depth then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  Advance (Stream, S);
                  Alloc_Block (Stream, S, Module, Body_BB);
                  Alloc_Block (Stream, S, Module, Exit_BB);
                  Close_BB (S, Module, Make_Jump (Body_BB));
                  if S.Loop_Depth = Max_Loop_Depth then
                     Fail (Stream, S, Front_Limit_Exceeded);
                     return;
                  end if;
                  S.Loop_Exits (S.Loop_Depth) := Exit_BB;
                  S.Loop_Depth := S.Loop_Depth + 1;
                  Switch_BB (S, Body_BB);
                  Parse_Stmt_List (Stream, S, Module, Depth - 1);
                  Close_BB (S, Module, Make_Jump (Body_BB));
                  S.Loop_Depth := Saved_LD;
                  Expect (Stream, S, Kw_End);
                  Expect (Stream, S, Kw_Loop);
                  Expect (Stream, S, Tok_Semi);
                  Switch_BB (S, Exit_BB);
               end;

            elsif K = Kw_For then
               Parse_For_Loop (Stream, S, Module, Depth - 1);

            elsif K = Kw_Exit then
               if S.Loop_Depth = 0 then
                  Fail (Stream, S, Front_Syntax_Error);
                  return;
               end if;
               declare
                  Target_Exit : constant Block_Id := S.Loop_Exits (S.Loop_Depth - 1);
               begin
                  Advance (Stream, S);
                  if Cur_Tok (Stream, S).Kind = Kw_When then
                     declare
                        Cond    : Expr_Val;
                        Cont_BB : Block_Id;
                     begin
                        Advance (Stream, S);
                        Parse_Expr (Stream, S, Module, Depth - 1, Cond);
                        Coerce_To_Type (Stream, S, Module, Cond, Ty_Bool);
                        Expect (Stream, S, Tok_Semi);
                        Alloc_Block (Stream, S, Module, Cont_BB);
                        Close_BB (S, Module, Make_Branch (Cond.Reg, Target_Exit, Cont_BB));
                        Switch_BB (S, Cont_BB);
                     end;
                  else
                     Expect (Stream, S, Tok_Semi);
                     Close_BB (S, Module, Make_Jump (Target_Exit));
                  end if;
               end;

            elsif K = Tok_Ident then
               declare
                  Name   : Ident_Name;
                  Is_Loc, Is_Field : Boolean;
                  Loc   : Local_Entry;
                  Field : Record_Field;
                  Is_GField : Boolean;
                  GSym_F : Global_Sym;
                  GField : Record_Field;
                  Is_Glob : Boolean;
                  GSym   : Global_Sym;
               begin
                  Parse_Qualified_Name (Stream, S, Name);
                  if S.Err /= Front_OK then
                     return;
                  end if;
                  Lookup_Record_Field (S, Name, Is_Field, Loc, Field);
                  Is_Loc := False;
                  if not Is_Field then
                     Lookup_Local (S, Name, Is_Loc, Loc);
                  end if;
                  Is_GField := False;
                  if not Is_Field then
                     Lookup_Global_Record_Field (S, Name, Is_GField, GSym_F, GField);
                  end if;
                  Is_Glob := False;
                  if not Is_Field and then not Is_GField and then not Is_Loc then
                     Lookup_Global (S, Name, Is_Glob, GSym);
                  end if;

                  if Is_Field then
                     declare
                        Addr : VReg_Id;
                        Val  : Expr_Val;
                     begin
                        Expect (Stream, S, Tok_Assign);
                        Parse_Expr (Stream, S, Module, Depth - 1, Val);
                        Coerce_To_Type (Stream, S, Module, Val, Field.Kind);
                        Expect (Stream, S, Tok_Semi);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        if S.Types (Loc.Record_Type).Layout.Has_Rep then
                           declare
                              Layout_C : constant Record_Layout := S.Types (Loc.Record_Type).Layout;
                           begin
                              Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                              Emit_IR (Stream, S, Module, Make_Frame_Addr (Addr, Loc.Slot, 0));
                              Emit_Record_Field_Write
                                (Stream, S, Module, Addr, Layout_C,
                                 Field, Val.Reg, False);
                           end;
                        else
                           Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                           Emit_IR (Stream, S, Module, Make_Frame_Addr (Addr, Loc.Slot, Field.Offset));
                           Emit_IR (Stream, S, Module, Make_Store (Storage_Width (Field.Kind), Addr, Val.Reg));
                        end if;
                     end;
                  elsif Is_GField then
                     declare
                        Addr : VReg_Id;
                        Val  : Expr_Val;
                     begin
                        Expect (Stream, S, Tok_Assign);
                        Parse_Expr (Stream, S, Module, Depth - 1, Val);
                        Coerce_To_Type (Stream, S, Module, Val, GField.Kind);
                        Expect (Stream, S, Tok_Semi);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        if GSym_F.Is_Const then
                           Fail (Stream, S, Front_Type_Error);
                           return;
                        end if;
                        if S.Types (GSym_F.Record_Type).Layout.Has_Rep then
                           declare
                              Layout_C : constant Record_Layout := S.Types (GSym_F.Record_Type).Layout;
                           begin
                              Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                              Emit_IR
                                (Stream, S, Module,
                                 Make_Global_Addr (Addr, GSym_F.Global_Idx, 0));
                              Emit_Record_Field_Write
                                (Stream, S, Module, Addr, Layout_C,
                                 GField, Val.Reg, GSym_F.Is_Volatile);
                           end;
                        else
                           Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr);
                           Emit_IR
                             (Stream, S, Module,
                              Make_Global_Addr (Addr, GSym_F.Global_Idx, GField.Offset));
                           Emit_IR
                             (Stream, S, Module,
                              Make_Store (Storage_Width (GField.Kind), Addr, Val.Reg,
                                          GSym_F.Is_Volatile));
                        end if;
                     end;
                  elsif Is_Loc and then Loc.Is_Out_Param then
                     declare
                        Val : Expr_Val;
                     begin
                        Expect (Stream, S, Tok_Assign);
                        Parse_Expr (Stream, S, Module, Depth - 1, Val);
                        Coerce_To_Type (Stream, S, Module, Val, Loc.Target_Kind);
                        Expect (Stream, S, Tok_Semi);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        Emit_IR
                          (Stream, S, Module,
                           Make_Store (Storage_Width (Loc.Target_Kind), Loc.VReg, Val.Reg));
                     end;
                  elsif Is_Loc and then Loc.Is_Record then
                     Fail (Stream, S, Front_Forbidden_Construct);
                     return;
                  elsif Is_Loc and then Loc.Is_Array then
                     declare
                        Addr : VReg_Id;
                        Val  : Expr_Val;
                     begin
                        Parse_Array_Element (Stream, S, Module, Loc, Depth - 1, Addr);
                        Expect (Stream, S, Tok_Assign);
                        Parse_Expr (Stream, S, Module, Depth - 1, Val);
                        Coerce_To_Type (Stream, S, Module, Val, Loc.Kind);
                        Expect (Stream, S, Tok_Semi);
                        Emit_IR (Stream, S, Module, Make_Store (Storage_Width (Loc.Kind), Addr, Val.Reg));
                     end;
                  elsif Is_Glob and then GSym.Is_Array
                    and then Cur_Tok (Stream, S).Kind = Tok_LParen
                  then
                     declare
                        Addr : VReg_Id;
                        Val  : Expr_Val;
                     begin
                        Parse_Indexed_Global (Stream, S, Module, GSym, Depth - 1, Addr);
                        Expect (Stream, S, Tok_Assign);
                        Parse_Expr (Stream, S, Module, Depth - 1, Val);
                        Coerce_To_Type (Stream, S, Module, Val, GSym.Kind);
                        Expect (Stream, S, Tok_Semi);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        if GSym.Is_Const then
                           Fail (Stream, S, Front_Type_Error);
                           return;
                        end if;
                        Emit_IR
                          (Stream, S, Module,
                           Make_Store (Storage_Width (GSym.Kind), Addr, Val.Reg,
                                       GSym.Is_Volatile));
                     end;
                  elsif Cur_Tok (Stream, S).Kind = Tok_Assign then
                     declare
                        Val : Expr_Val;
                     begin
                        Advance (Stream, S);
                        Parse_Expr (Stream, S, Module, Depth - 1, Val);
                        Expect (Stream, S, Tok_Semi);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        if Is_Loc then
                           if Loc.Is_Const then
                              Fail (Stream, S, Front_Type_Error);
                              return;
                           end if;
                           Coerce_To_Type (Stream, S, Module, Val, Loc.Kind);
                           Emit_IR (Stream, S, Module, Make_Copy (Loc.VReg, Val.Reg));
                        elsif Is_Glob then
                           if GSym.Is_Const or else GSym.Is_Record or else GSym.Is_Array then
                              Fail (Stream, S, Front_Type_Error);
                              return;
                           end if;
                           Coerce_To_Type (Stream, S, Module, Val, GSym.Kind);
                           declare
                              Addr_R : VReg_Id;
                              W      : constant Mem_Width :=
                                (case GSym.Kind is
                                    when Ty_U8 | Ty_Bool => Width_8,
                                    when Ty_U16          => Width_16,
                                    when others          => Width_32);
                           begin
                              Alloc_VReg (Stream, S, Module, Ty_Addr32, Addr_R);
                              Emit_IR (Stream, S, Module, Make_Global_Addr (Addr_R, GSym.Global_Idx, 0));
                              Emit_IR (Stream, S, Module, Make_Store (W, Addr_R, Val.Reg, GSym.Is_Volatile));
                           end;
                        else
                           Fail (Stream, S, Front_Undefined_Symbol);
                           return;
                        end if;
                     end;
                  else
                     declare
                        Found : Boolean;
                        F_Id  : Func_Id;
                        Args  : Call_Arg_Array := (others => 0);
                        ACnt  : Param_Count_T  := 0;
                        Copy_Regs : Call_Arg_Array := (others => 0);
                        Copy_Kinds : Param_Type_Array := (others => Ty_U32);
                        Has_Copy  : array (Param_Index) of Boolean := (others => False);
                     begin
                        Lookup_Func (S, Name, Found, F_Id);
                        if not Found then
                           declare
                              Mem_Wr : constant Mem_Write_Kind := Match_Mem_Stmt (S, Name);
                           begin
                              if Mem_Wr = Mem_Barrier then
                                 if Cur_Tok (Stream, S).Kind = Tok_LParen then
                                    Fail (Stream, S, Front_Syntax_Error);
                                    return;
                                 end if;
                                 Expect (Stream, S, Tok_Semi);
                                 if S.Err /= Front_OK then
                                    return;
                                 end if;
                                 Emit_IR (Stream, S, Module, Make_Barrier (Barrier_MMIO));
                              elsif Mem_Wr /= Mem_Write_None then
                                 declare
                                    Addr_V, Val_V : Expr_Val;
                                    Ptr_R : VReg_Id;
                                    Val_T : constant IR_Type :=
                                      (case Mem_Wr is
                                          when Mem_Write_U8  => Ty_U8,
                                          when Mem_Write_U16 => Ty_U16,
                                          when others        => Ty_U32);
                                    W : constant Mem_Width :=
                                      (case Mem_Wr is
                                          when Mem_Write_U8  => Width_8,
                                          when Mem_Write_U16 => Width_16,
                                          when others        => Width_32);
                                 begin
                                    Expect (Stream, S, Tok_LParen);
                                    Parse_Expr (Stream, S, Module, Depth - 1, Addr_V);
                                    Expect (Stream, S, Tok_Comma);
                                    Parse_Expr (Stream, S, Module, Depth - 1, Val_V);
                                    Expect (Stream, S, Tok_RParen);
                                    Expect (Stream, S, Tok_Semi);
                                    Coerce_To_Type (Stream, S, Module, Addr_V, Ty_U32);
                                    Coerce_To_Type (Stream, S, Module, Val_V, Val_T);
                                    if S.Err /= Front_OK then
                                       return;
                                    end if;
                                    Alloc_VReg (Stream, S, Module, Ty_Addr32, Ptr_R);
                                    Emit_IR
                                      (Stream, S, Module,
                                       Make_Cast (Ptr_R, Cast_Bitcast32, Addr_V.Reg));
                                    Emit_IR
                                      (Stream, S, Module,
                                       Make_Store (W, Ptr_R, Val_V.Reg, Is_Volatile => True));
                                 end;
                              else
                                 Fail (Stream, S, Front_Undefined_Symbol);
                                 return;
                              end if;
                           end;
                        else
                           if S.Funcs (F_Id).Has_Return then
                              Fail (Stream, S, Front_Type_Error);
                              return;
                           end if;
                           if Cur_Tok (Stream, S).Kind = Tok_LParen then
                              Advance (Stream, S);
                              if Cur_Tok (Stream, S).Kind = Tok_RParen then
                                 Fail (Stream, S, Front_Syntax_Error);
                                 return;
                              else
                                 while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
                                    pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                                    pragma Loop_Variant (Increases => S.Pos);
                                    declare
                                       P0    : constant Token_Index := S.Pos;
                                       A_Reg : VReg_Id;
                                       C_Reg : VReg_Id;
                                       C_Kind : IR_Type;
                                       C_Has : Boolean;
                                    begin
                                       if ACnt = Max_Params or else ACnt >= S.Funcs (F_Id).Param_Count then
                                          Fail (Stream, S, Front_Type_Error);
                                          return;
                                       end if;
                                       Parse_Actual_Argument
                                         (Stream, S, Module, F_Id, ACnt, Depth - 1,
                                          A_Reg, C_Reg, C_Kind, C_Has);
                                       if S.Err /= Front_OK then
                                          return;
                                       end if;
                                       Args (ACnt) := A_Reg;
                                       Copy_Regs (ACnt) := C_Reg;
                                       Copy_Kinds (ACnt) := C_Kind;
                                       Has_Copy (ACnt) := C_Has;
                                       ACnt := ACnt + 1;
                                       if Cur_Tok (Stream, S).Kind = Tok_Comma then
                                          Advance (Stream, S);
                                       else
                                          exit;
                                       end if;
                                       exit when S.Pos <= P0;
                                    end;
                                 end loop;
                              end if;
                              Expect (Stream, S, Tok_RParen);
                           end if;
                           Expect (Stream, S, Tok_Semi);
                           if ACnt /= S.Funcs (F_Id).Param_Count then
                              Fail (Stream, S, Front_Type_Error);
                              return;
                           end if;
                           Emit_IR (Stream, S, Module, Make_Call (False, 0, F_Id, ACnt, Args));
                           for P in Param_Index loop
                              if P < ACnt and then Has_Copy (P) then
                                 Emit_IR
                                   (Stream, S, Module,
                                    Make_Load (Copy_Regs (P), Storage_Width (Copy_Kinds (P)),
                                               Args (P)));
                              end if;
                           end loop;
                        end if;
                     end;
                  end if;
               end;
            else
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
            exit when S.Pos <= Start_P;
         end;
      end loop;
   end Parse_Stmt_List;

   procedure Scan_Expression_Aspects
     (Stream : Token_Stream; S : in out Parser_State; End_Expr : out Token_Index; Info : out Aspect_Info)
   with
     Global => null,
     Post   => End_Expr >= S.Pos'Old and then S.Pos >= End_Expr
   is
      Start : constant Token_Index := S.Pos;
   begin
      Skip_Aspect_Expr (Stream, S, Stop_At_With => True);
      End_Expr := S.Pos;
      if End_Expr = Start then
         Fail (Stream, S, Front_Syntax_Error);
      end if;
      Parse_Aspects (Stream, S, Info);
   end Scan_Expression_Aspects;

   procedure Try_Parse_Static_Record_Aggregate
     (Stream : Token_Stream; S : in out Parser_State; Layout : Record_Layout;
      Word : out U32; OK : out Boolean)
   with Global => null, Post => S.Pos >= S.Pos'Old
   is
      Saved_Err  : constant Front_Error := S.Err;
      Saved_Line : constant Positive    := S.Err_Line;
      Saved_Col  : constant Positive    := S.Err_Col;
      Start      : constant Token_Index := S.Pos;
      Seen       : array (Field_Index) of Boolean := (others => False);
      Has_Others : Boolean := False;
      F_Name     : Ident_Name;
      Field_I    : Natural;
      Val        : Expr_Val;
      Mask       : U32;
   begin
      Word := 0;
      OK := False;
      if not Layout.Has_Rep or else Layout.Size not in 1 | 2 | 4 then
         return;
      end if;
      S.Err := Front_OK;
      Expect (Stream, S, Tok_LParen);
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Tok_RParen
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= Start);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            P0 : constant Token_Index := S.Pos;
         begin
            if Cur_Tok (Stream, S).Kind = Kw_Others then
               Advance (Stream, S);
               Expect (Stream, S, Tok_Arrow);
               Parse_Static_Integer (Stream, S, Val);
               if S.Err /= Front_OK or else Val.Const_Val /= 0 then
                  goto Fallback;
               end if;
               Has_Others := True;
            else
               Parse_Qualified_Name (Stream, S, F_Name);
               if S.Err /= Front_OK then
                  goto Fallback;
               end if;
               Field_I := Layout.Count;
               for F in Field_Index loop
                  if F < Layout.Count and then Same_Ident (F_Name, Layout.Fields (F).Name) then
                     Field_I := F;
                  end if;
               end loop;
               if Field_I = Layout.Count or else Seen (Field_I) then
                  goto Fallback;
               end if;
               Expect (Stream, S, Tok_Arrow);
               Parse_Static_Integer (Stream, S, Val);
               if S.Err /= Front_OK then
                  goto Fallback;
               end if;
               if not Can_Materialize (Val, Layout.Fields (Field_I).Kind, Implicit_Context => True)
                 or else Layout.Fields (Field_I).Bit_Width = 0
                 or else Layout.Fields (Field_I).Bit_Width > 32
                 or else Layout.Fields (Field_I).Bit_Offset > 31
                 or else Layout.Fields (Field_I).Bit_Width > 32 - Layout.Fields (Field_I).Bit_Offset
               then
                  goto Fallback;
               end if;
               Mask := Field_Mask (Layout.Fields (Field_I).Bit_Width);
               Word := Word
                 or Shift_Left
                      (Integer_Immediate (Val.Const_Val, Layout.Fields (Field_I).Kind) and Mask,
                       Natural (Layout.Fields (Field_I).Bit_Offset));
               Seen (Field_I) := True;
            end if;
            if Cur_Tok (Stream, S).Kind = Tok_Comma then
               Advance (Stream, S);
            else
               exit;
            end if;
            exit when S.Pos <= P0;
         end;
      end loop;
      if S.Err /= Front_OK then
         goto Fallback;
      end if;
      Expect (Stream, S, Tok_RParen);
      if S.Err /= Front_OK then
         goto Fallback;
      end if;
      if not Has_Others then
         for F in Field_Index loop
            if F < Layout.Count and then not Seen (F) then
               goto Fallback;
            end if;
         end loop;
      end if;
      case Layout.Size is
         when 1 => Word := Word and 16#FF#;
         when 2 => Word := Word and 16#FFFF#;
         when others => null;
      end case;
      OK := True;
      return;

      <<Fallback>>
      S.Err := Saved_Err;
      S.Err_Line := Saved_Line;
      S.Err_Col  := Saved_Col;
      S.Pos := Start;
      Word := 0;
      OK := False;
   end Try_Parse_Static_Record_Aggregate;

   procedure Parse_Local_Record_Aggregate
     (Stream : Token_Stream; S : in out Parser_State; Module : in out IR_Module;
      Layout : Record_Layout; Base : VReg_Id; Depth : Depth_T)
   with
     Global => null,
     Post   => S.Pos >= S.Pos'Old
   is
      Start_Pos  : constant Token_Index := S.Pos;
      Seen       : array (Field_Index) of Boolean := (others => False);
      F_Name     : Ident_Name;
      Field_I    : Natural;
      Val        : Expr_Val;
      Static_V   : Expr_Val;
   begin
      if Depth = 0 then
         Fail (Stream, S, Front_Limit_Exceeded);
         return;
      end if;
      declare
         Word_V : U32;
         Static_OK : Boolean;
      begin
         Try_Parse_Static_Record_Aggregate (Stream, S, Layout, Word_V, Static_OK);
         if Static_OK then
            declare
               Back : constant IR_Type := Record_Backing_Type (Layout);
               Val_R : VReg_Id;
            begin
               Alloc_VReg (Stream, S, Module, Back, Val_R);
               Emit_IR (Stream, S, Module, Make_Const (Val_R, Word_V));
               Emit_IR
                 (Stream, S, Module,
                  Make_Store (Storage_Width (Back), Base, Val_R));
            end;
            return;
         end if;
      end;
      Emit_Record_Zero (Stream, S, Module, Base, Layout);
      Expect (Stream, S, Tok_LParen);
      if S.Err /= Front_OK then
         return;
      end if;
      if Cur_Tok (Stream, S).Kind = Kw_Others then
         Advance (Stream, S);
         Expect (Stream, S, Tok_Arrow);
         Parse_Static_Integer (Stream, S, Static_V);
         Expect (Stream, S, Tok_RParen);
         if S.Err = Front_OK and then Static_V.Const_Val /= 0 then
            Fail (Stream, S, Front_Type_Error);
         end if;
         return;
      end if;

      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Tok_RParen
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            Start : constant Token_Index := S.Pos;
         begin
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
            Parse_Expr (Stream, S, Module, Depth - 1, Val);
            if S.Err /= Front_OK then
               return;
            end if;
            Coerce_To_Type (Stream, S, Module, Val, Layout.Fields (Field_I).Kind);
            Emit_Record_Field_Store
              (Stream, S, Module, Base, Layout, Layout.Fields (Field_I), Val.Reg, False);
            Seen (Field_I) := True;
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
      for F in Field_Index loop
         if F < Layout.Count and then not Seen (F) then
            Fail (Stream, S, Front_Type_Error);
            return;
         end if;
      end loop;
      pragma Assert (S.Pos >= Start_Pos);
   end Parse_Local_Record_Aggregate;

   procedure Parse_Local_Decls
     (Stream : Token_Stream;
      S      : in out Parser_State;
      Module : in out IR_Module)
   with
     Global => null,
     Post   => S.Pos >= S.Pos'Old
   is
      type Name_List is array (0 .. 7) of Ident_Name;
   begin
      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Kw_Begin
        and then Cur_Tok (Stream, S).Kind /= Tok_EOF
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            P0 : constant Token_Index := S.Pos;
         begin
            if Cur_Tok (Stream, S).Kind = Tok_Forbidden then
               Fail (Stream, S, Front_Forbidden_Construct);
               return;
            elsif Cur_Tok (Stream, S).Kind = Kw_Type then
               Parse_Type_Decl (Stream, S);
            elsif Cur_Tok (Stream, S).Kind = Kw_Subtype then
               Parse_Subtype_Decl (Stream, S);
            elsif Cur_Tok (Stream, S).Kind = Kw_For then
               Parse_Rep_Clause (Stream, S);
            elsif Cur_Tok (Stream, S).Kind = Kw_Pragma then
               Parse_Pragma (Stream, S);
            elsif Cur_Tok (Stream, S).Kind = Tok_Ident then
               declare
                  Names    : Name_List := (others => Empty_Ident);
                  NCnt     : Natural range 0 .. 8 := 0;
                  Is_Const : Boolean := False;
                  Type_N   : Ident_Name;
                  Found_T  : Boolean;
                  Var_T    : IR_Type;
                  Elements : Array_Length;
                  Decl_Type : Type_Idx;
                  Layout    : Record_Layout;
                  Has_Init : Boolean := False;
                  Init_Start, Init_End, Decl_End : Token_Index;
                  Info     : Aspect_Info;
               begin
                  while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
                     pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                     pragma Loop_Variant (Increases => S.Pos);
                     declare
                        Q0 : constant Token_Index := S.Pos;
                        N  : Ident_Name;
                     begin
                        if NCnt = 8 then
                           Fail (Stream, S, Front_Limit_Exceeded);
                           return;
                        end if;
                        Parse_Qualified_Name (Stream, S, N);
                        Names (NCnt) := N;
                        NCnt := NCnt + 1;
                        if Cur_Tok (Stream, S).Kind = Tok_Comma then
                           Advance (Stream, S);
                        else
                           exit;
                        end if;
                        exit when S.Pos <= Q0;
                     end;
                  end loop;
                  Expect (Stream, S, Tok_Colon);
                  if Cur_Tok (Stream, S).Kind = Kw_Constant then
                     Is_Const := True;
                     Advance (Stream, S);
                  end if;
                  Parse_Qualified_Name (Stream, S, Type_N);
                  Lookup_Type (S, Type_N, Found_T, Var_T, Elements, Decl_Type);
                  if S.Err /= Front_OK then
                     return;
                  end if;
                  if not Found_T then
                     Fail (Stream, S, Front_Undefined_Symbol);
                     return;
                  end if;
                  Layout := S.Types (Decl_Type).Layout;
                  if (Elements > 0 and then (Is_Const or else Has_Init))
                    or else (Layout.Count > 0 and then Is_Const)
                  then
                     Fail (Stream, S, Front_Forbidden_Construct);
                     return;
                  end if;
                  Has_Init := Cur_Tok (Stream, S).Kind = Tok_Assign;
                  if Is_Const and then not Has_Init then
                     Fail (Stream, S, Front_Syntax_Error);
                     return;
                  end if;
                  if Has_Init then
                     Advance (Stream, S);
                  end if;
                  Init_Start := S.Pos;
                  if Has_Init then
                     Scan_Expression_Aspects (Stream, S, Init_End, Info);
                  else
                     Init_End := S.Pos;
                     Parse_Aspects (Stream, S, Info);
                  end if;
                  Expect (Stream, S, Tok_Semi);
                  Decl_End := S.Pos;
                  if S.Err /= Front_OK then
                     return;
                  end if;
                  if Info.Has_Address or else Info.Has_Size or else Info.Is_Imported or else Info.Is_Volatile then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  if not Info.Is_Ghost then
                     declare
                        Base_Local : constant Natural := S.Local_Count;
                     begin
                        if NCnt > Max_Locals - Base_Local then
                           Fail (Stream, S, Front_Limit_Exceeded);
                           return;
                        end if;
                        for K in 0 .. 7 loop
                           pragma Loop_Invariant (S.Pos >= Init_Start and then S.Pos = Decl_End);
                           if K < NCnt then
                              declare
                                 Loc_Idx : constant Local_Idx := Base_Local + K;
                              begin
                                 if Elements > 0 or else Layout.Count > 0 then
                                    declare
                                       Fi    : constant Func_Id := S.Cur_Func;
                                       F     : IR_Function renames Module.Funcs (Fi);
                                       Bytes : constant U32 := Storage_Bytes (Var_T);
                                    begin
                                       if F.Slot_Count = Max_Slots
                                         or else (Layout.Count = 0
                                                  and then Elements > Max_Slot_Size / Bytes)
                                       then
                                          Fail (Stream, S, Front_Limit_Exceeded);
                                          return;
                                       end if;
                                       F.Slots (F.Slot_Count) :=
                                         (if Layout.Count > 0
                                          then (Size_Bytes => Layout.Size, Align_Bytes => Layout.Alignment)
                                          else (Size_Bytes => Elements * Bytes, Align_Bytes => Bytes));
                                       S.Locals (Loc_Idx) :=
                                         (Name => Names (K), Kind => Var_T, Is_Array => Elements > 0,
                                          Is_Record => Layout.Count > 0, Record_Type => Decl_Type,
                                          Slot => F.Slot_Count, others => <>);
                                       F.Slot_Count := F.Slot_Count + 1;
                                       if Has_Init then
                                          declare
                                             Base : VReg_Id;
                                          begin
                                             S.Pos := Init_Start;
                                             Alloc_VReg (Stream, S, Module, Ty_Addr32, Base);
                                             Emit_IR
                                               (Stream, S, Module,
                                                Make_Frame_Addr (Base, S.Locals (Loc_Idx).Slot, 0));
                                             Parse_Local_Record_Aggregate
                                               (Stream, S, Module, Layout, Base, Max_Parse_Depth);
                                             if S.Err /= Front_OK or else S.Pos /= Init_End then
                                                Fail (Stream, S, Front_Syntax_Error);
                                                return;
                                             end if;
                                             S.Pos := Decl_End;
                                          end;
                                       end if;
                                    end;
                                 else
                                    declare
                                       R : VReg_Id;
                                       Init_V : Expr_Val;
                                    begin
                                       if Has_Init then
                                          S.Pos := Init_Start;
                                          Parse_Expr (Stream, S, Module, Max_Parse_Depth, Init_V);
                                          Coerce_To_Type (Stream, S, Module, Init_V, Var_T);
                                          if S.Err /= Front_OK or else S.Pos /= Init_End then
                                             Fail (Stream, S, Front_Syntax_Error);
                                             return;
                                          end if;
                                          S.Pos := Decl_End;
                                       end if;
                                       Alloc_VReg (Stream, S, Module, Var_T, R);
                                       if Has_Init then
                                          Emit_IR (Stream, S, Module, Make_Copy (R, Init_V.Reg));
                                       end if;
                                       S.Locals (Loc_Idx) :=
                                         (Name => Names (K), Kind => Var_T, VReg => R,
                                          Is_Const => Is_Const, others => <>);
                                    end;
                                 end if;
                              end;
                           end if;
                        end loop;
                        S.Local_Count := Base_Local + NCnt;
                     end;
                  end if;
               end;
            else
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
            exit when S.Pos <= P0;
         end;
      end loop;
   end Parse_Local_Decls;

   procedure Parse_Subprogram
     (Stream  : Token_Stream;
      S       : in out Parser_State;
      Module  : in out IR_Module;
      In_Spec : Boolean)
   with
     Global => null,
     Post   => S.Pos >= S.Pos'Old
   is
      Is_Func  : constant Boolean := (Cur_Tok (Stream, S).Kind = Kw_Function);
      Sub_Name : Ident_Name;
      Decl_Name : Ident_Name;
      P_Names  : Param_Name_Array := (others => Empty_Ident);
      T_Names  : Param_Name_Array := (others => Empty_Ident);
      Ret_Name : Ident_Name := Empty_Ident;
      Decl_Line : constant Positive := Cur_Tok (Stream, S).Line;
      Profile : Func_Sym;
      Expr_Function : Boolean;
      Expr_Start, Expr_End, Body_End : Token_Index := 0;
      P_Types  : Param_Type_Array                  := (others => Ty_U32);
      P_Targets : Param_Type_Array                 := (others => Ty_U32);
      P_Modes  : Param_Mode_Array                  := (others => Param_In);
      P_Count  : Param_Count_T                     := 0;
      Ret_T    : IR_Type                           := Ty_U32;
      Info     : Aspect_Info;
      Ghost_Declared : Boolean := False;
      Found_F  : Boolean;
      F_Id     : Func_Id;
   begin
      Advance (Stream, S);
      Parse_Qualified_Name (Stream, S, Sub_Name);
      Qualify_Decl (Stream, S, Sub_Name, Decl_Name);
      if S.Err /= Front_OK then
         return;
      end if;

      if Cur_Tok (Stream, S).Kind = Tok_LParen then
         Advance (Stream, S);
         if Cur_Tok (Stream, S).Kind = Tok_RParen then
            Fail (Stream, S, Front_Syntax_Error);
            return;
         end if;
         while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
            pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
            pragma Loop_Variant (Increases => S.Pos);
            declare
               P0     : constant Token_Index   := S.Pos;
               G_Base : constant Param_Count_T := P_Count;
               Type_N : Ident_Name;
               Canonical : Ident_Name;
               Found  : Boolean;
               PT     : IR_Type;
               Elements : Array_Length;
               T_Idx  : Type_Idx;
               Mode_V : Param_Mode;
            begin
               while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
                  pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                  pragma Loop_Variant (Increases => S.Pos);
                  declare
                     Q0 : constant Token_Index := S.Pos;
                     PN : Ident_Name;
                  begin
                     if P_Count = Max_Params then
                        Fail (Stream, S, Front_Limit_Exceeded);
                        return;
                     end if;
                     Parse_Qualified_Name (Stream, S, PN);
                     P_Names (P_Count) := PN;
                     P_Count := P_Count + 1;
                     if Cur_Tok (Stream, S).Kind = Tok_Comma then
                        Advance (Stream, S);
                     else
                        exit;
                     end if;
                     exit when S.Pos <= Q0;
                  end;
               end loop;
               Expect (Stream, S, Tok_Colon);
               Mode_V := Param_In;
               if Cur_Tok (Stream, S).Kind = Kw_In then
                  Advance (Stream, S);
                  if Cur_Tok (Stream, S).Kind = Kw_Out then
                     Advance (Stream, S);
                     Mode_V := Param_In_Out;
                  end if;
               elsif Cur_Tok (Stream, S).Kind = Kw_Out then
                  Advance (Stream, S);
                  Mode_V := Param_Out;
               end if;
               Parse_Qualified_Name (Stream, S, Type_N);
               Lookup_Type (S, Type_N, Found, PT, Elements, T_Idx, Canonical);
               if S.Err /= Front_OK then
                  return;
               end if;
               if not Found then
                  Fail (Stream, S, Front_Undefined_Symbol);
                  return;
               end if;
               if Mode_V /= Param_In then
                  if Is_Func then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
                  if Elements > 0 or else S.Types (T_Idx).Layout.Count > 0 then
                     Fail (Stream, S, Front_Type_Error);
                     return;
                  end if;
               end if;
               for K in Param_Index loop
                  if K >= G_Base and then K < P_Count then
                     P_Modes (K) := Mode_V;
                     P_Targets (K) := PT;
                     P_Types (K) := (if Mode_V = Param_In then PT else Ty_Addr32);
                     T_Names (K) := Canonical;
                  end if;
               end loop;
               if Cur_Tok (Stream, S).Kind = Tok_Semi then
                  Advance (Stream, S);
               else
                  exit;
               end if;
               exit when S.Pos <= P0;
            end;
         end loop;
         Expect (Stream, S, Tok_RParen);
      end if;

      if Is_Func then
         declare
            Ret_Type_N : Ident_Name;
            Found      : Boolean;
         begin
            Expect (Stream, S, Kw_Return);
            Parse_Qualified_Name (Stream, S, Ret_Type_N);
            Lookup_Type_Canonical (S, Ret_Type_N, Found, Ret_T, Ret_Name);
            if S.Err /= Front_OK then
               return;
            end if;
            if not Found then
               Fail (Stream, S, Front_Undefined_Symbol);
               return;
            end if;
         end;
      end if;

      Parse_Aspects (Stream, S, Info);
      if S.Err /= Front_OK then
         return;
      end if;

      if Info.Is_Imported or else Info.Has_Address or else Info.Has_Size or else Info.Is_Volatile then
         Fail (Stream, S, Front_Forbidden_Construct);
         S.Err_Line := Decl_Line;
         S.Err_Col  := 1;
         return;
      end if;
      Profile :=
        (Name => Decl_Name, Decl_Line => Decl_Line, Param_Names => P_Names, Type_Names => T_Names,
         Return_Name => Ret_Name, Param_Count => P_Count, Param_Types => P_Types,
         Param_Modes => P_Modes, Param_Target_Types => P_Targets,
         Has_Return => Is_Func, Return_Type => Ret_T, others => <>);

      Lookup_Func (S, Decl_Name, Found_F, F_Id);
      for K in Func_Id loop
         if K < S.Ghost_Count and then Same_Ident (S.Ghost_Subs (K), Decl_Name) then
            Ghost_Declared := True;
            exit;
         end if;
      end loop;
      if Cur_Tok (Stream, S).Kind = Tok_Semi then
         if Found_F or else Ghost_Declared then
            Fail (Stream, S, Front_Duplicate_Symbol);
            S.Err_Line := Decl_Line;
            S.Err_Col  := 1;
            return;
         end if;
         if Info.Is_Ghost then
            if S.Ghost_Count = Max_Funcs then
               Fail (Stream, S, Front_Limit_Exceeded);
               return;
            end if;
            S.Ghost_Subs (S.Ghost_Count) := Decl_Name;
            S.Ghost_Count := S.Ghost_Count + 1;
         else
            if S.Func_Count = Max_Funcs then
               Fail (Stream, S, Front_Limit_Exceeded);
               return;
            end if;
            S.Funcs (S.Func_Count) := Profile;
            S.Func_Count := S.Func_Count + 1;
         end if;
         Advance (Stream, S);
         return;
      end if;

      Expect (Stream, S, Kw_Is);
      if S.Err /= Front_OK then
         return;
      end if;
      Expr_Function := Cur_Tok (Stream, S).Kind = Tok_LParen;
      if Expr_Function then
         if not Is_Func then
            Fail (Stream, S, Front_Syntax_Error);
            return;
         end if;
         declare
            Expr_Info : Aspect_Info;
         begin
            Expr_Start := S.Pos;
            Scan_Expression_Aspects (Stream, S, Expr_End, Expr_Info);
            Expect (Stream, S, Tok_Semi);
            Body_End := S.Pos;
            if S.Err /= Front_OK then
               return;
            end if;
            if Expr_Info.Is_Imported or else Expr_Info.Has_Address
              or else Expr_Info.Has_Size or else Expr_Info.Is_Volatile
            then
               Fail (Stream, S, Front_Forbidden_Construct);
               S.Err_Line := Decl_Line;
               S.Err_Col  := 1;
               return;
            end if;
            if Ghost_Declared or else Info.Is_Ghost or else Expr_Info.Is_Ghost then
               return;
            end if;
         end;
      elsif In_Spec then
         Fail (Stream, S, Front_Syntax_Error);
         return;
      elsif Ghost_Declared or else Info.Is_Ghost then
         Skip_Ghost_Body (Stream, S);
         return;
      end if;

      if Found_F then
         if S.Funcs (F_Id).Defined then
            Fail (Stream, S, Front_Duplicate_Symbol);
            S.Err_Line := Decl_Line;
            S.Err_Col  := 1;
            return;
         end if;
         declare
            Prior : constant Func_Sym := S.Funcs (F_Id);
         begin
            if Prior.Param_Count /= P_Count
              or else Prior.Has_Return /= Is_Func
              or else Prior.Return_Type /= Ret_T
              or else not Same_Ident (Prior.Return_Name, Ret_Name)
              or else (for some K in Param_Index =>
                         K < P_Count and then
                         (Prior.Param_Types (K) /= P_Types (K)
                          or else Prior.Param_Modes (K) /= P_Modes (K)
                          or else Prior.Param_Target_Types (K) /= P_Targets (K)
                          or else not Same_Ident (Prior.Param_Names (K), P_Names (K))
                          or else not Same_Ident (Prior.Type_Names (K), T_Names (K))))
            then
               Fail (Stream, S, Front_Type_Error);
               S.Err_Line := Decl_Line;
               S.Err_Col  := 1;
               return;
            end if;
         end;
      else
         if S.Func_Count = Max_Funcs then
            Fail (Stream, S, Front_Limit_Exceeded);
            return;
         end if;
         F_Id := S.Func_Count;
         S.Func_Count := S.Func_Count + 1;
         S.Funcs (F_Id) := Profile;
      end if;

      S.Funcs (F_Id).Defined := True;
      Module.Funcs (F_Id) :=
        (Param_Count => P_Count,
         Param_Types => P_Types,
         Has_Return  => Is_Func,
         Return_Type => Ret_T,
         VReg_Count  => P_Count,
         Block_Count => 1,
         others      => <>);
      S.Local_Count := 0;
      for K in Param_Index loop
         if K < P_Count then
            Module.Funcs (F_Id).VReg_Types (K) := P_Types (K);
            if P_Modes (K) = Param_In then
               S.Locals (K) :=
                 (Name => P_Names (K), Kind => P_Types (K), VReg => K,
                  Is_Const => True, Is_Param => True, others => <>);
            else
               S.Locals (K) :=
                 (Name => P_Names (K), Kind => P_Types (K), VReg => K,
                  Is_Const => True, Is_Param => True, Is_Out_Param => True,
                  Target_Kind => P_Targets (K), others => <>);
            end if;
            S.Local_Count := S.Local_Count + 1;
         end if;
      end loop;

      S.In_Func    := True;
      S.Cur_Func   := F_Id;
      S.Cur_BB     := 0;
      S.Cur_Closed := False;
      S.Loop_Depth := 0;

      if Expr_Function then
         declare
            Val : Expr_Val;
         begin
            S.Pos := Expr_Start;
            Expect (Stream, S, Tok_LParen);
            Parse_Expr (Stream, S, Module, Max_Parse_Depth, Val);
            Expect (Stream, S, Tok_RParen);
            Coerce_To_Type (Stream, S, Module, Val, Ret_T);
            if S.Err = Front_OK and then S.Pos /= Expr_End then
               Fail (Stream, S, Front_Syntax_Error);
            end if;
            Close_BB (S, Module, Make_Ret_Val (Val.Reg));
            S.Pos := Body_End;
            S.In_Func := False;
            S.Local_Count := 0;
            return;
         end;
      end if;

      declare
         Saved_Types  : constant Natural := S.Type_Count;
         Saved_Consts : constant Natural := S.Const_Count;
      begin
         Parse_Local_Decls (Stream, S, Module);
         Expect (Stream, S, Kw_Begin);
         Parse_Stmt_List (Stream, S, Module, Max_Parse_Depth);
         S.Type_Count  := Saved_Types;
         S.Const_Count := Saved_Consts;
      end;


      if S.Err = Front_OK and then not S.Cur_Closed then
         if Is_Func then
            Fail (Stream, S, Front_Syntax_Error);
         else
            Close_BB (S, Module, Make_Ret_Void);
         end if;
      end if;

      Expect (Stream, S, Kw_End);
      if Cur_Tok (Stream, S).Kind = Tok_Ident then
         Advance (Stream, S);
      end if;
      Expect (Stream, S, Tok_Semi);

      S.In_Func     := False;
      S.Local_Count := 0;
      S.Loop_Depth  := 0;
   end Parse_Subprogram;

   procedure Reject_Assumptions (Stream : Token_Stream; S : in out Parser_State) is
   begin
      for I in Token_Index loop
         if I + 1 < Stream.Count
           and then Stream.Tokens (I).Kind = Kw_Pragma
           and then Same_Ident (Stream.Tokens (I + 1).Ident, Make_Ident ("ASSUME"))
         then
            S.Err := Front_Forbidden_Construct;
            S.Err_Line := Stream.Tokens (I).Line;
            S.Err_Col  := Stream.Tokens (I).Column;
            return;
         end if;
      end loop;
   end Reject_Assumptions;

   procedure Parse_Unit
     (Stream  : Token_Stream;
      S       : in out Parser_State;
      Module  : in out IR_Module;
      In_Spec : Boolean)
   with
     Global => null,
     Post   => S.Pos >= S.Pos'Old
   is
      Pkg_Name : Ident_Name;
      Info     : Aspect_Info;
   begin
      Reset_Context (S);
      Reject_Assumptions (Stream, S);
      if S.Err /= Front_OK then
         return;
      end if;
      while S.Err = Front_OK and then S.Pos + 1 < Stream.Count loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            P0 : constant Token_Index := S.Pos;
            K  : constant Token_Kind  := Cur_Tok (Stream, S).Kind;
         begin
            if K = Kw_With or else K = Kw_Use then
               declare
                  Is_With : constant Boolean := K = Kw_With;
               begin
                  Advance (Stream, S);
                  loop
                     pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                     pragma Loop_Variant (Increases => S.Pos);
                     declare
                        Start_Pos  : constant Token_Index := S.Pos;
                        Clause_Pkg : Ident_Name;
                     begin
                        Parse_Qualified_Name (Stream, S, Clause_Pkg);
                        if S.Err /= Front_OK then
                           return;
                        end if;
                        if S.Pos <= Start_Pos then
                           Fail (Stream, S, Front_Syntax_Error);
                           return;
                        end if;
                        if Is_With then
                           Context_With (Stream, S, Clause_Pkg);
                        else
                           Context_Use (Stream, S, Clause_Pkg);
                        end if;
                        if S.Err /= Front_OK then
                           return;
                        end if;
                     end;
                     exit when Cur_Tok (Stream, S).Kind /= Tok_Comma;
                     Advance (Stream, S);
                  end loop;
                  Expect (Stream, S, Tok_Semi);
               end;
            elsif K = Kw_Pragma then
               Parse_Pragma (Stream, S);
            else
               exit;
            end if;
            exit when S.Pos <= P0;
         end;
      end loop;

      Expect (Stream, S, Kw_Package);
      if not In_Spec then
         Expect (Stream, S, Kw_Body);
      end if;
      Parse_Qualified_Name (Stream, S, Pkg_Name);
      if S.Err = Front_OK then
         Begin_Package_Unit (Stream, S, Pkg_Name, Is_Body => not In_Spec);
         if S.Err /= Front_OK then
            return;
         end if;
      end if;

      Parse_Aspects (Stream, S, Info);
      if S.Err = Front_OK
        and then (Info.Has_Address or else Info.Has_Size or else Info.Is_Imported or else Info.Is_Volatile)
      then
         Fail (Stream, S, Front_Syntax_Error);
         return;
      end if;
      Expect (Stream, S, Kw_Is);
      if S.Err /= Front_OK then
         return;
      end if;

      while S.Err = Front_OK
        and then Cur_Tok (Stream, S).Kind /= Kw_End
        and then Cur_Tok (Stream, S).Kind /= Tok_EOF
        and then S.Pos + 1 < Stream.Count
      loop
         pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
         pragma Loop_Variant (Increases => S.Pos);
         declare
            P0 : constant Token_Index := S.Pos;
            K  : constant Token_Kind  := Cur_Tok (Stream, S).Kind;
         begin
            if K = Tok_Forbidden then
               Fail (Stream, S, Front_Forbidden_Construct);
               return;
            elsif K = Kw_Private and then In_Spec then
               Advance (Stream, S);
            elsif K = Kw_Use then
               Advance (Stream, S);
               loop
                  pragma Loop_Invariant (S.Pos >= S.Pos'Loop_Entry);
                  pragma Loop_Variant (Increases => S.Pos);
                  declare
                     Start_Pos  : constant Token_Index := S.Pos;
                     Clause_Pkg : Ident_Name;
                  begin
                     Parse_Qualified_Name (Stream, S, Clause_Pkg);
                     if S.Err /= Front_OK then
                        return;
                     end if;
                     if S.Pos <= Start_Pos then
                        Fail (Stream, S, Front_Syntax_Error);
                        return;
                     end if;
                     Context_Use (Stream, S, Clause_Pkg);
                     if S.Err /= Front_OK then
                        return;
                     end if;
                  end;
                  exit when Cur_Tok (Stream, S).Kind /= Tok_Comma;
                  Advance (Stream, S);
               end loop;
               Expect (Stream, S, Tok_Semi);
            elsif K = Kw_Type then
               Parse_Type_Decl (Stream, S);
            elsif K = Kw_Subtype then
               Parse_Subtype_Decl (Stream, S);
            elsif K = Kw_For then
               Parse_Rep_Clause (Stream, S);
            elsif K = Kw_Pragma then
               Parse_Pragma (Stream, S);
            elsif K in Kw_Function | Kw_Procedure then
               Parse_Subprogram (Stream, S, Module, In_Spec);
            elsif K = Tok_Ident then
               Parse_Package_Obj_Decl (Stream, S, Module);
            else
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
            exit when S.Pos <= P0;
         end;
      end loop;

      Expect (Stream, S, Kw_End);
      if Cur_Tok (Stream, S).Kind = Tok_Ident then
         declare
            End_Name : Ident_Name;
         begin
            Parse_Qualified_Name (Stream, S, End_Name);
            if S.Err = Front_OK and then not Same_Ident (End_Name, Pkg_Name) then
               Fail (Stream, S, Front_Syntax_Error);
               return;
            end if;
         end;
      end if;
      Expect (Stream, S, Tok_Semi);
      if S.Err = Front_OK and then Cur_Tok (Stream, S).Kind /= Tok_EOF then
         Fail (Stream, S, Front_Syntax_Error);
      end if;
   end Parse_Unit;

   procedure Scan_Unit_Name
     (Stream : Token_Stream; Name : out Ident_Name; Found : out Boolean; Line : out Positive)
   with
     Global => null,
     Post   => Name.Len <= Max_Ident_Len
   is
      I : Natural := 0;
   begin
      Name  := Empty_Ident;
      Found := False;
      Line  := 1;
      while I < Stream.Count loop
         pragma Loop_Invariant (I <= Stream.Count);
         pragma Loop_Variant (Increases => I);
         if Stream.Tokens (I).Kind = Kw_Package then
            declare
               J : Natural := I + 1;
            begin
               if J < Stream.Count and then Stream.Tokens (J).Kind = Kw_Body then
                  J := J + 1;
               end if;
               if J < Stream.Count and then Stream.Tokens (J).Kind = Tok_Ident then
                  Name  := Stream.Tokens (J).Ident;
                  Line  := Stream.Tokens (J).Line;
                  Found := True;
                  return;
               end if;
            end;
         end if;
         I := I + 1;
      end loop;
   end Scan_Unit_Name;

   procedure Compile_Packages
     (Sources : Package_List;
      Count   : Package_Count_T;
      Module  : out IR_Module;
      Result  : out Compile_Result;
      Allow_External : Boolean := False)
   is
      Stream    : Token_Stream;
      S         : Parser_State;
      Lex_St    : Lex_Status;
      L_Line    : Positive;
      L_Col     : Positive;
      V_Res     : Verify_Result;
      Names     : array (Package_Index) of Ident_Name := (others => Empty_Ident);
      Name_Line : array (Package_Index) of Positive := (others => 1);
      Has_Name  : array (Package_Index) of Boolean := (others => False);
      Scanned   : Ident_Name;
      Sc_Found  : Boolean;
      Sc_Line   : Positive;
      Added     : Boolean;
   begin
      Module := (others => <>);
      Result := (others => <>);
      Seed_Builtin_Types (Stream, S);

      --  Phase 0: reserve every supplied package name before any declaration
      --  is parsed. This makes forward with-clauses legal and lets the IR
      --  verifier diagnose a circular cross-package call graph.
      for K in Package_Index loop
         if K < Count then
            if Sources (K).Spec.Len > 0 then
               Tokenize (Sources (K).Spec.Text (1 .. Sources (K).Spec.Len), Stream, Lex_St, L_Line, L_Col);
               if Lex_St /= Lex_OK then
                  Result := (Err => Front_Lex_Error, Line => L_Line, Column => L_Col,
                           Unit => K, In_Body => False,
                           Func_Names => (others => Empty_Ident), others => <>);
                  return;
               end if;
               Scan_Unit_Name (Stream, Scanned, Sc_Found, Sc_Line);
               if not Sc_Found then
                  Result := (Err => Front_Syntax_Error, Line => Sc_Line, Column => 1,
                           Unit => K, In_Body => False,
                           Func_Names => (others => Empty_Ident), others => <>);
                  return;
               end if;
               Names (K) := Scanned;
               Name_Line (K) := Sc_Line;
               Has_Name (K) := True;
            end if;
            if Sources (K).Body_Src.Len > 0 then
               Tokenize (Sources (K).Body_Src.Text (1 .. Sources (K).Body_Src.Len), Stream, Lex_St, L_Line, L_Col);
               if Lex_St /= Lex_OK then
                  Result := (Err => Front_Lex_Error, Line => L_Line, Column => L_Col,
                           Unit => K, In_Body => True,
                           Func_Names => (others => Empty_Ident), others => <>);
                  return;
               end if;
               Scan_Unit_Name (Stream, Scanned, Sc_Found, Sc_Line);
               if not Sc_Found then
                  Result := (Err => Front_Syntax_Error, Line => Sc_Line, Column => 1,
                           Unit => K, In_Body => True,
                           Func_Names => (others => Empty_Ident), others => <>);
                  return;
               end if;
               if Has_Name (K) and then not Same_Ident (Scanned, Names (K)) then
                  Result := (Err => Front_Syntax_Error, Line => Sc_Line, Column => 1,
                           Unit => K, In_Body => True,
                           Func_Names => (others => Empty_Ident), others => <>);
                  return;
               end if;
               Names (K) := Scanned;
               Name_Line (K) := Sc_Line;
               Has_Name (K) := True;
            end if;
            if not Has_Name (K) then
               Result := (Err => Front_Syntax_Error, Line => 1, Column => 1,
                          Unit => K, In_Body => False,
                          Func_Names => (others => Empty_Ident), others => <>);
               return;
            end if;
            Add_Package (S, Names (K), Added);
            if not Added then
               Result := (Err => Front_Duplicate_Symbol, Line => Name_Line (K),
                          Column => 1, Unit => K, In_Body => False,
                          Func_Names => (others => Empty_Ident), others => <>);
               return;
            end if;
         end if;
      end loop;

      --  Phase 1: parse every specification first so bodies can call
      --  subprograms declared by any supplied package.
      for K in Package_Index loop
         if K < Count and then Sources (K).Spec.Len > 0 then
            Tokenize (Sources (K).Spec.Text (1 .. Sources (K).Spec.Len), Stream, Lex_St, L_Line, L_Col);
            if Lex_St /= Lex_OK then
               Result := (Err => Front_Lex_Error, Line => L_Line, Column => L_Col,
                           Unit => K, In_Body => False,
                           Func_Names => (others => Empty_Ident), others => <>);
               return;
            end if;
            S.Expected_Name := Names (K);
            S.Pos := 0;
            Parse_Unit (Stream, S, Module, In_Spec => True);
            if S.Err /= Front_OK then
               Result := (Err => S.Err, Line => S.Err_Line, Column => S.Err_Col,
                          Unit => K, In_Body => False,
                          Func_Names => (others => Empty_Ident), others => <>);
               return;
            end if;
         end if;
      end loop;

      --  Phase 2: lower every package body into the same IR module.
      for K in Package_Index loop
         if K < Count and then Sources (K).Body_Src.Len > 0 then
            Tokenize (Sources (K).Body_Src.Text (1 .. Sources (K).Body_Src.Len), Stream, Lex_St, L_Line, L_Col);
            if Lex_St /= Lex_OK then
               Result := (Err => Front_Lex_Error, Line => L_Line, Column => L_Col,
                           Unit => K, In_Body => True,
                           Func_Names => (others => Empty_Ident), others => <>);
               return;
            end if;
            S.Expected_Name := Names (K);
            S.Pos := 0;
            Parse_Unit (Stream, S, Module, In_Spec => False);
            if S.Err /= Front_OK then
               Result := (Err => S.Err, Line => S.Err_Line, Column => S.Err_Col,
                          Unit => K, In_Body => True,
                          Func_Names => (others => Empty_Ident), others => <>);
               return;
            end if;
         end if;
      end loop;

      Module.Func_Count := S.Func_Count;
      for Fi in Func_Id loop
         if Fi < S.Func_Count then
            if not S.Funcs (Fi).Defined then
               if not Allow_External then
                  Result := (Err => Front_Undefined_Symbol,
                             Line => S.Funcs (Fi).Decl_Line, Column => 1,
                             Func_Names => (others => Empty_Ident), others => <>);
                  return;
               end if;
               --  Separate compilation: a declared but externally supplied
               --  subprogram gets a type-correct placeholder body. The linker
               --  replaces it when the defining object is present; a module
               --  that is executed without that object still satisfies the IR
               --  verifier and simply returns a zero value.
               declare
                  F : IR_Function renames Module.Funcs (Fi);
                  P_Count : constant Param_Count_T := S.Funcs (Fi).Param_Count;
               begin
                  F := (Param_Count => P_Count,
                        Param_Types => S.Funcs (Fi).Param_Types,
                        Has_Return  => S.Funcs (Fi).Has_Return,
                        Return_Type => S.Funcs (Fi).Return_Type,
                        VReg_Count  => P_Count,
                        Block_Count => 1,
                        others      => <>);
                  for P in Param_Index loop
                     if P < P_Count then
                        F.VReg_Types (P) := F.Param_Types (P);
                     end if;
                  end loop;
                  if F.Has_Return then
                     if F.VReg_Count = Max_VRegs then
                        Result := (Err => Front_Limit_Exceeded,
                                   Line => S.Funcs (Fi).Decl_Line, Column => 1,
                                   Func_Names => (others => Empty_Ident),
                                   others => <>);
                        return;
                     end if;
                     F.VReg_Types (F.VReg_Count) := F.Return_Type;
                     F.Insts (0) := Make_Const (F.VReg_Count, 0);
                     F.Inst_Count := 1;
                     F.Blocks (0) :=
                       (First_Inst => 0, Inst_Count => 1,
                        Term => Make_Ret_Val (F.VReg_Count));
                     F.VReg_Count := F.VReg_Count + 1;
                  else
                     F.Blocks (0) :=
                       (First_Inst => 0, Inst_Count => 0, Term => Make_Ret_Void);
                  end if;
               end;
            end if;
            Result.Func_Names (Fi) := S.Funcs (Fi).Name;
         end if;
      end loop;

      V_Res := Verify_Module (Module);
      if not V_Res.OK then
         Result :=
           (Err        => (if V_Res.Err = Err_Recursion_Detected
                           then Front_Recursion_Detected else Front_IR_Verify_Failed),
            Line       => 1,
            Column     => 1,
            Func_Names => (others => Empty_Ident), others => <>);
         return;
      end if;

      Result.Err       := Front_OK;
      Result.Line      := 1;
      Result.Column    := 1;
      Result.Pkg_Count := Count;
      for K in Package_Index loop
         if K < Count then
            Result.Pkg_Names (K) := Names (K);
         end if;
      end loop;
      for G in Global_Id loop
         if G < S.Global_Count then
            Result.Global_Names (G) := S.Globals (G).Name;
         end if;
      end loop;
   end Compile_Packages;

   procedure Compile_Sources
     (Spec_Src : String;
      Body_Src : String;
      Module   : out IR_Module;
      Result   : out Compile_Result)
   is
      Sources : Package_List := (others => <>);
   begin
      Sources (0).Spec.Len := Spec_Src'Length;
      if Spec_Src'Length > 0 then
         Sources (0).Spec.Text (1 .. Spec_Src'Length) := Spec_Src;
      end if;
      Sources (0).Body_Src.Len := Body_Src'Length;
      if Body_Src'Length > 0 then
         Sources (0).Body_Src.Text (1 .. Body_Src'Length) := Body_Src;
      end if;
      Compile_Packages (Sources, 1, Module, Result);
   end Compile_Sources;

end Rujitsu_Front_Lower;
