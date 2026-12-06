<p align="center">
  <img src="assets/rujitsu-logo.svg" width="140" alt="Rujitsu logo">
</p>

<h1 align="center">Rujitsu</h1>

<p align="center">
  <strong>A formally verified Ada SPARK compiler for Toshiba TX19A and Fujitsu FR80.</strong><br>
  One Mini-SPARK subset, one typed IR, two bare-metal big-endian targets.
</p>

<p align="center">
  <img alt="Ada SPARK Silver+ / Gold" src="https://img.shields.io/badge/Ada_SPARK-Silver%2B_%2F_Gold-6C3483">
  <img alt="4,022 of 4,022 checks proved" src="https://img.shields.io/badge/GNATprove-4%2C022_%2F_4%2C022_proved_(0_warnings)-1E8449">
  <img alt="Targets TX19A and FR80" src="https://img.shields.io/badge/targets-TX19A_%2B_FR80-B9770E">
  <img alt="FR80 Silicon Verified" src="https://img.shields.io/badge/FR80_silicon-verified_(Nikon_D800)-0E6655">
  <img alt="License Apache-2.0" src="https://img.shields.io/badge/license-Apache--2.0-blue">
</p>

---

## Overview

Rujitsu is a standalone, formally verified compiler written in **Ada SPARK** that compiles a bounded bare-metal subset of Ada SPARK (**Mini-SPARK**) directly into flat big-endian machine code for two embedded RISC cores:

- **Toshiba TX19A** (32-bit big-endian MIPS32 subset)
- **Fujitsu FR80** (32-bit big-endian FR-family RISC)

The compiler requires no target C runtime, no `libgcc`, and no external assembler or linker. Source programs are verified first with **GNATprove**; Rujitsu then erases contracts and Ghost code, lowers the program to a strictly typed, heap-free IR (**D800-IR**), optionally optimizes it, and emits audited machine code restricted to a verified **Silicon ISA Whitelist**.

- **4,022 / 4,022** GNATprove checks proved across the compiler and frontend (**0 warnings, 0 unproved**).
- **Gold-level proofs** on the TX19A and FR80 instruction encoders/decoders (`Decode(Encode(I)) = I` and whitelist containment) and on the IR structural verifier.
- **Deterministic builds** with flat binary output, linker maps, and reproducible `.rjobj` object files.

---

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
  | fold / copy-prop / DCE    |
  +---------------------------+
          /           \
         v             v
  +-------------+  +-------------+
  | TX19A       |  | FR80        |
  | whitelist   |  | whitelist   |
  | o32 ABI     |  | FR80 ABI    |
  | hot-VReg RA |  | hot-VReg RA |
  | delay NOPs  |  | 2B branches |
  +-------------+  +-------------+
          \           /
           v         v
  +---------------------------+
  | .rjobj linker + image     |
  | startup stub, map, audit  |
  +---------------------------+
              |
              v
     flat TX19A / FR80 image
