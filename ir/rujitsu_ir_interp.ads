with Rujitsu_Types;     use Rujitsu_Types;
with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_IR_Verify; use Rujitsu_IR_Verify;

--  SPARK Silver+ reference interpreter for D800-IR.
--  Provides the executable oracle for differential verification against the
--  TX19A and FR80 backends running in Nikon Hacker's CpuProbe.
package Rujitsu_IR_Interp with SPARK_Mode is

   Mem_Size       : constant := 8192;
   Max_Call_Depth : constant := Max_Funcs;

   subtype Mem_Index is Natural range 0 .. Mem_Size - 1;
   type Mem_Array is array (Mem_Index) of U8;

   type Arg_Values is array (Param_Index) of U32;

   type Exec_Status is
     (Status_OK,
      Status_Step_Limit,
      Status_Stack_Overflow,
      Status_Call_Depth,
      Status_Recursive_Call,
      Status_Div_By_Zero,
      Status_Signed_Div_Overflow,
      Status_Mem_Out_Of_Bounds,
      Status_Mem_Unaligned,
      Status_Unsupported_Sys_Op);

   type Machine_Memory is record
      Base : U32       := 16#0002_0000#;
      Data : Mem_Array := (others => 0);
   end record;

   type Exec_Result is record
      Status     : Exec_Status := Status_OK;
      Has_Return : Boolean     := False;
      Return_Val : U32         := 0;
      Steps      : Natural     := 0;
   end record;

   procedure Init_Memory (Mem : out Machine_Memory; Base : U32 := 16#0002_0000#);

   procedure Write_Mem_U32
     (Mem    : in out Machine_Memory;
      Addr   : U32;
      Val    : U32;
      OK     : out Boolean);

   procedure Read_Mem_U32
     (Mem    : Machine_Memory;
      Addr   : U32;
      Val    : out U32;
      OK     : out Boolean);

   procedure Load_Module_Globals
     (M   : IR_Module;
      Mem : in out Machine_Memory;
      OK  : out Boolean)
   with
     Pre  => Is_Valid_Module (M),
     Post => (if not OK then Mem = Mem'Old);

   procedure Execute_Function
     (M          : IR_Module;
      Entry_Func : Func_Id;
      Args       : Arg_Values;
      Mem        : in out Machine_Memory;
      Step_Limit : Positive;
      Result     : out Exec_Result)
   with
     Pre => Is_Valid_Module (M) and then Entry_Func < M.Func_Count;

end Rujitsu_IR_Interp;
