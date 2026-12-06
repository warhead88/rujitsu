<p align="center">
  <img src="assets/rujitsu-logo.svg" width="140" alt="Rujitsu logo">
</p>

<h1 align="center">Rujitsu</h1>

<p align="center">
  <strong>A formally verified Ada SPARK compiler for the Toshiba TX19A and Fujitsu FR80.</strong><br>
  One Mini-SPARK source language, one typed IR, two bare-metal targets.
</p>

<p align="center">
  <img alt="Ada SPARK Silver+ / Gold" src="https://img.shields.io/badge/Ada_SPARK-Silver%2B_%2F_Gold-6C3483">
  <img alt="4,022 of 4,022 checks proved" src="https://img.shields.io/badge/GNATprove-4%2C022_%2F_4%2C022_proved_(0_warnings)-1E8449">
  <img alt="Targets TX19A and FR80" src="https://img.shields.io/badge/targets-TX19A_%2B_FR80-B9770E">
  <img alt="License Apache-2.0" src="https://img.shields.io/badge/license-Apache--2.0-blue">
</p>

---

## Why Rujitsu

The Nikon D800 contains two different processors: a **Toshiba TX19A** (CPU A) and a
**Fujitsu FR80** (CPU B). Stock firmware is built with two separate toolchains. Rujitsu
replaces both with a single compiler written in Ada SPARK, so the same verified source
language can be compiled to either core without a hidden runtime, a libgcc helper, or a
cross-GCC backend.

Three properties make the compiler useful for firmware that must be trusted:

- **Proof before code.** Mini-SPARK sources are proved with GNATprove first. The compiler
  then erases contracts and Ghost code and lowers the proved program into a typed IR.
  The compiler itself is SPARK Silver+; its instruction encoders/decoders and IR
  verifier carry Gold-level proofs.
- **Silicon ISA Whitelist.** A backend may emit only instructions that are both documented
  in the vendor manual and observed in the stock D800 A/B 1.11 images. The intersection is
  checked by the compiler's audit and by an independent whitelist regression.
- **Bare metal by construction.** The compiler emits flat, big-endian images with an
  optional startup stub (`.rodata`/`.data` copy, `.bss` zeroing), explicit scalar ABIs and
  volatile MMIO accesses. There are no exceptions, no dynamic allocation and no tasking in
  the executable subset.

All execution results quoted below come from the modeled TX19A and FR80 cores. They are
not a claim of behaviour on a physical D800.

## Architecture

```text
  Mini-SPARK source (.ads / .adb)
              |
              v
  +---------------------------+
  | Lexer -> Parser -> Types  |
  | Contracts / Ghost erasure |
  +---------------------------+
              |
              v
  +---------------------------+
  | D800-IR                   |
  | typed 3-address CFG       |
  | fixed-capacity, heap-free |
  +---------------------------+
              |
              v
  +---------------------------+
  | IR verifier + optimizer   |
  | folding / propagation /   |
  | DCE / regalloc / branches |
  +---------------------------+
          /           \
         v             v
  +-------------+  +-------------+
  | TX19A       |  | FR80        |
  | whitelist   |  | whitelist   |
  | o32 scalar  |  | FR80 scalar |
  | ABI, NOPs   |  | ABI, no :D  |
  +-------------+  +-------------+
         \             /
          v           v
  +---------------------------+
  | .rjobj linker + image     |
  | startup stub, map, audit  |
  +---------------------------+
              |
              v
     flat TX19A / FR80 image
```

| Layer | Responsibility |
|---|---|
| `front/` | Case-insensitive lexer, recursive-descent parser, typechecker, contract/Ghost erasure, D800-IR lowering, CLI. |
| `ir/` | Strictly typed 3-address CFG, structural verifier, bounded reference interpreter, optimizer. |
| `tx19a/` | TX19A Silicon Whitelist encoder/decoder and code generator; o32 scalar ABI; explicit delay-slot NOPs; CP0 hazard handling. |
| `fr80/` | FR80 Silicon Whitelist encoder/decoder and code generator; scalar ABI; non-delayed branches and calls only. |
| `common/` | Fixed-width types, big-endian code buffer, image layout/assembly, deterministic `.rjobj` container. |
| `tests/` | Host self-tests for the ISA, optimizer, verifier, interpreter and both code generators. |

## Features

### Stage A — executable core

- Packages, specifications and bodies, `with`/`use`, qualified names, multiple packages
  per module and cross-package calls.
- Modular and range scalar types (`U8`, `U16`, `U32`, `I32`, `Boolean`), enumerations,
  explicit conversions, arithmetic, comparisons, bitwise operators and short-circuit
  logic.
- Fixed-size arrays and records, including **representation clauses with hardware bit
  fields** (`for Reg use record ... at ... range ...`).
