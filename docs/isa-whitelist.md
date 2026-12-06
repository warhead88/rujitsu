# Silicon ISA Whitelist (Toshiba TX19A & Fujitsu FR80)

Every instruction emitted by Rujitsu must belong to the **Silicon ISA Whitelist**: the intersection of instructions documented in the official vendor architecture manual and instructions confirmed to execute on target silicon. Both `Rujitsu_TX19A_ISA` and `Rujitsu_FR80_ISA` enforce these whitelists by construction and are proved at **SPARK Gold** (`Decode(Encode(I)) = I` and whitelist containment).

---

## 1. Toshiba TX19A Backend (`tx19a/`)

Rujitsu emits strictly 32-bit big-endian MIPS32 instructions (4-byte aligned, no MIPS16e `jalx`).

### 1.1 Allowed Instructions (49 Mnemonics)

- **Immediates & Memory:** `lui`, `addiu`, `ori`, `andi`, `xori`, `slti`, `sltiu`, `lw`, `lh`, `lhu`, `lb`, `lbu`, `sw`, `sh`, `sb`
- **ALU & Shifts:** `addu`, `subu`, `and`, `or`, `xor`, `nor`, `slt`, `sltu`, `sll`, `srl`, `sllv`, `srlv`
  *(Signed arithmetic shift and signed division are lowered onto verified basic operations rather than relying on unconfirmed 32-bit forms.)*
- **Multiply / Divide:** `mult`, `multu`, `divu`, `mfhi`, `mflo`, `mthi`, `mtlo`
- **Branches & Jumps:** `beq`, `bne`, `blez`, `bgtz`, `bltz`, `j`, `jal`, `jr`, `jalr`
- **System & CP0:** `nop` (`0x00000000`), `mfc0`, `mtc0`, `sync`, `eret`, `wait`

### 1.2 Allowed CP0 Registers (5 Registers)

| Register | `(rd, sel)` | Role |
|---|---:|---|
| `Status` | `(12, 0)` | Processor status & interrupt enable |
| `Cause` | `(13, 0)` | Exception / interrupt cause |
| `EPC` | `(14, 0)` | Exception program counter |
| `SSCR` | `(22, 0)` | TX19A shadow register bank control |
| `IER` | `(9, 7)` | TX19A interrupt enable register |

### 1.3 Hazard & Frame Rules

- **Delay slots:** an explicit `nop` is emitted in the delay slot of every branch, jump, and call.
- **CP0 hazard:** two `nop` instructions are emitted after every `mtc0` (matching the confirmed silicon hazard sequence after `mtc0 t0, SSCR`).
- **MMIO ordering:** `Barrier_MMIO` emits `sync` (`0x0000000F`); `wait` is preceded by `sync`.
- **Restricted operations:** writing `SSCR` (which may switch register banks) and returning via `eret` are rejected in ordinary compiled frames and permitted only through dedicated startup/ISR wrappers.

### 1.4 Hard Exclusions (TX19A)

- TLB instructions (`tlbr`, `tlbwi`, `tlbwr`, `tlbp`)
- 64-bit MIPS instructions (`dadd*`, `ld`, `sd`)
- Atomic / unaligned loads & stores (`ll`, `sc`, `lwl`, `lwr`, `swl`, `swr`)
- Coprocessor / FPU instructions (`cop1`/FPU, `cop2`, `cop3`)
- MIPS16e (`jalx` and compressed 16-bit encodings)

### 1.5 Verification Status (TX19A)

- Gold codec proof (`Decode(Encode(I)) = I` and whitelist containment), stock Nikon D800 A 1.11 whitelist audit, differential TX19A emulation (including coupled dual-CPU A↔B firmware). Physical TX19A silicon execution remains future work.

---

## 2. Fujitsu FR80 Backend (`fr80/`)

Rujitsu emits big-endian 16/32/48-bit FR80 instructions using **non-delayed** control transfers only.

### 2.1 Allowed Instructions (71 Mnemonics)

- **Immediates & Moves:** `ldi:8`, `ldi:20`, `ldi:32`, `mov`
- **Memory:** `ld`, `lduh`, `ldub`, `st`, `sth`, `stb`
- **Arithmetic & Logic:** `add`, `add2`, `addc`, `sub`, `subc`, `mul`, `mulu`, `div0s`, `div0u`, `div1`, `div2`, `div3`, `div4s`, `and`, `or`, `eor`, `lsl`, `lsl2`, `lsr`, `lsr2`, `asr`, `asr2`, `extsb`, `extsh`, `extub`, `extuh`
- **Compare & Non-Delayed Branches:** `cmp`, `cmp2`, `beq`, `bne`, `blt`, `ble`, `bgt`, `bge`, `bc`, `bnc`, `bls`, `bhi`, `bra`
- **Calls, Stack & System:** `jmp`, `call`, `ret`, `enter`, `leave`, `addsp`, `stm0`, `stm1`, `ldm0`, `ldm1`, `orccr`, `andccr`, `stilm`, `nop`, `reti`, `int`
- **MMIO Bit Operations:** `btstl`, `btsth`, `bandl`, `bandh`, `borl`, `borh`

### 2.2 Allowed System Registers (5 Registers)

| Register | Access Mode | Notes |
|---|---|---|
| `rp` | Read / Write / Push / Pop | Return pointer (restricted in ordinary frames) |
| `mdl`, `mdh` | Read / Write / Push / Pop | Multiply/divide low & high registers |
| `tbr` | Write only (`mov rN, tbr`) | Table base register |
| `usp` | Read / Write | User stack pointer (restricted in ordinary frames) |
| `ps` | Read only (`mov ps, rN`) | Processor status |

`bp`, `fcr`, `esr`, and `dbr` are forbidden.

### 2.3 Structural Audit & Frame Rules

- **Stack-bank discipline:** ordinary compiled functions preserve the CCR `S` bit (`orccr` must keep bit `S` clear; `andccr` must keep bit `S` set).
- **Control transfers:** intra-function transfers use compact 2-byte non-delayed `bra`/`beq`/`bne` when in range; absolute calls/jumps use the exact adjacent pair `ldi:32 r12, <addr>` followed by `call @r12` or `jmp @r12`. Jumping into the second instruction of a pair is rejected by the post-emission audit.
- **Instruction-boundary audit:** every emitted FR80 image is linearly decoded from its base address to verify that all relative branches and absolute targets land on exact instruction boundaries and that every decoded opcode is whitelisted.

### 2.4 Hard Exclusions (FR80)

- **FR30/FR60-only opcodes:** `ldres`, `stres`, `copop`, `copld`, `copst`, `copsv`
- **FPU & bit-search opcodes:** all `f*` floating-point instructions, `srch0`, `srch1`, `srchc`
- **Data-move shortcuts:** `dmov`
- **Delayed control transfers:** all `:D` forms (`bra:d`, `beq:d`, `call:d`, `jmp:d`, `ret:d`, etc.)

### 2.5 Verification Status (FR80)

- Gold codec proof (`Decode(Encode(I)) = I` and whitelist containment), stock Nikon D800 B 1.11 whitelist audit, differential FR80 emulation, and **real-silicon execution on Nikon D800 (EXPEED 3 / Fujitsu FR80)** in volatile SDRAM (~24M instructions across 10 bit-exact ISA/ABI/CRC/sort tests and a live 640×480 YUV422 rear-LCD renderer, zero flash writes).

---

## 3. References

- Toshiba TX19A Core Architecture Manual (§3.2.4 `SYNC`, Appendix A CP0 hazards)
- Fujitsu FR80 Family Programming Manual (`CM71-00104-3E`, §3.4)