```

| Directory | Contents |
|---|---|
| `front/` | Case-insensitive lexer, recursive-descent parser, type checker, contract/Ghost erasure, D800-IR lowering, `rujitsu_cli`. |
| `ir/` | Typed 3-address CFG (`D800-IR`), structural verifier, bounded reference interpreter, IR optimizer (`Rujitsu_IR_Opt`). |
| `tx19a/` | TX19A Silicon Whitelist encoder/decoder, o32 scalar ABI, hot-VReg register allocation, explicit delay-slot NOPs, CP0 hazard guards, ISR wrapper (`ERET`). |
| `fr80/` | FR80 Silicon Whitelist encoder/decoder, FR80 scalar ABI, hot-VReg register allocation, compact 2-byte `BRA`/`BEQ`/`BNE` branches, non-delayed transfers, ISR wrapper (`RETI`). |
| `common/` | Fixed-width types, big-endian code buffer, static image assembler, deterministic `.rjobj` object container. |
| `tests/` | Host self-tests for ISA codecs, IR verifier/interpreter, optimizer, and both code generators. |
| `examples/` | Three GNATprove-verified bare-metal examples for TX19A and FR80. |
| `docs/` | [Language, IR & ABI Reference](docs/language-and-ir.md) and [Silicon ISA Whitelist](docs/isa-whitelist.md). |

---

## Capabilities

### Language & Types
- Multi-package Ada SPARK programs (`package`, `package body`, `private`, `with`/`use`, qualified names, cross-package calls).
- Modular and range scalar types (`U8`, `U16`, `U32`, `I32`, `Boolean`), enumerations, explicit conversions, arithmetic, shifts, bitwise operators, comparisons, and short-circuit logic (`and then`, `or else`).
- Fixed-size arrays, string/byte `.rodata` literals, and records with **hardware bit-field representation clauses** (`for R use record ... at ... range ...`).
- Control flow: `if`/`elsif`/`else`, `case` with `others`, `while` and `for` loops, `exit`, `return`, procedures, functions, expression functions, and `in`/`out`/`in out` scalar parameters (up to 8 parameters per subprogram).
- Contract and Ghost erasure (`Pre`, `Post`, `Contract_Cases`, `Global`, `Depends`, `Always_Terminates`, `Loop_Invariant`, `Loop_Variant`, `Ghost`, `Assert`, `pragma Assume` rejected).

### Bare-Metal Memory & Hardware
- Static `.rodata`, `.data`, and `.bss` sections with an automatically emitted startup stub (copies initialized data to `--data-base`, zeroes `.bss`, jumps to `--entry`).
- Volatile MMIO objects via `Address`, `Import`, `Volatile`, `Volatile_Full_Access`, `Async_Readers`/`Writers`, `Effective_Reads`/`Writes`, and `Alignment => N`.
- Exact 8/16/32-bit volatile loads/stores with no coalescing or reordering; `SYNC` memory barriers on TX19A.
- Interrupt service routine wrappers (`ERET` on TX19A, `RETI` on FR80).

### Optimization & Separate Compilation
- Verified **D800-IR optimizer** (`-O` / `--opt`): constant folding, copy propagation, dead-code elimination, and branch simplification; optimized IR is re-verified before code generation.
- **Hot-VReg register allocation** into callee-saved registers on both TX19A and FR80, plus **compact 2-byte `BRA`/`BEQ`/`BNE` branches** on FR80.
- **Deterministic separate compilation:** `--emit-obj` writes path- and timestamp-independent `.rjobj` objects; `--link` merges up to 16 objects with cross-object call resolution; `--map` writes symbol and section maps.
- **Target profiles:** `generic-tx19a`, `generic-fr80`, `d800-tx19a`, and `d800-fr80`.
- **Diagnostics:** `file:line:col: error: CODE - message`, plus verification-only `--check` and deterministic `--stats`.

---

## Current Limits

Rujitsu intentionally implements a bounded, statically verifiable subset of Ada SPARK rather than full Ada 2022. Current limits:

- **No runtime-dependent Ada features:** exceptions (`raise`/`exception`), `access` types / dynamic allocation (`new`), tasking, protected objects, tagged types, generics, floating point (`Float`/`Long_Float`), and recursion are rejected with diagnostics.
- **Parameter passing:** subprograms accept up to **8 scalar parameters** (`in`, `out`, `in out`). Aggregate (array/record) `out`/`in out` parameters are not supported; mutable aggregates live in package state or local variables (individual scalar fields may be passed as `in out`).
- **64-bit arithmetic:** executable code uses 32-bit modular/signed scalars (`U8`, `U16`, `U32`, `I32`). 64-bit / `Long_Long_Integer` expressions are accepted in erased contracts and Ghost code only.
- **Division safety:** division and remainder rely on source-level GNATprove proofs that the divisor is non-zero and signed division cannot overflow `Integer_32'First / -1`.
- **Fixed compile-time capacities:** up to 16 packages per link unit, 8,192 tokens per source file, 64 functions per IR module, 48 globals per module, 32 KiB per packaged source text in `.rjobj`, and 80-character identifiers.
- **Conservative ISA emission:** TX19A emits 32-bit MIPS32 only (no MIPS16e or COP1/FPU) with an explicit `nop` in every delay slot and two `nop`s after every `mtc0`; FR80 emits non-delayed branches and calls only (no `:D` delay slots, no FR30/FR60 coprocessor opcodes, no FPU).

See [docs/language-and-ir.md](docs/language-and-ir.md) and [docs/isa-whitelist.md](docs/isa-whitelist.md) for the complete specification.

---

## Quickstart

### Prerequisites