- Static `.rodata`, `.data` and `.bss` globals; a generated startup stub copies initialized
  data, zeroes `.bss` and calls the entry function. `--data-base` selects the RAM base.
- Volatile MMIO objects with `Address`/`Import`/`Alignment => N`; 8/16/32-bit accesses; `in`, `out` and
  `in out` scalar parameters.
- `if`/`elsif`/`else`, `case` with `others`, `while`/`for` loops, `exit`, `return`,
  procedure calls and expression functions.
- Recursion is rejected so the boot stack depth is statically bounded.

### Stage B v1.0 — production toolchain

- **Separate compilation.** `--emit-obj` produces a deterministic `.rjobj` container;
  `--link` merges objects with cross-object calls; `--map` writes symbols, globals and
  section ranges. Duplicate or incompatible definitions are rejected.
- **Target profiles.** `d800-tx19a`, `generic-tx19a`, `d800-fr80` and `generic-fr80`
  select the backend and memory model. A `--target`/`--profile` mismatch is an error, and
  objects from different target families cannot be linked.
- **D800-IR optimizer.** Constant folding, copy propagation, dead-code elimination,
  branch simplification, compact two-byte FR80 `BRA`/`BEQ`/`BNE`, and hot-VReg allocation
  to callee-saved registers.
- **Source-level polish.** `private` package sections, string/byte `.rodata` tables and
  `file:line:col: error: CODE - message` diagnostics.
- **Both ABIs.** TX19A o32 scalar ABI with `$a0..$a3`/`$v0`; FR80 `r4..r7`/`r4`; stack
  alignment and caller/callee-saved discipline are enforced by the code generators.
- **Full compiler proof.** **4,022 / 4,022** GNATprove checks proved with **0 warnings** across the entire compiler and frontend.

### Language scope

Rujitsu is deliberately a small, total language, not a general Ada compiler. The
executable subset has no exceptions, `access` types, dynamic allocation, tasking,
protected objects, tagged types, generics, floating point or recursion. Aggregates are
fixed-size; `in`/`out`/`in out` parameters are scalar, and aggregate state lives in
package or local objects. Inputs outside the subset are rejected with a diagnostic rather
than silently lowered.

## Quickstart

### Prerequisites

- GNAT FSF 16.1.0 and GNATprove 16.1.0 with cvc5 and z3.
- GNU `make`.
- Optional: Alire (`alr`) for crate-based builds; `alire.toml` is provided.

The Makefile looks for `gprbuild` and `gnatprove` on `PATH` first. If either is missing,
it uses `D800_GNAT_ROOT` (default:
`$HOME/Library/Caches/d800-toolchains/16.1.0-1`) and prepends the GNATprove/SPARK and GNAT
`bin` directories, matching the D800 regression harness.

```sh
make build     # build rujitsu_cli and the host self-tests
make prove     # prove the compiler and frontend
make test      # ISA, optimizer and codegen self-tests
make examples  # prove and compile the three examples
make install PREFIX="$HOME/.local"
```

`make prove` ends with:

```text
Success: all checks proved (4022 checks).
```

`make examples` proves the three example projects (11, 16 and 12 checks) and writes
images and maps under `examples/build/bin/`. The directory is ignored by Git.

### Alire

```sh
alr build
alr run rujitsu_cli -- --target tx19a --base 0x10000 \
  --spec examples/01_hello_tx19a/hello_tx.ads \
  --body examples/01_hello_tx19a/hello_tx.adb \
  --out hello_tx19a.bin
```

The crate declares `executables = ["rujitsu_cli"]` and
`project-files = ["rujitsu.gpr"]`.

## CLI Reference

The driver is `rujitsu_cli`. It compiles one or more `--spec`/`--body` groups into a flat
image, or into a `.rjobj` for later linking.

### Direct compile

```sh
rujitsu_cli \
  --target tx19a \
  --base 0x10000 \
  --spec examples/01_hello_tx19a/hello_tx.ads \
  --body examples/01_hello_tx19a/hello_tx.adb \
  --map hello_tx19a.map \
  --out hello_tx19a.bin
```

When the module has static data (or `--image-mode` is used), the image starts with the
startup stub at `--base`; `--map` reports `STARTUP`, `ENTRY` and the symbol addresses.
Initialized globals are copied from the `.rodata` load image; `.bss` globals are zeroed;
volatile MMIO objects are never touched by the stub.

### Separate compilation and linking

```sh
# Library object: one package, no unresolved symbols.
rujitsu_cli --profile generic-tx19a \
  --emit-obj crc_math.rjobj \
  --spec examples/02_dual_core_crc/crc_math.ads \
  --body examples/02_dual_core_crc/crc_math.adb

# Application object: carries the dependency specification and a cross-object call.
rujitsu_cli --profile generic-tx19a \
  --emit-obj crc_app.rjobj \
  --spec examples/02_dual_core_crc/crc_math.ads \
  --spec examples/02_dual_core_crc/crc_app.ads \
  --body examples/02_dual_core_crc/crc_app.adb

# Link both objects into one image and emit the map.
rujitsu_cli --profile generic-tx19a \
  --link crc_math.rjobj \
  --link crc_app.rjobj \
  --base 0x10000 \
  --entry RUN \
  --map dual_core_crc.map \
  --out dual_core_crc.bin
```

