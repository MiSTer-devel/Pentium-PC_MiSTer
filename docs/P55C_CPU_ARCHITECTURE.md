# Pentium MMX (`P55C`) CPU Microarchitecture

## 1. Design Approach: High-IPC Single-Issue Pipeline for Cyclone V

Rather than extending a multi-cycle 486 state machine, `Pentium-PC_MiSTer` implements a clean-sheet Intel Pentium MMX (`P55C`, Family 5 Model 4 Stepping 3, `CPUID = 0x00000543`) processor designed around Cyclone V SE (`5CSEBA6U23I7`) M10K block RAMs, MLAB LUTRAMs, and Variable-Precision `18x18` / `27x27` DSP blocks.

On variable-length x86 code (`1` to `15` bytes per instruction), building full dual-issue `U+V` variable-length decoders, dual segment-limit checkers, a `5R2W` register file, and an 8-bank dual-ported L1 data cache on Cyclone V costs 7,000-9,000 additional ALMs and pulls worst-corner `fmax` down toward 35-42 MHz, while unscheduled 32-bit DOS and Windows 95 code pairs in `U+V` on roughly 25-30% of cycles.

Investing that FPGA budget instead into an 80.0 MHz (4-corner TimeQuest STA closed) single-issue pipeline with zero-cycle load-use forwarding, a 1024-entry branch predictor, doubled 32 KB L1 instruction and write-back L1 data caches, a 256 KB on-chip zero-wait L2 cache with stream prefetching, a pipelined 80-bit x87 FPU with zero-cycle `FXCH`, and 64-bit MMX SIMD yields higher real-world `fmax x IPC` throughput while fitting alongside the full PCI/ISA chipset, ET6000 accelerator, audio, and Ethernet devices.

## 2. Pipeline Organization (`rtl/cpu/` and `rtl/fpu/`)

```
  [F1] -> [F2] -> [D1] -> [D2] -> [A1] -> [M1] -> [M2A/M2B] -> [EX] -> [WB]
  BTB/    128b    Prefix/ GPR &   3-Input 32KB    Tag Hit &    32b ALU Precise
  RAS/    L1I &   Length  2Kx64   AGU +   WB L1D  SB Bypass/   DSP MUL Fault/IRQ/
  ITLB    Predec  Decode  uROM    DTLB    Launch  Rotator      x87/MMX SMM Commit
```

| Stage | Hardware Function | Cyclone V Mapping |
| --- | --- | --- |
| `F1` (Fetch Launch) | Virtual PC generation, 1024-entry M10K BTB + 2-bit gselect BHT + 16-entry Return Address Stack (RAS), and 32-entry MLAB ITLB lookup launching a 128-bit L1I read. | M10K BTB, MLAB ITLB |
| `F2` (Fetch Align) | 32 KB 4-way 128-bit (`16 bytes/cycle`) L1I M10K tag match and instruction-boundary predecode feeding a 32-byte circular instruction queue. | M10K L1I data and tags |
| `D1` (Length & Fast Decode) | Parallel prefix scanner (`F0/F2/F3`, segment overrides, `66h`/`67h`, `0Fh` escape), `ModR/M` + `SIB` length resolver, and single-cycle fast-path recipe decoder. | Balanced 6-LUT mux trees |
| `D2` (Microcode & Dispatch) | Architectural GPR/segment read, synchronous `2K x 64` M10K microcode ROM fetch (for protected-mode gates, task switches, strings, and `SMM`), and x87/MMX command dispatch. | 16 M10Ks (`uROM`) |
| `A1` (Address Generation) | Single-adder 3-input linear AGU (`Base + (Index << Scale) + Disp`), 0-cycle flat-segment fast check + limit checker, 64-entry 4-way MLAB DTLB, and L1D launch. | Carry-chain AGU + MLAB DTLB |
| `M1 / M2A / M2B` (Cache & Align) | 32 KB 4-way PIPT-tracked write-back L1D tag hit, 4-entry x 64-bit circular Store Buffer byte-enable CAM forwarding, and split retimed 64-bit unaligned rotator feeding `EX` without load-use stall bubbles on `OP reg, [mem]`. | M10K byte lanes + fabric retiming |
| `EX` (Execute & Coprocessor) | Full operand and flag forwarding (`EX->A1`, `EX->EX`, `WB->A1/EX`), 32-bit ALU/barrel shifter, 2-cycle `32x32->64` DSP `MUL/IMUL`, Radix-4 `DIV/IDIV`, 80-bit x87 FPU, and 64-bit MMX SIMD. | Integer + x87/MMX DSP blocks |
| `WB` (Retire & Coherency) | Precise fault rollback (`#PF`, `#GP`, `#SS`, `#NP`, `#TS`, `#DE`, `#UD`, `#NM`, `#MF`), `INTR`/`NMI`/`SMI#` retirement, Store Buffer commit, 8-entry x 64-bit LFB Write-Combining buffer, and L1I self-modifying-code (`SMC`) snoop invalidation. | Reset-free M10K/FF commit |

