with Rujitsu_IR;        use Rujitsu_IR;
with Rujitsu_IR_Verify; use Rujitsu_IR_Verify;

--  D800-IR optimizer: safe, per-basic-block constant folding, copy propagation
--  and dead pure instruction elimination.
--
--  Optimizations never touch Op_Load / Op_Store / Op_Call / Op_Barrier /
--  Op_Sys_Read / Op_Sys_Write / Op_Sys_Ctrl, and never rewrite, fold or remove
--  an instruction carrying Is_Volatile => True. Volatile MMIO sequences keep
--  their exact order.
--
--  Facts are tracked strictly within one basic block. A VReg holding a known
--  U32 constant is invalidated on any re-definition and at every block start;
--  copy aliases are invalidated when either the alias or its origin is
--  re-defined. The resulting module is handed back through Rujitsu_IR_Verify;
--  Ok is True only when Verify_Module accepts every function and call edge.
package Rujitsu_IR_Opt with SPARK_Mode, Pure is

   type Opt_Stats is record
      Folded_Count     : Natural := 0;
      Propagated_Count : Natural := 0;
      Removed_Count    : Natural := 0;
      --  Instructions actually reachable through the basic blocks, before
      --  and after optimization (block terminators are not counted).
      Insts_Before     : Natural := 0;
      Insts_After      : Natural := 0;
   end record;

   procedure Optimize_Module
     (M     : in out IR_Module;
      Stats : out Opt_Stats;
      Ok    : out Boolean)
   with
     Pre  => Is_Valid_Module (M),
     Post => (if Ok then Is_Valid_Module (M));

end Rujitsu_IR_Opt;