The same sequence with `--profile generic-fr80` produces the FR80 image.

### Options

| Option | Meaning |
|---|---|
| `--target tx19a\|fr80` | Select the backend directly. |
| `--profile NAME` | Select a target profile: `d800-tx19a`, `generic-tx19a`, `d800-fr80`, `generic-fr80`. |
| `--base ADDR` | Code base address (default `0x10000`; must be 4-byte aligned for TX19A). |
| `--data-base ADDR` | RAM base for `.rodata`/`.data`/`.bss` (default `0x20000`). |
| `--image-mode` | Force a startup stub even when the module has no initialized globals. |
| `--spec FILE` | Ada package specification; a repeated `--spec` starts a new package slot. |
| `--body FILE` | Ada package body for the current package slot. |
| `--emit-obj FILE` | Write a deterministic `.rjobj` instead of an image. |
| `--link FILE` | Link a `.rjobj`; may be repeated (up to 16 objects). |
| `--entry NAME` | Check that the entry point is unique; accepts a package-qualified or bare name. |
| `--map FILE` | Write the profile, sections, globals and symbols as text. |
| `--opt`, `-O`, `--opt=0\|1` | Run the verified D800-IR optimizer (`Rujitsu_IR_Opt`) and re-verify IR before codegen (works in direct, `--emit-obj`, and `--link` modes). |
| `--check` | Lex, parse, lower, optionally optimize, and verify IR without emitting an image (`--out` not required). |
| `--stats` | Print deterministic IR instruction counts (before/after `--opt`), `.text`/`.rodata`/`.data`/`.bss` sizes, and entry offset. |
| `--version` | Print the Rujitsu version banner and exit `0`. |
| `--out FILE` | Output image path (required for direct compile and link). |

### Profiles

| Profile | Target | Use |
|---|---|---|
| `d800-tx19a` | TX19A | D800-specific TX19A memory and device model. |
| `generic-tx19a` | TX19A | Portable TX19A code with the same ISA whitelist. |
| `d800-fr80` | FR80 | D800-specific FR80 memory and device model. |
| `generic-fr80` | FR80 | Portable FR80 code with the same ISA whitelist. |

### Diagnostics

Errors are reported as `file:line:col: error: CODE - message` and the compiler exits
non-zero without leaving a partial output file. Unsupported Ada constructs are diagnosed
as `FRONT_FORBIDDEN_CONSTRUCT`; type errors as `FRONT_TYPE_ERROR`; capacity limits as
`FRONT_LIMIT_EXCEEDED`.

## Examples

All three projects are self-contained, pass
`gnatprove --mode=all --level=2 --checks-as-errors=on` with zero unproved checks, and
are compiled by `make examples`.

| Example | Packages | Profile | Checks | What it shows |
|---|---|---|---|---|
| `01_hello_tx19a` | `Hello_TX` | `generic-tx19a` | 11 | A `.rodata` banner spelling `"RUJITSU TX19A"`, the generated startup copy, 13 volatile UART stores to `0xFF00_4C00`, a checksum of `0x3AD`, and the final UART character `'A'`. |
| `02_dual_core_crc` | `Crc_Math`, `Crc_App` | `generic-tx19a` and `generic-fr80` | 16 | A two-package SPARK Gold CRC-16/CCITT library and client, two `.rjobj` files per profile, a cross-object call, `--link`, `--map`, and the check value `0x5349` for the four-byte seed `"1234"` (`0x31323334`). |
| `03_mmio_sensor_fr80` | `Sensor_Poll` | `generic-fr80` | 12 | A `for Reg use record` status register at `0xFF00_F000`, volatile Ready-bit polling, a `private` helper section, an `in out` clamp of a state-struct field, and exact ready/timeout state transitions. |

### 01 — TX19A hello world

`Hello_TX` keeps the banner in a read-only initializer. The startup stub copies it to
`0x20000`, zeroes the checksum in `.bss`, and calls `Run`. `Run` writes one 32-bit UART
value per character and publishes the byte sum.

### 02 — dual-core CRC

`Crc_Math` is a SPARK Gold CRC-16/CCITT library with a byte step and word/seed wrappers. `Crc_App`
is compiled into a second object that names the dependency specification and calls
`CRC_MATH.CRC16_STEP` across the object boundary. The linker merges both objects and
resolves the call. The same sources produce both TX19A and FR80 images.

