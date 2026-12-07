# Mini-SPARK Language, D800-IR, and ABI Reference

This document specifies the current language subset, intermediate representation, optimization passes, target ABIs, and object format implemented by **Rujitsu 1.1**.

---

## 1. Design Principles

1. **Proof before compilation.** Programs are proved on the host with **GNATprove** (`--mode=all`) before code generation. Rujitsu erases specification contracts and Ghost code and compiles only the executable core.
2. **Heap-free, bounded compiler.** All frontend, IR, optimizer, and backend data structures use fixed-capacity arrays with no dynamic allocation and no exceptions, allowing the compiler itself to be proved at SPARK Silver+ / Gold (**4,045 / 4,045** checks, **0 warnings**).
3. **Silicon ISA Whitelist.** Neither backend may emit an instruction outside the verified intersection of vendor manuals and silicon-confirmed encodings (see [isa-whitelist.md](isa-whitelist.md)).
4. **No hidden runtime.** Compiled images are self-contained big-endian flat binaries with optional startup stubs (`.rodata`/`.data` initialization and `.bss` zeroing).

---

## 2. Mini-SPARK Language Subset

### 2.1 Supported Constructs

- **Program structure:** `package`, `package body`, `private` sections, `with` and `use` clauses, qualified names (`Pkg.Name`), multi-package builds (up to 24 packages), and separate compilation via `.rjobj`.
- **Scalar types:**
  - Modular types (`mod 2**8`, `mod 2**16`, `mod 2**32`), standard aliases `U8`, `U16`, `U32`.
  - Signed 32-bit integers (`I32`, `Integer`) and bounded range subtypes.
  - `Boolean` and enumeration types.
- **Composite types:**
  - Fixed-size 1D arrays (`array (0 .. N - 1) of Elem`) with constant bounds.
  - Records (`record ... end record`) including **bit-field representation clauses**:
    ```ada
    for Status_Reg'Size use 32;
    for Status_Reg use record
       Ready  at 0 range 0 .. 0;
       Status at 0 range 1 .. 7;
       Sample at 0 range 16 .. 31;
    end record;
    ```
  - Constant byte/string `.rodata` initializers (`"TEXT"`, static array and record aggregates).
- **Subprograms:**
  - `procedure` and `function` declarations and bodies, plus expression functions.
  - Up to **8 scalar parameters** per subprogram with modes `in`, `out`, and `in out`.
- **Expressions & operators:**
  - `+`, `-`, `*`, `/`, `mod`, `rem`, unary `-`
  - Bitwise `and`, `or`, `xor`, `not` on modular types; `Shift_Left`, `Shift_Right`, `Shift_Right_Arithmetic`
  - Comparisons `=`, `/=`, `<`, `<=`, `>`, `>=`
  - Short-circuit boolean operators `and then`, `or else`
  - Explicit type conversions (`U32 (X)`, `I32 (Y)`, etc.)
- **Statements:**
  - Assignments (`:=`), `null;`
  - `if` / `elsif` / `else`
  - `case` with `others`
  - `while` loops, `for I in Lo .. Hi` / `for I in reverse Lo .. Hi` loops, `exit`, `exit when`
  - Procedure calls and `return`
- **Hardware & MMIO objects:**
  - Static globals in `.rodata` (constants), `.data` (initialized variables), and `.bss` (zero-initialized variables), with fixed arrays up to **64 KiB** each.
  - Memory-mapped objects using `Import`, `Address => System'To_Address (...)`, `Volatile`, `Volatile_Full_Access`, `Async_Readers`, `Async_Writers`, `Effective_Reads`, `Effective_Writes`, and `Alignment => N`.
  - Dynamic base-address volatile memory and barrier intrinsics via `with Rujitsu_Mem;` (`Read_U8`/`Read_U16`/`Read_U32`, `Write_U8`/`Write_U16`/`Write_U32`, `Barrier_MMIO`), paired with [`lib/rujitsu_mem.ads`](../lib/rujitsu_mem.ads) so GNATprove verifies 2/4-byte alignment preconditions while Rujitsu lowers calls directly to single volatile loads/stores and `SYNC` barriers without assembly trampolines.
  - `Alignment => N` is validated as a positive 32-bit integer constant and erased during lowering so the same declaration satisfies GNATprove's address-clause alignment checks while the backend derives exact access width (`8`/`16`/`32` bit) from the object type.