- **GNAT FSF 16.1.0+** (`gprbuild`) and **GNATprove 16.1.0+** with `cvc5` and `z3`
- GNU `make`
- Optional: [Alire](https://alire.ada.dev/) (`alr build`)

The `Makefile` uses `gprbuild` and `gnatprove` from `PATH`, or falls back to `D800_GNAT_ROOT` if set.

```sh
make build     # compile rujitsu_cli and host self-tests
make prove     # prove the entire compiler with GNATprove (4,022 checks, 0 warnings)
make test      # run ISA, optimizer, and IR/codegen self-tests
make examples  # prove and compile all three Mini-SPARK examples
make install PREFIX="$HOME/.local"
```

### Alire

```sh
alr build
alr run rujitsu_cli -- --version
```

---

## CLI Reference

### Direct compilation

```sh
rujitsu_cli \
  --profile generic-tx19a \
  --opt \
  --stats \
  --base 0x10000 \
  --data-base 0x20000 \
  --spec examples/01_hello_tx19a/hello_tx.ads \
  --body examples/01_hello_tx19a/hello_tx.adb \
  --entry RUN \
  --map hello_tx19a.map \
  --out hello_tx19a.bin
```

### Separate compilation and linking

```sh
# Compile library package to a deterministic object
rujitsu_cli --profile generic-fr80 --opt \
  --emit-obj crc_math.rjobj \
  --spec examples/02_dual_core_crc/crc_math.ads \
  --body examples/02_dual_core_crc/crc_math.adb

# Compile application package referencing the library spec
rujitsu_cli --profile generic-fr80 --opt \
  --emit-obj crc_app.rjobj \
  --spec examples/02_dual_core_crc/crc_math.ads \
  --spec examples/02_dual_core_crc/crc_app.ads \
  --body examples/02_dual_core_crc/crc_app.adb

# Link objects into a flat FR80 image and write symbol map
rujitsu_cli --profile generic-fr80 --opt \
  --link crc_math.rjobj \
  --link crc_app.rjobj \
  --base 0x10000 --entry RUN \
  --map dual_core_crc.map \
  --out dual_core_crc.bin
```

### Options

| Option | Description |
|---|---|
| `--target tx19a\|fr80` | Select backend directly (`tx19a` or `fr80`). |
| `--profile NAME` | Select target profile: `generic-tx19a`, `generic-fr80`, `d800-tx19a`, `d800-fr80`. |
| `-O`, `--opt`, `--opt=0\|1` | Run `Rujitsu_IR_Opt` and re-verify IR before codegen (direct, `--emit-obj`, and `--link`). |
| `--check` | Lex, parse, lower, optionally optimize, and verify IR without emitting an image. |
| `--stats` | Print deterministic IR instruction counts (before/after `--opt`), section sizes, and entry offset. |
| `--base ADDR` | Code load address (default `0x10000`; 4-byte aligned on TX19A, 2-byte aligned on FR80). |
| `--data-base ADDR` | RAM base for `.rodata`/`.data`/`.bss` (default `0x20000`). |
| `--image-mode` | Always emit the startup stub even when there are no initialized globals. |
| `--spec FILE` | Ada package specification (starts a new package unit). |
| `--body FILE` | Ada package body for the current package unit. |
| `--emit-obj FILE` | Write a deterministic `.rjobj` object container. |
| `--link FILE` | Link a `.rjobj` object (repeatable, up to 16 objects). |
| `--entry NAME` | Require a unique entry symbol (bare or `PACKAGE.NAME`). |
| `--map FILE` | Emit profile, section ranges, globals, and symbol addresses. |
| `--out FILE` | Output flat binary path. |
| `--version` | Print version banner and exit `0`. |
| `-h`, `--help` | Print full CLI usage. |

---

## Examples

All three projects pass `gnatprove --mode=all --level=2 --checks-as-errors=on` with zero unproved checks and compile cleanly via `make examples`:

| Example | Profile(s) | GNATprove | Demonstrates |
|---|---|---|---|
| `examples/01_hello_tx19a` | `generic-tx19a` | 11 / 11 | `.rodata` string banner, startup stub copy, volatile UART MMIO writes, checksum. |
| `examples/02_dual_core_crc` | `generic-tx19a`, `generic-fr80` | 16 / 16 (Gold) | Multi-package SPARK Gold CRC-16/CCITT library + client linked via `.rjobj` + `--map`. |
| `examples/03_mmio_sensor_fr80` | `generic-fr80` | 12 / 12 | `for Reg use record` bit fields, `private` section, `in out` scalar clamping, volatile MMIO polling. |

---

## Hardware Verification (Real Fujitsu FR80 Silicon)

<p align="center">
  <img src="assets/nikon-d800-fr80-silicon.jpg" width="760" alt="Nikon D800 rear LCD displaying HELLO, D800! / ADA SPARK + RUJITSU / FR80 SILICON: 10/10 PASS rendered by Rujitsu-compiled Ada SPARK on real Fujitsu FR80 silicon">
</p>

Rujitsu's **Fujitsu FR80** backend (`--target fr80 --opt`) has been executed and verified directly on **real Nikon D800 (EXPEED 3 / Fujitsu FR80) silicon** in volatile SDRAM (zero NOR flash writes, clean return to host OS):

- **FR80 ISA, ABI & optimizer silicon suite** (`96 / 96` GNATprove checks on host and 32-bit BE target properties, `6,916` B FR80 image, `2.65 ms` runtime): **10 / 10** sub-tests matched both the FR80 emulator and native reference bit-for-bit across 32-bit arithmetic/wraparound, `MUL`/`MOV MDL`, division/modulo, signed/unsigned compact 2-byte branches, big-endian 8/16/32-bit memory accesses, 6-parameter nested `CALL`/`RET` frames, `out`/`in out` 32-round `--opt` hot-VReg loops, `CRC-16/CCITT` (`"123456789"` = `0x29B1`), overflow-safe range checks, and 16-element array sorting.
- **Live 640×480 rear-LCD YUV422 renderer** (`36 / 36` GNATprove checks, `3,686` B code + `263` B `.rodata`, ~24M FR80 instructions, `159.2 ms` across all four Layer-1 ring buffers): rendered the black background, gold accent bars, and three-color bitmap text directly onto the camera's physical rear TFT display shown above.

---

## Verification & Benchmarks

| Check | Result | Method |
|---|---|---|
| Compiler & frontend proof | **4,022 / 4,022 proved (0 warnings)** | GNATprove FSF 16.1.0 (`cvc5`, `z3`, `--checks-as-errors=on`) |
| ISA codecs & IR verifier | **SPARK Gold** | `Decode(Encode(I)) = I`, whitelist containment, structural CFG invariants |
| Real Fujitsu FR80 silicon | **10 / 10 bit-exact + live 640×480 LCD** | Volatile SDRAM execution on Nikon D800 (EXPEED 3), `132 / 132` SPARK checks (`96` probe + `36` LCD) |
| Standalone examples | **39 / 39 proved**, 7 emulator runs | `make examples` + TX19A/FR80 differential execution |
| IR optimizer (`--opt`) | IR **−57.1%** (126 → 54), TX19A **−37.2%**, FR80 **−43.2%** | `rujitsu_opt_selftest` + 104 differential runs |
| Compact FR80 branches + hot-VReg RA | **178** 2-byte branches, **−956 B**, **−52,041 cycles** | Boot & CRC corpus on TX19A/FR80 cores |
| Multi-package firmware workloads | **474 / 474** camera E2E, **195 / 195** Gold dual-CPU A↔B (`20,282` B TX19A + `12,314` B FR80), **34 / 34** Gold Stage 2 bootloader, **217 / 217** HUD | Compiled with `rujitsu_cli --opt` and verified differentially |

*Hardware status: the **Fujitsu FR80** backend is verified on real Nikon D800 (EXPEED 3) silicon via volatile SDRAM execution (~24M instructions, zero flash writes, bit-exact agreement with modeled FR80 and native GNAT). Cold-boot flash bring-up and physical **Toshiba TX19A** silicon execution remain future hardware milestones; TX19A is currently verified against the Nikon D800 A 1.11 Silicon ISA Whitelist, differential TX19A emulation, and coupled dual-CPU A↔B binary exchange.*

---

## Documentation

- [docs/language-and-ir.md](docs/language-and-ir.md) — Mini-SPARK language subset, current limits, D800-IR, optimizer, ABIs, and `.rjobj` format.
- [docs/isa-whitelist.md](docs/isa-whitelist.md) — Toshiba TX19A and Fujitsu FR80 Silicon ISA Whitelists, hazards, and hard exclusions.

---

## License

Rujitsu is licensed under the **Apache License 2.0**. See [LICENSE](LICENSE) for the full text (`SPDX-License-Identifier: Apache-2.0`).