### 03 — FR80 MMIO sensor

`Sensor_Poll` models a 32-bit sensor status register with explicit bit fields:

```ada
type Status_Reg is record
   Ready    : U1;
   Overrun  : U1;
   Channel  : U2;
   Reserved : U4;
   Fifo     : U8;
   Sample   : U16;
end record;
for Status_Reg'Size use 32;
for Status_Reg use record
   Ready    at 0 range 0 .. 0;
   Overrun  at 0 range 1 .. 1;
   Channel  at 0 range 2 .. 3;
   Reserved at 0 range 4 .. 7;
   Fifo     at 0 range 8 .. 15;
   Sample   at 0 range 16 .. 31;
end record;
```

`Run` polls `Ready` with a bounded loop, reads the sample once, clamps the state's `Last`
field through an `in out` scalar parameter, and records a timeout as an error. With
`Ready=1` and `Sample=0x1234` the final state is `Samples=1`, `Sum=0x1234`,
`Last=0x0FFF`, `Errors=0`; with `Ready=0` it is `Samples=0`, `Sum=0`, `Last=0`,
`Errors=1`.

Run the whole example flow with:

```sh
make examples
```

## Verification and Benchmarks

| Area | Result | How it is checked |
|---|---|---|
| Compiler and frontend | **4,022 / 4,022** checks proved (**0 warnings**) | GNATprove FSF 16.1.0, `--mode=all --proof=per_check`, cvc5 + z3, 15 s timeout, `--checks-as-errors=on` |
| Instruction encoders/decoders | Gold: `Decode(Encode(I)) = I` and whitelist containment | TX19A and FR80 ISA packages |
| IR verifier | Gold: accepted modules satisfy the structural and call-order predicate | `Rujitsu_IR_Verify` |
| Examples | **39** checks (11 + 16 + 12), **7** CpuProbe runs | `make examples`; modeled TX19A/FR80 cores |
| TX19A whitelist | **49** MIPS32 mnemonics, **5** CP0 registers, 2-NOP `mtc0` hazard | Toshiba TX19A manual ∩ stock A 1.11 |
| FR80 whitelist | **71** mnemonics, **5** confirmed system registers, no FR30/FR60-only or FPU opcodes | Fujitsu FR80 manual ∩ stock B 1.11 |
| Optimizer corpus | IR 126 → 54 instructions (**−57.1%**), TX19A 2728 → 1712 B (**−37.2%**), FR80 1684 → 956 B (**−43.2%**) | `rujitsu_opt_selftest` |
| Compact FR80 branches | 178 branches, **−956 B**, **−52,041 cycles** together with hot-VReg allocation | D800 regression corpus |
| Downstream boot package | **30 / 30** Gold checks, **456** CpuProbe runs | `Boot_Image_Check` in the D800 firmware tree |

Reproduce the main results with:

```sh
make prove
make test
make examples
```

The full D800 regression harness additionally runs the differential corpus (optimizer,
static sections, startup stubs, multi-package linking, profiles and the virtual D800
peripherals). The numbers above are regression results on the modeled cores; they do not
claim physical-camera validation.

## Repository Layout

```text
assets/    vector SVG and 1024px PNG brand marks
common/    fixed-width types, code buffer, image assembly, .rjobj
docs/      Mini-SPARK & D800-IR specification, Silicon ISA Whitelist
front/     lexer, parser/typechecker, lowering, CLI
ir/        D800-IR, verifier, interpreter, optimizer
tx19a/     TX19A Silicon Whitelist and backend
fr80/      FR80 Silicon Whitelist and backend
tests/     host self-tests
examples/  01 hello TX19A, 02 dual-core CRC, 03 FR80 MMIO sensor
Makefile   build / prove / test / examples / install / clean
alire.toml Alire crate manifest
LICENSE    Apache License 2.0
```

## Status and Limits

- The compiler implements the documented Mini-SPARK v1.0 subset. It is not a general Ada
  compiler and does not accept the full Ada 2022 language.
- FR80 uses only non-delayed branches, calls and returns; stack-bank changes and
  interrupt entry/return require a separate startup ABI and are rejected in ordinary
  frames.
- TX19A places an explicit `nop` in every delay slot and emits the documented two-`nop`
  gap after `mtc0`.
- Division and remainder require source-level proofs of a non-zero divisor and a
  representable signed quotient; GNATprove discharges these conditions in Mini-SPARK
  programs.
- The examples and the regression corpus execute on modeled TX19A and FR80 cores. See
  the D800 project for the model, board and peripheral scope.

## License

Rujitsu is released under the **Apache License 2.0**. See [LICENSE](LICENSE) for the full
text. SPDX identifier: `Apache-2.0`.

Contributions are accepted under the same license. Please keep the SPARK proof level at
Silver or above and add a regression check for every new instruction, ABI rule or IR
transformation.