- **Erased verification constructs:**
  - Aspects: `SPARK_Mode`, `Pure`, `Pre`, `Post`, `Contract_Cases`, `Global`, `Depends`, `Always_Terminates`, `Subprogram_Variant`, `Ghost`.
  - Pragmas: `Loop_Invariant`, `Loop_Variant`, `Assert`.
  - Ghost objects and statements are checked for syntax/bounds and omitted from emitted code.

### 2.2 Rejected Constructs & Current Limits

Rujitsu diagnoses unsupported features with `file:line:col: error: CODE - message` and produces no output binary:

| Category | Current Status |
|---|---|
| Exceptions (`raise`, `exception`), `access` types / `new`, tasking, protected objects, tagged types, generics, floating-point types | Rejected (`FRONT_FORBIDDEN_CONSTRUCT`) |
| `pragma Assume` | Rejected (unverified assumptions are forbidden) |
| Direct or mutual recursion | Rejected so boot stack depth is statically bounded |
| Non-scalar `out` / `in out` parameters | Not supported; keep mutable arrays/records in package or local state and pass scalar fields as `in out` |
| 64-bit executable arithmetic (`U64` / `Long_Long_Integer`) | Allowed in erased contracts/Ghost code only; executable code is 32-bit |
| Compile-time capacity limits | Max 24 packages, 16,384 tokens/file, 64 functions/module (128 blocks, 512 IR insts/function), 128 globals/module, 64 KiB global arrays & initializer pool (4 KiB local stack slot), 128 KiB code buffer, 8 parameters/subprogram, 64 KiB source/unit in `.rjobj`, 80-char identifiers |

---

## 3. Intermediate Representation (`D800-IR`)

`D800-IR` (`ir/rujitsu_ir.ads`) is a strictly typed, three-address control-flow graph shared by both target backends:

- **Typed virtual registers:** every `VReg_Id` has a fixed scalar width/signedness (`Ty_U8`, `Ty_U16`, `Ty_U32`, `Ty_I32`, `Ty_Bool`).
- **Basic blocks:** linear instruction sequences ending in an explicit terminator (`Term_Return`, `Term_Jump`, `Term_Branch`).
- **Explicit memory effects:**
  - Regular loads/stores (`Op_Load`, `Op_Store`) on stack slots, static globals, and computed addresses.
  - Volatile MMIO loads/stores (`Op_MMIO_Load`, `Op_MMIO_Store`) that are never eliminated, reordered, or coalesced.
  - Explicit barriers (`Op_Barrier_MMIO` -> `SYNC` on TX19A).
- **Structural verifier (`Rujitsu_IR_Verify`):** proved at SPARK Gold. Checks CFG well-formedness, acyclic call graph, register type consistency, non-overlapping aligned global ranges, and instruction limits before optimization or code generation.
- **Reference interpreter (`Rujitsu_IR_Interp`):** bounded host interpreter used for differential verification against both target backends and the optimizer.

---

## 4. D800-IR Optimizer (`Rujitsu_IR_Opt`)

Enabled via `-O` / `--opt` / `--opt=1` (in direct compile, `--emit-obj`, and `--link` modes). After optimization, the module is **re-verified by `Rujitsu_IR_Verify.Verify_Module`** before any machine code is emitted.