## 3. Key Subsystems

### 3.1 On-Chip 256 KB 4-Way 64-Bit Write-Back L2 Cache (`rtl/cache/l2_cache.sv`)

Original 1997 Socket 7 motherboards used external 60-66 MHz Pipeline-Burst SRAM (`PBSRAM`) L2 modules with multi-cycle bus turnaround. `Pentium-PC_MiSTer` embeds a 256 KB 4-way set-associative 64-bit write-back L2 cache directly inside Cyclone V M10K SRAM clocked 1:1 at `80.0 MHz`:

- 32-byte cache lines refilled and evicted via 4-beat x 64-bit bursts alongside a hardware next-line stream prefetcher, hiding external HPS DDR3 latency on cache hits and sequential streams.
- Reset-free M10K organization: data, tags, valid, dirty, and PLRU metadata reside in reset-free M10K blocks cleared deterministically by a 256-cycle hardware reset sweep (`0` dropped M10K inferences).
- Full DMA snooping and full 256 MB tag coverage: coherently snoops and flushes dirty lines on Bus-Master UltraDMA IDE/ATAPI and 8237A ISA DMA writes while caching the entire 256 MB DRAM space (eliminating the physical Intel 430TX chipset's 64 MB cacheable RAM ceiling).

### 3.2 80-Bit Extended-Precision x87 FPU (`1s + 15e + 64m`)

Truncated 64-bit FPU approximations corrupt 64-bit integer `FILD`/`FISTP qword` block moves and break mixed precision-control (`CW.PC`) rounding tricks used by late-DOS 3D engines. The x87 unit (`rtl/fpu/`) implements full 80-bit IEEE-754 extended precision:

- Zero-cycle `FXCH` stack renaming: an `8 x 3-bit` physical register rename table executes `FXCH ST(i)` in zero execute cycles, unlocking compiler-scheduled Pentium FPU instruction interleaving.
- Non-blocking Radix-4 `FDIV` / `FSQRT` with `CW.PC` early termination: retires 24-bit single-precision divides (`CW.PC = 00b`, used in perspective span loops) in 17 cycles, 53-bit double divides in 32 cycles, and 64-bit extended divides in 37 cycles while integer execution continues in parallel.
- Shared-multiplier microcoded transcendentals: `FSIN`, `FCOS`, `FSINCOS`, `FPTAN`, `FPATAN`, `F2XM1`, `FYL2X`, and `FYL2XP1` reuse the pipelined 5-DSP `64x64` multiplier and 67-bit aligner/adder against an M10K polynomial ROM and 66-bit `2/pi` reducer (`< 1.41` ULP across 117,251 oracle vectors).

### 3.3 64-Bit P55C MMX SIMD Engine (`57` Instructions)

- Aliases `MM0-MM7` directly onto the 64-bit significand lanes of physical registers `FPR0-FPR7` (`[79:64] <= 16'hFFFF` on MMX write; single-cycle `EMMS`).
- Executes single-cycle partitioned `8x8`, `4x16`, and `2x32` wrap and saturating add/sub, compares, pack/unpack, and lane shifts, plus pipelined 4-lane `16x16` `PMULLW`, `PMULHW`, and `PMADDWD` in Cyclone V Variable-Precision DSP blocks.

### 3.4 Complete Family 5 System Architecture (`VME`, `PSE`, `CX8`, `MSR`, `SMM`)

- `CR4.PSE` (4 MB Large Pages), `CR4.VME`/`PVI` (hardware Virtual-8086 interrupt and `CLI`/`STI`/`PUSHF`/`POPF` acceleration), `CMPXCHG8B` (`#UD` checked prior to bus lock, immune to the `F00F` lockup bug), and `RDTSC`/`RDPMC`/Family 5 `MSR`s.
- Hardware System Management Mode (`SMI#` / `RSM`): full P55C `Rev 0x00020000` 512-byte SMM state save/restore, `SMBASE` relocation, and Southbridge port `0xB2` APM trap support, allowing unmodified retail Socket 7 Award Modular BIOS v4.51PG and SeaBIOS firmware to run natively.
