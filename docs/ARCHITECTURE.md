# Pentium-PC_MiSTer Architecture Reference

## 1. System Overview

`Pentium-PC_MiSTer` is a SystemVerilog implementation of a 1997 Socket 7 PCI/ISA PC platform targeting the DE10-Nano Cyclone V SE (`5CSEBA6U23I7`) on verbatim `Template_MiSTer` (`sys/`).

### Core Subsystems

- CPU (`rtl/cpu/` and `rtl/fpu/`): Intel Pentium MMX (`P55C`, Family 5 Model 4 Stepping 3, `CPUID = 0x00000543`, `EDX = 0x008001BF`), single-issue pipelined core (`F1 -> F2 -> D1 -> D2 -> A1 -> M1 -> M2A -> M2B -> EX -> WB`) with fractional Bresenham CPU Throttle NCO, 32 KB 4-way L1I cache, 32 KB 4-way PIPT-tracked write-back L1D cache, 1024-entry BTB with 2-bit predictors and 16-entry MLAB RAS, 32-entry ITLB and 64-entry 4-way DTLB (`4 KB` and `4 MB` `CR4.PSE`), Virtual-8086 extensions (`CR4.VME`), System Management Mode (`Rev 0x00020000`, `SMBASE`, `RSM`), 80-bit IEEE-754 x87 FPU (`0-cycle FXCH`), and 64-bit MMX SIMD (`57` opcodes across 5 pipelined DSP blocks).
- L2 Cache (`rtl/cache/l2_cache.sv`): 256 KB 4-way set-associative 64-bit unified write-back on-chip M10K cache (`32-byte` lines, 4-beat 64-bit DDR3 bursts, hardware next-line stream prefetcher, coherent hierarchical L1D -> L2 DMA snoop sequencer, and direct zero-arbiter `L2 -> DDR3` main-memory path).
- Chipset (`rtl/chipset/`): Socket 7 Northbridge (`00:00.0`, reporting `8086:1237` 440FX by default or `8086:7100` 430TX via OSD) and PCI-to-ISA Southbridge (`00:01.0..3`, reporting inbox-compatible `8086:7000/7010/7020` PIIX3 IDs under the 440FX default or `8086:7110..7113` PIIX4 IDs under 430TX, with read-only `0x00000000` enforcement on unimplemented Type-0 BARs): `PIRQ[A:D]#` router, dual 8259A PICs + `ELCR1/2`, 8254 PIT, dual 8237A DMA, 256-byte RTC/CMOS NVRAM, `APMC` `0xB2` -> `SMI#`, dual UDMA/33 `SFF-8038i` Bus-Master IDE/ATAPI with live CD-ROM hot-swap, UHCI USB stub, ACPI `3.579545 MHz` `PMTMR` + SMBus SPD ROM, uncacheable `0xCE000-0xCFFFF` `MISTERFS` shared-folder window, and 1-cycle/beat 64-bit host-bus -> ET6000 BAR0 LFB / `0xA0000` fastpath.
- Super I/O and Legacy ISA (`rtl/isa/`): Winbond `W83977TF` (`0x3F0/0x3F1` PnP configuration, `82077AA` dual 1.44 MB FDC with live OSD disk hot-swap and implied-seek `DSKCHG` clear, IEEE-1284 `LPT1`, `COM1` `16550A` UART, `8042` PS/2 keyboard and ImPS/2 4-byte wheel mouse controller with wire-rate inter-byte `OBF` holdoff), bidirectional 31,250-baud Intelligent and UART-mode `MPU-401` (`0x330`, routed to `hps_io` `MidiLink` when `uart_mode == 3` and to `sys/mt32pi.sv` on `USER_IO`), dual gameport (`0x201`), hardware monitor stub (`0x295/0x296`), and 44.1 kHz Red Book CD-DA FIFO.
- PCI Graphics (`rtl/video/et6000_*.sv`): Tseng Labs `ET6000` (`00:09.0`, `100C:3208`) with 4 MB dedicated `108.0 MHz` 4-bank 64-byte interleaved external GPIO SDRAM fronted by `et6000_mdram_ctrl` (`12`-M10K multi-bank row/prefetch cache, write-combining ring, and dual-clock scanout FIFO), `ACL` 2D ROP3/BitBLT/color-expansion/pattern-wrap/line/StretchBlt/trapezoid accelerator (supporting both Windows 95's inbox accelerated `tseng.drv` across legacy `0xB8000`/`0x217A` and the retail ET6000 driver across MMIO `+0x3FFF00` and MMU2 `+0x200000` streaming), integrated `135 MHz` TrueColor CLKDAC, `64x64x2` hardware cursor, and built-in LZSS-packed `32 KB` VBE 2.0 Option ROM unpacked at power-on into SDRAM `0x400000-0x40FFFF`.
- PCI and ISA Networking (`rtl/net/rtl8029_pci.sv`): Realtek `RTL8029AS` (`00:0B.0`, `10EC:8029`, DP8390 core, `16 KB` M10K packet buffer, full `1514`-byte MTU reception, `93C46` EEPROM and `8029ID` registers, per-device `00:E0:4C:xx:xx:xx` MAC sync via `0x1FF00000` DDR3 ring mailbox) plus OSD-selectable legacy ISA `0x300-0x31F` `NE2000` alias (`IRQ 10/9/3`).
- Audio (`rtl/audio/`): Creative Sound Blaster 16 PnP (`CTL0028` / `CTL0001`: `SB16 DSP v4.05` at `0x220`, IRQ 5, DMA 1/5, and `YMF262` OPL3 FM synthesizer at `0x388` with ISA read pacing) mixed with PC speaker and 44.1 kHz CD-DA audio into a 48 kHz resampler (`rtl/net/audio_out_resampler.sv`).

## 2. Clock Domains and GCLK Budget (10-Spine Limit, 5 / 6 PLLs)

| PLL / Source | Clock | Frequency | Purpose |
| --- | --- | ---: | --- |
| `sys_top` `pll_hdmi` | `clk_hdmi` | 148.500 MHz | `ascal` HDMI video scaler (`sys_top`) |
| `sys_top` `pll_audio` | `clk_audio` | 24.576 MHz | I2S and SPDIF audio output (`sys_top`) |
| `sys_top` HPS / 50M | `h2f_user0_clk`, `FPGA_CLK*_50` | 100 / 50 MHz | HPS bridge control and reference clocks |
| `emu|pll_sys_inst` | `clk_cpu` | 80.000 MHz (reconfig 80-120 MHz) | P55C CPU, FPU/MMX, L1I/L1D, 256 KB L2, chipset, `DDRAM_CLK`, `hps_io` |
| `emu|pll_vram_inst` | `clk_sdram`, `sdram_clk_pin`, `clk_vga`, `clk_sdram_cap` | 108.000 MHz (+4861 ps pin) | Unified 540 MHz VCO integer PLL for ET6000 GPIO SDRAM, DDIO `SDRAM_CLK`, IOE DQ capture, and `clk_vga` scanout |
| `emu|pll_aud_inst` | `clk_aud` | 45.1584 MHz | SB16 DSP v4.05 and YMF262 OPL3 synthesis (`45.1584 MHz / 1024 = 44.1 kHz`, `/ 912 = 49.516 kHz` OPL3) |

### Synchronous `pci_ce` Clock Enable

The Northbridge, Southbridge, ET6000 register and ACL 2D engines, RTL8029AS Ethernet controller, and Super I/O subsystem all clock on `clk_cpu` gated by a single-cycle synchronous clock enable `pci_ce` (zero extra GCLK spines and zero asynchronous CDC latency between CPU/L2 and PCI/ISA):

- 2:1 mode (`80 MHz -> 40.0 MHz`, `85 MHz -> 42.5 MHz`): `pci_ce` asserts every 2nd `clk_cpu` cycle.
- 3:1 mode (`>= 90 MHz -> 30.0-40.0 MHz`, or `Force 3:1` in OSD): `pci_ce` asserts every 3rd `clk_cpu` cycle.
- Soft resets (`reset`, `cpu_rst`, `pci_rst`) and `pci_ce` stay on normal fabric routing so core clocks retain dedicated Cyclone V GCLK spines.

## 3. Physical Memory Maps

### 3.1 HPS Hard DDR3 Map (`DDRAM_*`, 64-Bit Avalon-MM, 29-Bit Word Address)

Byte range `0x20000000-0x207FFFFF` (`29'h04000000-29'h040FFFFF`) is reserved by `sys_top` `ascal` for the HDMI scaler framebuffer and is never accessed by core logic.

| Byte Range | 64-Bit Word Base (`[28:0]`) | Size | Allocation |
| --- | --- | ---: | --- |
| `0x1FF00000-0x1FF0FFFF` | `29'h03FE0000` | 64 KB | RTL8029AS / ISA NE2000 Ethernet ring mailbox (`"PPCETH01"`) |
| `0x20000000-0x207FFFFF` | `29'h04000000` | 8 MB | Reserved by `sys_top` `ascal` HDMI framebuffer |
| `0x24800000-0x2483FFFF` | `29'h04900000` | 256 KB | System BIOS JEDEC Flash (built-in 64 KB Socket 7 SeaBIOS unpacked at power-on into `0xF0000-0xFFFFF`, overridden when a 128 KB or 256 KB `boot0.rom` loads on `ioctl_index 0x00`) |
| `0x30000000-0x3FFFFFFF` | `29'h06000000` | 256 MB | Socket 7 Main DRAM (`0x00000000-0x0FFFFFFF`, `PAM`, `SMRAM`, plus uncacheable `0x000CE000-0x000CFFFF` -> `0x300CE000-0x300CFFFF` `MISTERFS` shared-folder mailbox when OSD Shared Folder is On) |

### 3.2 External GPIO SDR SDRAM Map (`16-Bit` @ `108.0 MHz`, 4-Bank 64-Byte Interleaved)

| Byte Range | Qword Range (`[22:3]`) | Size | Allocation |
| --- | --- | ---: | --- |
| `0x00000000-0x003FFFFF` | `20'h00000-20'h7FFFF` | 4 MB | Tseng Labs ET6000 linear and banked MDRAM (`12`-M10K row/prefetch cache + write-combining ring + dual-clock scanout FIFO) |
| `0x00400000-0x0040FFFF` | `20'h80000-20'h81FFF` | 64 KB (32 KB image) | Unpacked ET6000 VBE 2.0 Option ROM (`100C:3208`, served via PCI Expansion ROM BAR `0x30` and `PCI_CMD.MEM_EN`-gated `0xC0000-0xC7FFF` window) |

## 4. PCI Bus 0 Topology and PIRQ Routing

| BDF | Vendor:Device (440FX Default / 430TX OSD) | Function | Interrupt Routing |
| --- | --- | --- | --- |
| `00:00.0` | `8086:1237` / `8086:7100` | Host-to-PCI Northbridge | None |
| `00:01.0` | `8086:7000` / `8086:7110` | PCI-to-ISA Southbridge | Internal |
| `00:01.1` | `8086:7010` / `8086:7111` | Dual-Channel UDMA/33 Bus-Master IDE | Legacy IRQ 14 / IRQ 15 |
| `00:01.2` | `8086:7020` / `8086:7112` | UHCI USB Register Stub | `INTD# -> PIRQD#` |
| `00:01.3` | `8086:7113` | ACPI Power Management & SMBus | SCI (via Southbridge config) |
| `00:09.0` | `100C:3208` | Tseng Labs ET6000 PCI SVGA Accelerator | `INTA# -> PIRQA#` (SeaBIOS) / `PIRQD#` (Award) |
| `00:0B.0` | `10EC:8029` | Realtek RTL8029AS PCI Ethernet | `INTB# -> PIRQD#` (SeaBIOS) / `PIRQC#` (Award) |

## 5. Legacy ISA I/O, IRQ, and DMA Map

| Resource | Function | Subsystem |
| --- | --- | --- |
| `0x000-0x01F`, `0x080-0x09F`, `0x0C0-0x0DF` | Dual 8237A DMA, Page Registers, Port `0x80` POST, Port `0x92` A20/Reset | Southbridge |
| `0x020-0x021`, `0x0A0-0x0A1`, `0x4D0-0x4D1` | Dual 8259A PICs and `ELCR1/2` Edge/Level Control | Southbridge |
| `0x040-0x043`, `0x061` | 8254 PIT and Port B NMI/Speaker Control | Southbridge |
| `0x060`, `0x064` | 8042 PS/2 Keyboard and ImPS/2 Wheel Mouse Controller | Super I/O |
| `0x070-0x073` | 256-Byte Real-Time Clock and CMOS RAM | Southbridge |
| `0x0B2-0x0B3` | APM Control/Status (`APMC` -> `SMI#`) | Southbridge |
| `0x170-0x177`, `0x376` | Secondary IDE / ATAPI Channel (IRQ 15) | Southbridge |
| `0x1F0-0x1F7`, `0x3F6` | Primary IDE Channel (IRQ 14) | Southbridge |
| `0x201` | Dual Analog Gameport (returns `0x0F` open-circuit on unplugged axes) | Super I/O |
| `0x220-0x22F`, `0x388-0x38B` | Sound Blaster 16 PnP (`CTL0028`, IRQ 5, DMA 1/5) and YMF262 OPL3 | Audio |
| `0x279`, `0xA79`, `0x203-0x3FF` (read port) | ISA Plug-and-Play v1.0a Configuration Ports | Audio PnP |
| `0x295-0x296` | Hardware Monitor Stub | Super I/O |
| `0x300-0x31F` | Optional Legacy ISA NE2000 Alias (OSD Off / IRQ 10 / IRQ 9 / IRQ 3) | Ethernet |
| `0x330-0x331` | Intelligent and UART-Mode MPU-401 MIDI (IRQ 9) | Super I/O |
| `0x378-0x37F`, `0x778-0x77A` | LPT1 IEEE-1284 Parallel Port (IRQ 7) | Super I/O |
| `0x3B0-0x3DF`, `0x3CB`, `0x3CD` | IBM VGA and Tseng ET6000 Extended Banking / PCI I/O | Video |
| `0x3F0-0x3F7` | Super I/O PnP Config (`0x3F0/0x3F1`) and 82077AA Dual Floppy (IRQ 6, DMA 2) | Super I/O |
| `0x3F8-0x3FF` | COM1 16550A Serial UART (IRQ 4, HPS UART) | Super I/O |
| `0xCF8-0xCFF` | PCI Type-1 Configuration Address/Data | Northbridge |

## 6. SystemVerilog Interface Packages (`rtl/pkg/`)

1. `rtl/pkg/ddr3_map_pkg.sv`: HPS DDR3 29-bit word map constants, `ascal` reserved range, and Avalon-MM request/response structs.
2. `rtl/pkg/p55c_fpu_mmx_pkg.sv`: P55C integer <-> x87/MMX coprocessor command, `FSAVE`/`FRSTOR` environment stream, and response structs.
3. `rtl/pkg/host_bus_pkg.sv`: 64-bit `clk_cpu` CPU/L2 <-> Northbridge host request/response, DMA snoop coherency, and CPU sideband structs.
4. `rtl/pkg/pci_pkg.sv`: Synchronous `pci_ce` PCI 2.1 transaction structs, Bus-Master DMA structs, `pirq_n[3:0]`, and BDF constants.
5. `rtl/pkg/et6000_pkg.sv`: Tseng Labs ET6000 BAR0 LFB / `0xA0000` 64-bit host-bus fastpath structs, scanout pixel formats, and 32-bit ROP3 evaluator.
6. `rtl/pkg/isa_pkg.sv`: Synchronous `pci_ce` ISA and 8237A DMA request/response structs and tri-state-free `isa_rsp_merge()` combiner.
7. `rtl/pkg/aud_sdram_pkg.sv`: Audio subsystem mode constants and PCM stream structs.
