with Rujitsu_Types; use Rujitsu_Types;

--  Fixed-capacity big-endian machine-code buffer shared by TX19A and FR80 backends.
package Rujitsu_Code_Buf with SPARK_Mode, Pure is

   Max_Code_Bytes : constant := 131_072;

   subtype Code_Length is Natural range 0 .. Max_Code_Bytes;
   subtype Code_Index  is Natural range 0 .. Max_Code_Bytes - 1;
   type Byte_Array is array (Code_Index) of U8;

   type Code_Buffer is record
      Data     : Byte_Array  := (others => 0);
      Len      : Code_Length := 0;
      Overflow : Boolean     := False;
   end record;

   function Read_U16 (Buf : Code_Buffer; Offset : Natural) return U16 is
     (Shift_Left (U16 (Buf.Data (Offset)), 8) or U16 (Buf.Data (Offset + 1)))
   with
     Pre => Offset <= Max_Code_Bytes - 2 and then Offset + 2 <= Buf.Len;

   function Read_U32 (Buf : Code_Buffer; Offset : Natural) return U32 is
     (Shift_Left (U32 (Buf.Data (Offset)), 24)
      or Shift_Left (U32 (Buf.Data (Offset + 1)), 16)
      or Shift_Left (U32 (Buf.Data (Offset + 2)), 8)
      or U32 (Buf.Data (Offset + 3)))
   with
     Pre => Offset <= Max_Code_Bytes - 4 and then Offset + 4 <= Buf.Len;

   procedure Reset (Buf : out Code_Buffer)
   with
     Post => Buf.Len = 0 and then not Buf.Overflow;

   procedure Emit_U16 (Buf : in out Code_Buffer; Val : U16)
   with
     Post =>
       (if Buf.Overflow'Old or else Buf.Len'Old > Max_Code_Bytes - 2 then
          Buf.Overflow
          and then Buf.Len = Buf.Len'Old
          and then Buf.Data = Buf.Data'Old
        else
          not Buf.Overflow
          and then Buf.Len = Buf.Len'Old + 2
          and then Read_U16 (Buf, Buf.Len'Old) = Val
          and then
            (for all K in Code_Index =>
               (if K < Buf.Len'Old then Buf.Data (K) = Buf.Data'Old (K))));

   procedure Emit_U32 (Buf : in out Code_Buffer; Val : U32)
   with
     Post =>
       (if Buf.Overflow'Old or else Buf.Len'Old > Max_Code_Bytes - 4 then
          Buf.Overflow
          and then Buf.Len = Buf.Len'Old
          and then Buf.Data = Buf.Data'Old
        else
          not Buf.Overflow
          and then Buf.Len = Buf.Len'Old + 4
          and then Read_U32 (Buf, Buf.Len'Old) = Val
          and then
            (for all K in Code_Index =>
               (if K < Buf.Len'Old then Buf.Data (K) = Buf.Data'Old (K))));

   procedure Patch_U16 (Buf : in out Code_Buffer; Offset : Natural; Val : U16)
   with
     Pre  => Offset <= Max_Code_Bytes - 2 and then Offset + 2 <= Buf.Len,
     Post => Buf.Len = Buf.Len'Old
       and then Buf.Overflow = Buf.Overflow'Old
       and then Read_U16 (Buf, Offset) = Val
       and then
         (for all K in Code_Index =>
            (if K < Offset or else K >= Offset + 2 then Buf.Data (K) = Buf.Data'Old (K)));

   procedure Patch_U32 (Buf : in out Code_Buffer; Offset : Natural; Val : U32)
   with
     Pre  => Offset <= Max_Code_Bytes - 4 and then Offset + 4 <= Buf.Len,
     Post => Buf.Len = Buf.Len'Old
       and then Buf.Overflow = Buf.Overflow'Old
       and then Read_U32 (Buf, Offset) = Val
       and then
         (for all K in Code_Index =>
            (if K < Offset or else K >= Offset + 4 then Buf.Data (K) = Buf.Data'Old (K)));

end Rujitsu_Code_Buf;