Passes performed per function:
- **Constant folding:** folds pure arithmetic, bitwise, shift, comparison, and cast instructions with known constant operands (division/remainder folded only when divisor is provably non-zero and non-overflowing).
- **Copy propagation:** tracks constant and register copy facts across instructions within a basic block, killing facts conservatively on overwrites and calls.
- **Dead-code elimination:** removes dead pure instructions while strictly preserving calls, stores, volatile MMIO accesses, and barriers.
- **Branch simplification:** simplifies branches whose condition folds to a known constant.

---

## 5. Target Backends & ABIs

### 5.1 Toshiba TX19A (`tx19a/`)

- **Encoding:** 32-bit big-endian MIPS32 subset (49 whitelisted mnemonics, 5 CP0 registers).
- **Delay slots & hazards:** explicit `nop` after every branch, jump, and call; two `nop`s after every `mtc0`.
- **Scalar ABI (o32-compatible):**
  - Arguments 1..4 in `$a0..$a3`; arguments 5..8 on the stack at caller-allocated outgoing slots.
  - Return value in `$v0` (`$r2`).
  - Callee-saved `$s0..$s7`, `$fp`, `$ra` preserved in prologue/epilogue; 8-byte aligned stack frames.
- **Register allocation:** hot virtual registers are pinned to callee-saved `$s0..$s7` based on weighted use/def frequency.
- **Interrupt wrapper (`Compile_ISR_Wrapper`):** saves full caller-saved context, invokes a leaf handler, restores context, and returns via `ERET`.

### 5.2 Fujitsu FR80 (`fr80/`)

- **Encoding:** big-endian 16/32/48-bit FR80 instructions (71 whitelisted mnemonics, 5 system registers). Non-delayed branches and calls only (no `:D` delay slots).
- **Scalar ABI:**
  - Arguments 1..4 in `r4..r7`; arguments 5..8 on the stack.
  - Return value in `r4`.
  - Callee-saved `r8..r11`, `r14` (`fp`), `rp` saved/restored in prologue/epilogue; 4-byte aligned stack frames.
- **Register allocation & branch relaxation:** hot virtual registers are pinned to callee-saved `r8..r11`; intra-function branches relax to compact **2-byte** `BRA`/`BEQ`/`BNE` forms whenever the signed 9-bit displacement fits, falling back to `LDI:32 R12; JMP @R12` for long transfers.
- **Post-emission audit:** every emitted FR80 image is decoded instruction-by-instruction to verify alignment, instruction boundaries, branch/call targets, and whitelist compliance.
- **Interrupt wrapper (`Compile_ISR_Wrapper`):** saves context on the active stack, calls handler, restores context, and returns via `RETI`.

---

## 6. Static Sections, Startup Stub & `.rjobj` Container

### 6.1 Image Layout

When a module contains initialized static data or `--image-mode` is set, Rujitsu lays out:
1. **Startup stub** at `--base`: copies `.rodata`/`.data` initialization bytes from the appended `INIT_ROM` tail into RAM starting at `--data-base`, zeroes `.bss`, and calls `--entry`.
2. **`.text`**: compiled subprograms in deterministic order.
3. **`INIT_ROM`**: raw initial bytes for `.rodata` and `.data`.

Volatile MMIO objects are never touched by the startup stub.

### 6.2 `.rjobj` Object Format (`common/rujitsu_obj.ad{s,b}`)

`.rjobj` is a deterministic, human-readable text container (`RUJITSU-OBJ 1`) containing:
- Selected target profile (`generic-tx19a`, `generic-fr80`, `d800-tx19a`, `d800-fr80`)
- Optional entry symbol name and cached IR validation summary
- Package specifications, bodies, and exported symbol tables

Host filesystem paths and timestamps are never stored, so identical inputs always produce byte-identical `.rjobj` files. The linker (`--link`) rejects profile mismatches, cross-target objects, and duplicate conflicting definitions.

---

## 7. Diagnostics

All frontend and linker errors follow the uniform format:

```text
path/to/file.adb:42:13: error: FRONT_TYPE_ERROR - incompatible operand types
```

Exit status is `0` on success and non-zero on error, without leaving partial output binaries on disk.
