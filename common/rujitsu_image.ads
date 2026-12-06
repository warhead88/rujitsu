with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_IR_Verify; use Rujitsu_IR_Verify;
with Rujitsu_Code_Buf;  use Rujitsu_Code_Buf;

--  Static section layout and target image assembly for D800-IR modules.
--
--  The flat target image is laid out as
--
--     Code_Base + 0                .. .text (Code_Size bytes)
--     Code_Base + Init_ROM_Offset  .. .rodata/.data load image (Init_Len bytes)
--
--  Init_ROM_Offset is Code_Size rounded up to a 4-byte boundary. Initialized
--  globals point into the load image at Init_ROM_Offset + Global.Init_Offset
--  (a big-endian byte string copied from Module.Init_Pool). Globals without
--  initializer bytes live in .bss and are zeroed at run time; volatile MMIO
--  globals are omitted from both lists and are never touched.
--
--  All address arithmetic is checked against the 32-bit address space and the
--  fixed image capacity before a layout is reported OK.
package Rujitsu_Image with SPARK_Mode, Pure is

   Max_Image_Bytes : constant := Max_Code_Bytes;

   subtype Image_Length is Natural range 0 .. Max_Image_Bytes;

   type Global_Offset_Array is array (Global_Id) of Natural;
   type Global_Addr_Array   is array (Global_Id) of U32;
   type Global_Size_Array   is array (Global_Id) of U32;
   type Global_Flag_Array   is array (Global_Id) of Boolean;

   type Image_Layout is record
      OK               : Boolean             := False;
      Code_Base        : U32                 := 0;
      Code_Size        : Image_Length        := 0;
      Init_ROM_Addr    : U32                 := 0;
      Init_ROM_Offset  : Image_Length        := 0;
      Init_Len         : Init_Len_T          := 0;
      Total_Image_Size : Image_Length        := 0;
      --  The startup stub is always placed at offset 0; Entry_Offset records
      --  the call target reached after the data sections are initialized.
      Entry_Offset     : Natural             := 0;
      Rom_Offset       : Global_Offset_Array := (others => 0);
      Rom_Valid        : Global_Flag_Array   := (others => False);
      Bss_Addr         : Global_Addr_Array   := (others => 0);
      Bss_Size         : Global_Size_Array   := (others => 0);
      Bss_Valid        : Global_Flag_Array   := (others => False);
   end record;

   --  A global receives initializer bytes exactly when it has a load image.
   function Needs_Init_Copy (G : Global_Desc) return Boolean is
     (G.Has_Init and then not G.Is_Volatile);

   --  A global is zeroed only when it is a writable .bss object. Volatile
   --  MMIO globals keep whatever value the device or test harness supplies.
   function Needs_Zero (G : Global_Desc) return Boolean is
     (not G.Has_Init
      and then G.Section = Sec_Bss
      and then not G.Is_Volatile);

   function Align_Up4 (N : Image_Length) return Image_Length
   with
     Pre  => N <= Max_Image_Bytes,
     Post => Align_Up4'Result mod 4 = 0
       and then Align_Up4'Result >= N
       and then Align_Up4'Result <= Max_Image_Bytes;

   --  Coherence predicate shared by the layout producer and its consumers.
   function Is_Coherent_Layout (M : IR_Module; L : Image_Layout) return Boolean is
     (Is_Valid_Module (M)
      and then L.OK
      and then L.Total_Image_Size = L.Init_ROM_Offset + Natural (L.Init_Len)
      and then L.Init_ROM_Offset = Align_Up4 (L.Code_Size)
      and then L.Init_ROM_Offset mod 4 = 0
      and then L.Init_ROM_Addr = L.Code_Base + U32 (L.Init_ROM_Offset)
      and then L.Code_Base <= U32'Last - U32 (L.Total_Image_Size)
      and then L.Init_Len = M.Init_Len
      and then
        (for all G in Global_Id =>
           (if G < M.Global_Count then
              L.Rom_Valid (G) = Needs_Init_Copy (M.Globals (G))
              and then L.Bss_Valid (G) = Needs_Zero (M.Globals (G))
              and then L.Bss_Addr (G) = M.Globals (G).Addr
              and then
                (if L.Bss_Valid (G) then
                   L.Bss_Size (G) = M.Globals (G).Size_Bytes)
              and then
                (if L.Rom_Valid (G) then
                   L.Rom_Offset (G) =
                     L.Init_ROM_Offset + Natural (M.Globals (G).Init_Offset))
              and then L.Rom_Offset (G) <= L.Total_Image_Size
              and then
                L.Code_Base <= U32'Last - U32 (L.Rom_Offset (G)))));

   --  Compute a verified flat image layout for an already valid module.
   --  Code_Size is the byte length of the complete code prefix (startup stub
   --  and all functions) before the section load image.
   procedure Compute_Layout
     (M         : IR_Module;
      Code_Base : U32;
      Code_Size : Image_Length;
      Layout    : out Image_Layout)
   with
     Pre  => Is_Valid_Module (M)
       and then Code_Base <= U32'Last - U32 (Max_Image_Bytes),
     Post =>
       (if Layout.OK then
          Is_Coherent_Layout (M, Layout)
          and then Layout.Code_Base = Code_Base
          and then Layout.Code_Size = Code_Size
          and then Layout.Init_ROM_Offset = Align_Up4 (Code_Size));

   --  Absolute address of a global's initializer bytes inside the image.
   function Rom_Addr (L : Image_Layout; G : Global_Id) return U32
   with
     Pre  => L.OK
       and then L.Rom_Valid (G)
       and then L.Rom_Offset (G) <= Max_Image_Bytes
       and then L.Code_Base <= U32'Last - U32 (L.Rom_Offset (G)),
     Post =>
       Rom_Addr'Result = L.Code_Base + U32 (L.Rom_Offset (G))
       and then Rom_Addr'Result <= U32'Last;

   --  Copy the code prefix and append the initialized-data load image.
   procedure Assemble
     (M    : IR_Module;
      Code : Code_Buffer;
      L    : Image_Layout;
      Img  : out Code_Buffer)
   with
     Pre  => Is_Coherent_Layout (M, L)
       and then not Code.Overflow
       and then Code.Len = L.Code_Size,
     Post =>
       not Img.Overflow
       and then Img.Len = L.Total_Image_Size
       and then
         (for all K in Code_Index =>
            (if K < Code.Len then Img.Data (K) = Code.Data (K)))
       and then
         (for all K in Init_Index =>
            (if K < Natural (M.Init_Len) then
               Img.Data (L.Init_ROM_Offset + K) = M.Init_Pool (K)));

end Rujitsu_Image;
