with Rujitsu_IR;          use Rujitsu_IR;
with Rujitsu_IR_Verify;   use Rujitsu_IR_Verify;
with Rujitsu_Front_Lex;   use Rujitsu_Front_Lex;
with Rujitsu_Front_State;

--  SPARK Silver+ Mini-SPARK v0 parser, typechecker, and lowering to D800-IR.
--  Accepts optional package specification (.ads) and required package body (.adb),
--  erases GNATprove-verified contracts/pragmas, rejects forbidden Ada constructs
--  (pragma Assume, exceptions, access/new, tasking, floats, generics), and verifies
--  the resulting IR module with Rujitsu_IR_Verify.Verify_Module.
package Rujitsu_Front_Lower with SPARK_Mode is

   subtype Front_Error is Rujitsu_Front_State.Front_Error;
   use all type Rujitsu_Front_State.Front_Error;

   type Func_Name_Array is array (Func_Id) of Ident_Name;
   type Global_Name_Array is array (Global_Id) of Ident_Name;
   type Package_Name_Array is array (Rujitsu_Front_State.Package_Idx) of Ident_Name;

   type Compile_Result is record
      Err           : Front_Error     := Front_OK;
      Line          : Positive        := 1;
      Column        : Positive        := 1;
      Unit          : Rujitsu_Front_State.Package_Idx := 0;
      In_Body       : Boolean         := False;
      Pkg_Count     : Rujitsu_Front_State.Package_Count_T := 0;
      Pkg_Names     : Package_Name_Array := (others => Empty_Ident);
      Func_Names    : Func_Name_Array := (others => Empty_Ident);
      Global_Names  : Global_Name_Array := (others => Empty_Ident);
   end record;

   Max_Source_Len : constant := 65_536;
   subtype Source_Len is Natural range 0 .. Max_Source_Len;
   Max_Packages   : constant := Rujitsu_Front_State.Max_Packages;
   subtype Package_Index is Rujitsu_Front_State.Package_Idx;
   subtype Package_Count_T is Rujitsu_Front_State.Package_Count_T;

   --  Fixed-capacity source text for one unit. Keeping the text in a bounded
   --  record lets the CLI pass a dependency-ordered package array without heap.
   type Source_Text is record
      Len  : Source_Len := 0;
      Text : String (1 .. Max_Source_Len) := (others => ' ');
   end record;

   type Package_Source is record
      Spec     : Source_Text := (others => <>);
      Body_Src : Source_Text := (others => <>);
   end record;

   type Package_List is array (Package_Index) of Package_Source;

   procedure Compile_Sources
     (Spec_Src : String;
      Body_Src : String;
      Module   : out IR_Module;
      Result   : out Compile_Result)
   with
     Global => null,
     Pre    => Spec_Src'Length <= 65_536
       and then Spec_Src'Last < Integer'Last
       and then Body_Src'Length <= 65_536
       and then Body_Src'Last < Integer'Last,
     Post   =>
       (if Result.Err = Front_OK then Is_Valid_Module (Module));

   procedure Compile_Packages
     (Sources : Package_List;
      Count   : Package_Count_T;
      Module  : out IR_Module;
      Result  : out Compile_Result;
      Allow_External : Boolean := False)
   with
     Global => null,
     Pre    => Count in 1 .. Max_Packages,
     Post   =>
       (if Result.Err = Front_OK then Is_Valid_Module (Module));

end Rujitsu_Front_Lower;
