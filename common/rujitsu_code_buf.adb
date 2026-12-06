package body Rujitsu_Code_Buf with SPARK_Mode is

   procedure Reset (Buf : out Code_Buffer) is
   begin
      Buf := (Data => (others => 0), Len => 0, Overflow => False);
   end Reset;

   procedure Emit_U16 (Buf : in out Code_Buffer; Val : U16) is
   begin
      if Buf.Overflow or else Buf.Len > Max_Code_Bytes - 2 then
         Buf.Overflow := True;
         return;
      end if;
      Buf.Data (Buf.Len)     := U8 (Shift_Right (Val, 8) and 16#FF#);
      Buf.Data (Buf.Len + 1) := U8 (Val and 16#FF#);
      Buf.Len := Buf.Len + 2;
   end Emit_U16;

   procedure Emit_U32 (Buf : in out Code_Buffer; Val : U32) is
   begin
      if Buf.Overflow or else Buf.Len > Max_Code_Bytes - 4 then
         Buf.Overflow := True;
         return;
      end if;
      Buf.Data (Buf.Len)     := U8 (Shift_Right (Val, 24) and 16#FF#);
      Buf.Data (Buf.Len + 1) := U8 (Shift_Right (Val, 16) and 16#FF#);
      Buf.Data (Buf.Len + 2) := U8 (Shift_Right (Val, 8) and 16#FF#);
      Buf.Data (Buf.Len + 3) := U8 (Val and 16#FF#);
      Buf.Len := Buf.Len + 4;
   end Emit_U32;

   procedure Patch_U16 (Buf : in out Code_Buffer; Offset : Natural; Val : U16) is
   begin
      Buf.Data (Offset)     := U8 (Shift_Right (Val, 8) and 16#FF#);
      Buf.Data (Offset + 1) := U8 (Val and 16#FF#);
   end Patch_U16;

   procedure Patch_U32 (Buf : in out Code_Buffer; Offset : Natural; Val : U32) is
   begin
      Buf.Data (Offset)     := U8 (Shift_Right (Val, 24) and 16#FF#);
      Buf.Data (Offset + 1) := U8 (Shift_Right (Val, 16) and 16#FF#);
      Buf.Data (Offset + 2) := U8 (Shift_Right (Val, 8) and 16#FF#);
      Buf.Data (Offset + 3) := U8 (Val and 16#FF#);
   end Patch_U32;

end Rujitsu_Code_Buf;
