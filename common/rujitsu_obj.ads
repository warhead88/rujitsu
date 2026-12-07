with Rujitsu_Front_Lex; use Rujitsu_Front_Lex;

--  Rujitsu v1.0 deterministic object container and linker metadata.
--
--  An .rjobj file is a line-oriented, human-readable container. It records the
--  selected camera/ISA profile, the package specifications and bodies, the
--  exported function symbols and the primary entry name. The linker loads one
--  or more containers, re-validates the combined package set through the
--  Mini-SPARK frontend, verifies the resulting D800-IR module and emits a
--  target image. Encoding is independent of host paths and timestamps, so the
--  same sources always produce byte-identical objects.
package Rujitsu_Obj with SPARK_Mode is

   Max_Obj_Packages : constant := 24;
   Max_Obj_Symbols  : constant := 64;
   Max_Obj_Source   : constant := 65_536;
   Max_Obj_Chars    : constant := 2_097_152;

   type Target_Kind is (Target_None, Target_TX19A, Target_FR80);

   type Profile_Kind is
     (Profile_None,
      Profile_D800_TX19A,
      Profile_Generic_TX19A,
      Profile_D800_FR80,
      Profile_Generic_FR80);

   function Profile_Text (P : Profile_Kind) return String is
     (case P is
         when Profile_None         => "none",
         when Profile_D800_TX19A   => "d800-tx19a",
         when Profile_Generic_TX19A => "generic-tx19a",
         when Profile_D800_FR80    => "d800-fr80",
         when Profile_Generic_FR80 => "generic-fr80");

   function Target_Text (T : Target_Kind) return String is
     (case T is
         when Target_None   => "none",
         when Target_TX19A  => "tx19a",
         when Target_FR80   => "fr80");

   function Profile_Target (P : Profile_Kind) return Target_Kind is
     (case P is
         when Profile_D800_TX19A | Profile_Generic_TX19A => Target_TX19A,
         when Profile_D800_FR80 | Profile_Generic_FR80   => Target_FR80,
         when Profile_None => Target_None);

   function Default_Profile (T : Target_Kind) return Profile_Kind is
     (case T is
         when Target_TX19A => Profile_D800_TX19A,
         when Target_FR80  => Profile_D800_FR80,
         when Target_None  => Profile_None);

   function Parse_Profile (S : String) return Profile_Kind;
   function Parse_Target (S : String) return Target_Kind;

   subtype Obj_Source_Len is Natural range 0 .. Max_Obj_Source;

   type Obj_Source is record
      Len  : Obj_Source_Len := 0;
      Text : String (1 .. Max_Obj_Source) := (others => ' ');
   end record;

   type Obj_Package is record
      Name     : Ident_Name := Empty_Ident;
      Has_Spec : Boolean    := False;
      Has_Body : Boolean    := False;
      Spec     : Obj_Source := (others => <>);
      Body_Src : Obj_Source := (others => <>);
   end record;

   type Obj_Package_Array is array (Natural range 0 .. Max_Obj_Packages - 1) of Obj_Package;

   type Obj_Symbol is record
      Name       : Ident_Name := Empty_Ident;
      Index      : Natural    := 0;
      Is_Defined : Boolean    := False;
   end record;

   type Obj_Symbol_Array is array (Natural range 0 .. Max_Obj_Symbols - 1) of Obj_Symbol;

   type Obj_Image is record
      Profile       : Profile_Kind       := Profile_None;
      Package_Count : Natural range 0 .. Max_Obj_Packages := 0;
      Packages      : Obj_Package_Array  := (others => <>);
      Symbol_Count  : Natural range 0 .. Max_Obj_Symbols := 0;
      Symbols       : Obj_Symbol_Array   := (others => <>);
      Entry_Name    : Ident_Name         := Empty_Ident;
      Has_Entry     : Boolean            := False;
      --  Summary of the validated D800-IR module cached in this object.
      IR_Func_Count   : Natural := 0;
      IR_Global_Count : Natural := 0;
      IR_Init_Len     : Natural := 0;
      IR_Valid        : Boolean := False;
   end record;

   subtype Obj_Char_Len is Natural range 0 .. Max_Obj_Chars;

   type Obj_Text is record
      Len  : Obj_Char_Len := 0;
      Data : String (1 .. Max_Obj_Chars) := (others => ' ');
   end record;

   type Obj_Status is
     (Obj_OK,
      Obj_Too_Large,
      Obj_Bad_Header,
      Obj_Bad_Profile,
      Obj_Bad_Number,
      Obj_Bad_Source,
      Obj_Too_Many_Packages,
      Obj_Too_Many_Symbols,
      Obj_Bad_Trailer);

   procedure Encode
     (Image  : Obj_Image;
      Text   : out Obj_Text;
      Status : out Obj_Status)
   with
     Global => null,
     Post   => (if Status = Obj_OK then Text.Len > 0);

   procedure Decode
     (Text   : String;
      Image  : out Obj_Image;
      Status : out Obj_Status)
   with
     Global => null,
     Pre    => Text'First = 1 and then Text'Last in 0 .. Max_Obj_Chars;

end Rujitsu_Obj;
