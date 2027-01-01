# Pentium-PC_MiSTer

A 1997 Socket 7 Intel Pentium MMX PC core for MiSTer FPGA on the DE10-Nano Cyclone V SE board, pairing an 80 MHz Pentium MMX processor (with optional 85 to 120 MHz Turbo modes) and a 256 KB on-chip L2 cache with Tseng Labs ET6000 PCI SVGA graphics, Sound Blaster 16 PnP and OPL3 audio, dual UltraDMA IDE and floppy storage, and PCI/ISA Ethernet for DOS and Windows 95 computing and gaming.

> Note: This core is an active work in progress and is not yet included in Downloader or update_all. Copy `Pentium-PC_YYYYMMDD.rbf` from `releases/` into `/media/fat/_Computer/` to install manually.
>
> Hard disks, floppies, `.iso` CD-ROMs, Sound Blaster 16 / OPL3 audio, and MIDI work on current stock `Main_MiSTer`. Live Ethernet, multi-track `.cue`/`.bin`/`.chd` CD audio, `MISTERFS.EXE` shared folders, and OSD drive-label / `Reset settings` unmount support require an interim `Main_MiSTer` build from [bender65816/Main_MiSTer](https://github.com/bender65816/Main_MiSTer/tree/builds/releases) until the next official `Main_MiSTer` release ships.

## Quick Start

1. Hardware required: A DE10-Nano with an external MiSTer SDRAM module. System RAM (up to 256 MB) uses the onboard HPS DDR3 memory, while the external SDRAM module serves as dedicated 108 MHz video memory for the ET6000 graphics accelerator.
2. Install the core: Copy `Pentium-PC_YYYYMMDD.rbf` from `releases/` into `/media/fat/_Computer/`. No external BIOS files are required; the core boots right out of the box using a built-in 64 KB Socket 7 SeaBIOS image and ET6000 VESA 2.0 video BIOS.
3. Add disk images: Create `/media/fat/games/Pentium-PC/` and copy hard disk images (`.vhd`, `.img`), floppy images (`.img`, `.ima`, `.flp`), and CD-ROM images (`.iso`, `.cue`/`.bin`, `.chd`) into that folder. Fixed-size `.vhd` and raw `.img` volumes of 32 GB, 64 GB, and larger (LBA28 up to 128 GiB, plus LBA48) work out of the box; dynamic/expanding `.vhd` files are not supported and must be converted to fixed-size `.vhd` images.
4. Launch and mount drives: Start Pentium-PC from the Computer menu, press F12 to open the OSD, and mount disk images across Floppy A:, Floppy B:, and IDE 0-0: through IDE 1-1: (IDE 1-0: is the Secondary Master ATAPI CD-ROM). Floppy disks and CD-ROM images can be mounted, swapped, or unmounted (press Backspace inside the file picker) live without rebooting. Selecting `Reset settings` in the right-hand system menu resets core options and unmounts all disk images, whereas `Reset PC` reboots the guest PC with drives kept mounted.

### Optional Setup

- Custom System BIOS (`boot0.rom`): The built-in 64 KB SeaBIOS occupies 0xF0000-0xFFFFF, leaving 0xD0000-0xEFFFF free for DOS EMM386/JEMM upper memory blocks and EMS page frames. To boot an alternate 128 KB or 256 KB Socket 7 BIOS (such as a retail Intel 430TX Award Modular BIOS v4.51PG image), place it at `/media/fat/games/Pentium-PC/boot0.rom` and it overrides SeaBIOS automatically (128 KB images mirror across the 256 KB flash window). Unpatched 1997-1998 retail Award v4.51PG ROMs hang during POST on drives >= 32 GB (33.8 GB / 31.5 GiB) due to a classic 16-bit BIOS division bug; use the built-in SeaBIOS or a 128 GB-patched v4.51PG ROM when mounting 32 GB+ volumes.
- Roland MT-32 and General MIDI: Select UART mode -> Connection: MIDI in MiSTer's system menu to route MPU-401 (0x330) traffic to MidiLink (MUNT, FluidSynth, USB-MIDI, or network MIDI), or attach an MT32-pi to the USER_IO port for automatic OSD synthesizer controls.
- Host Shared Folder (`MISTERFS.EXE`): With OSD Shared Folder set to On (default) and a supporting `Main_MiSTer` binary, running MiSTer's DOS `MISTERFS.EXE` driver mounts `/media/fat/games/Pentium-PC/shared` (or the configured shared directory) directly as a DOS drive letter through an uncacheable upper-memory mailbox at 0xCE000-0xCFFFF.

## Display Setup (`MiSTer.ini`)

Classic DOS text (720x400) and 320x200 graphics modes run at 70.1 Hz, while 640x480 through 1024x768 SVGA modes run at 60 Hz. Adding a `[Pentium-PC]` section to `/media/fat/MiSTer.ini` (or adding `+Pentium-PC]` directly beneath an existing `[ao486]` section header) with a sharp VGA upscaling filter avoids 15 kHz scanline moire across high-resolution DOS and Windows desktops:

```ini
[Pentium-PC]
vscale_mode=0                ; Full vertical scale with 4:3 CRT aspect ratio
vfilter_default=Upscaling - Recommended/GS_Sharpness_085.txt
vfilter_vertical_default=    ; Inherits horizontal filter (avoids 15 kHz TV scanline moire)
shmask_default=Simple (Monochrome)/Aperture Grille (No Scanlines) (1968).txt
shmask_mode_default=1

; Refresh sync — pick ONE option matching the display:
; Option A — Displays supporting 70+ Hz or VRR (zero-lag native 70.1 Hz DOS + 60 Hz SVGA):
vsync_adjust=2
; Option B — 60 Hz-only TVs/monitors (locks 60 Hz SVGA, triple-buffers 70.1 Hz DOS at 60 Hz):
;vsync_adjust=2
;refresh_min=50
;refresh_max=66

; Output resolution — uncomment the line matching the display:
;video_mode=8                ; 1920x1080@60 (1080p displays)
;video_mode=12               ; 1920x1440@60 (4:3 inside 2560x1440 QHD displays; 3x 480p)
;video_mode=13               ; 2048x1536@60 (4:3 inside 4K displays; 2x 768p)
```

## Networking Setup

The core includes a Realtek RTL8029AS PCI Ethernet controller (PCI ID 10EC:8029) plus an optional legacy ISA NE2000 port alias at 0x300-0x31F. Live networking requires an active MiSTer Linux network connection and a `Main_MiSTer` build with Pentium-PC Ethernet support.

- OSD Ethernet Link modes:
  - Shared (eth0) (default): Shares MiSTer's primary network interface with MAC packet filtering. Works out of the box for DHCP, TCP/UDP, HTTP/FTP/SMB, and LAN multiplayer between separate machines without extra Linux configuration.
  - Dedicated (eth1): Binds directly to a secondary USB Ethernet adapter.
  - MACVLAN: Creates a virtual `pentium0` interface on `eth0` so the guest PC can also communicate directly with local services on the DE10-Nano Linux host.
  - TAP: Attaches to a preconfigured Linux `tap0` bridge.
- Per-device MAC address: Each MiSTer automatically derives a unique 00:E0:4C:xx:xx:xx MAC address from board and microSD hardware identifiers (with an RTC-seeded fallback), allowing multiple MiSTer units to operate simultaneously on the same LAN and DHCP server without collisions.
- DOS setup:
  - PCI mode (default, with OSD ISA NE2000 set to Off): Load a Realtek RTL8029 or PCI NE2000 Crynwr packet driver (`PCIPKT 0x60` or `RTSPKT 0x60`, which auto-detects the PCI slot and IRQ) or Realtek's NDIS2/ODI driver (`PCIND.DOS` / `PCIODI.COM`), then run mTCP (`DHCP.EXE`, `HTGET.EXE`, `FTPSRV.EXE`), WatTCP, or Arachne.
  - Legacy ISA mode (for older DOS `NE2000.COM` or IPX drivers expecting port 0x300): Set OSD ISA NE2000 (0x300) to IRQ 10, IRQ 9, or IRQ 3, and pass the matching IRQ and 0x300 base address to the driver (for example, `NE2000 0x60 10 0x300`).

## Windows 95 Setup

- Installing from CD-ROM (`.iso`, `.cue`/`.bin`, `.chd`): Retail and OEM Windows 95 discs are not El Torito bootable, so mount a DOS or Windows 95 startup floppy on Floppy A:, a blank fixed-size `.vhd` on IDE 0-0:, and the Windows 95 CD image on IDE 1-0:. When booting an OEM startup disk with multiple CD-ROM driver choices, select the generic ATAPI IDE option (such as Option 1, Load NEC IDE CDROM driver, on the OSR 2 boot disk; vendor-locked Toshiba and Hitachi options reject standard ATAPI drives). Partition the drive with `FDISK`, reboot, format with `FORMAT C:`, and run `D:\WIN95\SETUP.EXE`. When Setup finishes copying files and prompts for its first restart, open the OSD (F12), open Floppy A:, and press Backspace to unmount the boot floppy so the system boots from `C:` into Phase 2 hardware setup.
- Graphics acceleration: Windows 95 OSR 2 automatically installs its inbox accelerated Tseng display driver (`tseng.drv` / `tseng.vxd`) during setup, providing hardware-accelerated 2D fills, BitBLT, text expansion, and hardware cursor out of the box. Installing the retail Tseng Labs ET6000 Windows 95 display driver enables full ET6000 2D acceleration (including Bresenham line draw, horizontal StretchBlt, trapezoid fills, 8x8 pattern fills, and 24/32-bpp TrueColor modes) across up to 4 MB of video memory.
- Networking in Windows 95 and Windows 98:
  - Realtek RTL8029AS PCI driver (default, with OSD ISA NE2000 set to Off): Windows 98 and 98 SE include an inbox Realtek RTL8029 PCI driver out of the box, whereas Windows 95 does not include an RTL8029 driver on the Microsoft CD and detects the card as PCI Ethernet Controller. Mount a Realtek RTL8029AS Windows 95 driver floppy or ISO and point the driver wizard to the `WIN95` folder (`NETRTP.INF` / NDIS4 `RTL8029.SYS`) on Windows 95 OSR 2 (4.00.950 B/C), or to the `WIN95\WIN95A` subfolder (NDIS3 `RTL8029.SYS`) on original Windows 95 and 95A (4.00.950/950a); if file copying defaults to `A:\` when installing from an ISO on `D:`, re-enter `D:\WIN95` at the `Copy files from:` prompt. In the Network Configuration tab that opens next, click Add -> Protocol -> Microsoft -> TCP/IP for DHCP and Internet access (Windows 95 only adds IPX/SPX and NetBEUI by default), keeping the Windows 95 CD or `C:\WINDOWS\OPTIONS\CABS` available so Windows can unpack its system networking `.CAB` files before rebooting.
  - Inbox ISA NE2000 fallback (no separate NIC driver disk required): If a Realtek driver disk is not handy on Windows 95, set OSD ISA NE2000 (0x300) to IRQ 10 and add Novell / Eagle -> Novell/Anthem NE2000 at I/O 0300-031F, IRQ 10 through Control Panel -> Network -> Add -> Adapter (or Add New Hardware). Leave OSD ISA NE2000 (0x300) set to Off whenever using the PCI RTL8029AS driver so Windows does not load both drivers against the same controller.
- Migrating existing 486 hard disk images: Hard disk images migrated from a non-PCI 486 installation do not enumerate PCI devices until hardware detection runs. Open Control Panel -> Add New Hardware and run automatic detection so Windows 95 installs PCI bus support, protected-mode dual-FIFO IDE controllers (enabling the ATAPI CD-ROM), and the PCI Ethernet Controller (or use the OSD ISA NE2000 IRQ 10 option above).

## Turbo Modes (85 to 120 MHz)

The OSD CPU Frequency option defaults to 80 MHz and offers seven runtime-reconfigurable Turbo presets (85, 90, 95, 100, 105, 110, and 120 MHz) providing up to 50% higher CPU, x87/MMX, on-chip L2 cache, and DDR3 memory-controller clock speed for demanding late-DOS 3D games (such as Quake, Duke Nukem 3D, and SVGA VESA titles) and Windows 95 desktops.

ET6000 SDRAM video memory (108 MHz) and Sound Blaster 16 / OPL3 audio (45.1584 MHz) run on independent PLLs, and the 8254 system timer and ACPI timer NCOs automatically adjust their phase increments for each preset, so display timing, external SDRAM stability, audio pitch, and guest OS wall-clock rates stay locked in spec across all CPU frequencies.

Caveats and tradeoffs when using Turbo modes:

- Overclocking and cooling: Full 4-corner static timing signoff (-40 C to 100 C) closes at 80.0 MHz. The 85 to 120 MHz Turbo presets overclock the CPU/L2/chipset clock domain using typical room-temperature Cyclone V silicon headroom. Maximum stable Turbo frequency varies slightly across individual DE10-Nano boards, and higher clocks increase FPGA power draw and die temperature; an active heatsink and fan on the Cyclone V SoC are recommended for sustained 105 to 120 MHz use, and stepping down to 110, 100, or 80 MHz resolves hangs or glitches on boards that do not reach 120 MHz.
- Automatic reset on frequency change: Changing CPU Frequency reprograms the Cyclone V system PLL VCO (800 to 1200 MHz) and automatically resets the guest PC while the PLL re-locks. Save any open work before switching CPU Frequency (or persist a preferred speed with Save Settings). By contrast, OSD CPU Throttle adjusts execution speed live without resetting.
- Automatic 3:1 PCI divider above 85 MHz: At 80 and 85 MHz, the synchronous PCI/ISA bus enable runs at a 2:1 ratio (40.0 and 42.5 MHz). At 90 MHz and above, the chipset automatically switches to a 3:1 divider to keep peripheral paths within timing bounds (30.0 MHz PCI at 90 MHz, scaling back up to full 40.0 MHz PCI at 120 MHz). As a result, 90 and 95 MHz trade slightly lower PCI I/O rate for higher CPU/L2 speed, whereas 120 MHz delivers both peak CPU throughput and full 40.0 MHz PCI bandwidth.
- Speed-sensitive older DOS titles: Early DOS games and runtime libraries with uncalibrated CPU delay loops (such as Turbo Pascal Runtime error 200 binaries) can run too fast at 100 to 120 MHz; use OSD CPU Throttle (486DX2-66 down to XT 4.77 MHz) to slow instruction retirement on the fly without rebooting.

## OSD Options

| Option | Values | Notes |
| --- | --- | --- |
| Floppy A: / Floppy B: | .img, .ima, .flp | Dual 1.44 MB 3.5-inch floppy drives; live hot-swap and Backspace unmount |
| IDE 0-0: / IDE 0-1: / IDE 1-1: | .vhd, .img | Up to three UltraDMA/33 IDE hard disks (Primary Master/Slave, Secondary Slave) |
| IDE 1-0: | .iso, .cue, .bin, .chd | Secondary Master ATAPI CD-ROM with live hot-swap and 44.1 kHz CD-DA audio |
| CPU Frequency | 80 MHz, 85 to 120 MHz (Turbo) | Reprograms system PLL and reboots guest PC; PCI scales to 3:1 at >= 90 MHz |
| CPU Throttle | Full Speed, 486DX2-66 down to XT 4.77 MHz | Live fractional instruction throttle for speed-sensitive DOS games (no reset) |
| Memory | 256 MB (default) down to 16 MB | System DRAM capacity in HPS DDR3; applied on reset |
| Chipset ID | 440FX (1237) (default), 430TX (7100) | Northbridge/Southbridge PCI ID profile; 440FX/PIIX3 default works out of the box with Windows 95 inbox drivers, SeaBIOS, and Award BIOS |
| PCI Ratio | 2:1 (Auto), Force 3:1 | Synchronous PCI clock divider relative to CPU clock |
| Fast VGA A0000 WC | Off (default), On | Enables write-combining across 0xA0000-0xAFFFF for faster Mode 13h writes (Off preserves strict planar Mode-X read/write ordering) |
| Ethernet Link | Shared (eth0), Dedicated (eth1), MACVLAN, TAP | Host Linux network bridge mode for the virtual Ethernet controller |
| ISA NE2000 (0x300) | Off (default), IRQ 10, IRQ 9, IRQ 3 | Exposes an ISA NE2000 port/IRQ alias at 0x300-0x31F for legacy DOS and inbox Windows 95 NE2000 drivers (keep Off when using the PCI RTL8029 driver) |
| Shared Folder | On (default), Off | Enables the uncacheable 0xCE000-0xCFFFF mailbox for DOS `MISTERFS.EXE` |
| Aspect Ratio | Original (4:3), Full Screen, [ARC1], [ARC2] | Display aspect control |
| Scale | Normal, V-Integer, Narrower/Wider HV-Integer | HDMI integer scaling mode |
| Stereo Mix | None, 25%, 50%, 100% (Mono) | Stereo crossfeed control |
| MT32-pi (auto-shown) | Synth, Munt ROM, SoundFont 0-7, Reset Notes | Appears automatically when an MT32-pi is detected on USER_IO |
| Reset PC | Trigger | Warm/cold system reset keeping disk images mounted |

## Hardware Architecture

Pentium-PC_MiSTer is a clean-sheet SystemVerilog recreation of a late-1990s Socket 7 PCI/ISA PC designed specifically for the Cyclone V SE FPGA. Rather than stretching a multi-cycle 486 state machine, the processor (`rtl/cpu/` and `rtl/fpu/`) implements a pipelined 80 MHz Intel Pentium MMX (Family 5 Model 4 Stepping 3) core with 128-bit instruction fetch, a 1024-entry branch target buffer and 16-entry return address stack, 32 KB 4-way L1 instruction and write-back L1 data caches, hardware ITLB/DTLB page-table walkers with 4 MB large-page and Virtual-8086 extensions, System Management Mode, a full 80-bit IEEE-754 x87 floating-point unit with zero-cycle FXCH register renaming and non-blocking radix-4 divide/square-root, and 64-bit MMX SIMD execution across Variable-Precision DSP blocks.

Sitting directly behind L1 is an on-chip 256 KB 4-way set-associative 64-bit write-back L2 cache (`rtl/cache/l2_cache.sv`) built from Cyclone V M10K block RAMs with a hardware next-line stream prefetcher and full Bus-Master/ISA DMA snoop coherency across all 256 MB of DDR3 main memory. Unlike physical Intel 430TX boards whose external tag SRAM limited L2 caching to the lower 64 MB of RAM, the on-die L2 tags cover the entire 256 MB physical address space without a performance cliff above 64 MB.

The PCI and ISA motherboard (`rtl/chipset/` and `rtl/isa/`) provides Type-1 PCI configuration, shadow RAM and SMRAM control, PIRQ routing, dual interrupt controllers with edge/level control, system timer, dual DMA controllers, a 256-byte real-time clock and CMOS NVRAM synchronized to MiSTer host time, dual-channel Bus-Master UltraDMA/33 IDE and ATAPI CD-ROM controllers, a Plug-and-Play Super I/O block with dual 1.44 MB floppy drives, PS/2 keyboard and ImPS/2 scroll-wheel mouse controller (with wire-rate inter-byte holdoff for chained DOS INT 09h handlers), COM1 serial, IEEE-1284 LPT1, and dual gameport.

Graphics run on a Tseng Labs ET6000 PCI accelerator (`rtl/video/et6000_*.sv`) backed by 4 MB of dedicated 108 MHz 4-bank interleaved external SDRAM fronted by a 12-M10K multi-bank row cache, write-combining ring, dual-clock scanout FIFO, 135 MHz TrueColor RAMDAC, hardware 64x64 cursor, and 2D accelerator engine (BitBLT, 256-entry ROP3, color-key transparency, VRAM and host-streaming monochrome color expansion, 8x8 pattern wrap, Bresenham line draw, horizontal StretchBlt, and dual-edge trapezoid fill for the Windows 95 accelerated display driver) alongside cycle-accurate IBM VGA planar/Mode-X/split-screen scanout. Audio (`rtl/audio/`) combines Sound Blaster 16 DSP v4.05 PnP (0x220, IRQ 5, DMA 1 and 5), cycle-accurate Yamaha OPL3 FM synthesis (0x388), bidirectional Intelligent and UART-mode MPU-401 MIDI (0x330), and 44.1 kHz stereo Red Book CD-DA mixing resampled cleanly to 48 kHz HDMI and I2S output. Deeper memory maps, bus interfaces, and CPU pipeline details are documented in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [docs/P55C_CPU_ARCHITECTURE.md](docs/P55C_CPU_ARCHITECTURE.md).

## Accuracy, Tradeoffs, and Limitations

- Single-issue 80 MHz pipeline vs. dual-issue U+V: Variable-length x86 dual-issue U+V decode and an 8-bank dual-ported L1 data cache would consume 7,000-9,000 extra ALMs on Cyclone V and drop worst-corner clock speed toward 35-42 MHz. Using a single-issue 80 MHz pipeline with full operand forwarding, zero-cycle load-use L1D hits, doubled 32 KB / 32 KB L1 caches, branch prediction, a 256 KB on-chip L2 cache, and pipelined 80-bit x87/MMX units delivers higher overall throughput while fitting the complete PCI/SVGA/audio/Ethernet PC inside 41,910 ALMs.
- Dedicated SDRAM video memory vs. wavetable RAM: Dedicating MiSTer's external SDRAM module exclusively to 108 MHz ET6000 video memory maximizes DOS VESA linear-framebuffer and Windows 95 GUI bandwidth without competing with HPS DDR3 CPU traffic, at the tradeoff of omitting SDRAM-backed AWE32/GUS wavetable sample memory in favor of Sound Blaster 16, OPL3 FM, MPU-401 external/MidiLink/MT32-pi MIDI, and Red Book CD-DA audio.
- Peripheral stubs and HPS-assisted features: UHCI USB and hardware monitor PCI/ISA blocks are register stubs for clean OS Plug-and-Play enumeration. Live Ethernet packet bridging, multi-track `.cue`/`.bin`/`.chd` Red Book CD audio streaming, and `MISTERFS.EXE` host folder sharing rely on companion HPS handlers in `Main_MiSTer`.

## Cyclone V Fit and 4-Corner Timing

Synthesized and fitted with Quartus Prime 17.0.2 Lite Edition for the DE10-Nano Cyclone V SE (5CSEBA6U23I7, SEED 20, multicorner TimeQuest analysis enabled across Slow/Fast 1100mV -40 C and 100 C, 0 M10K inference drops, Silicon DRC 0 errors).

### Resource Utilization

| Resource | Used | Available | Utilization |
| --- | ---: | ---: | ---: |
| Logic Utilization (ALMs) | 41,369 | 41,910 | 98.71% |
| Total Registers | 39,532 | — | — |
| M10K RAM Blocks | 553 | 553 | 100.00% |
| Block Memory Bits | 4,417,775 | 5,662,720 | 78.02% |
| DSP Blocks | 45 | 112 | 40.18% |
| PLLs | 5 | 6 | 83.33% |

### 4-Corner TimeQuest Timing Summary (0.000 ns TNS, 172 / 172 Checks Passed)

| Clock Domain | Frequency | Worst Setup Slack | Worst Hold Slack | Setup TNS | Hold TNS |
| --- | ---: | ---: | ---: | ---: | ---: |
| clk_cpu (P55C, FPU/MMX, L1/L2, Chipset, DDR3) | 80.000 MHz | +0.110 ns | +0.106 ns | 0.000 ns | 0.000 ns |
| pll_vram (ET6000 SDRAM & Pixel Scanout) | 108.000 MHz | +0.427 ns | +0.100 ns | 0.000 ns | 0.000 ns |
| sdram_clk_pin (External SDRAM Pad I/O) | 108.000 MHz | +1.279 ns | +1.950 ns | 0.000 ns | 0.000 ns |
| pll_hdmi (1080p60 HDMI Scaler) | 148.500 MHz | +0.078 ns | +0.121 ns | 0.000 ns | 0.000 ns |
| h2f_user0_clk (HPS Control) | 100.000 MHz | +1.660 ns | +0.141 ns | 0.000 ns | 0.000 ns |
| pll_aud_inst (SB16 & OPL3 Audio Synthesis) | 45.158 MHz | +4.623 ns | +0.117 ns | 0.000 ns | 0.000 ns |
| pll_audio (I2S / SPDIF Audio Out) | 24.576 MHz | +11.563 ns | +0.121 ns | 0.000 ns | 0.000 ns |
| FPGA_CLK1_50 / FPGA_CLK2_50 | 50.000 MHz | +5.142 ns | +0.140 ns | 0.000 ns | 0.000 ns |
| Design-Wide Worst-Case | — | +0.078 ns | +0.100 ns | 0.000 ns | 0.000 ns |

### Building from Source

```sh
quartus_sh --flow compile PentiumPC
```

## License and Attribution

- License: Core RTL, simulation suites, firmware build scripts, and documentation are licensed under the GNU General Public License v3.0 or later (GPL-3.0-or-later); see [LICENSE](LICENSE).
- Clean-sheet hardware implementation: CPU, x87/MMX coprocessor, L2 cache, PCI/ISA chipset, Super I/O, ET6000 graphics, audio, and Ethernet RTL are written from original vendor datasheets, architecture manuals, and bus specifications.
- MiSTer framework (`sys/`): Taken verbatim from [MiSTer-devel/Template_MiSTer](https://github.com/MiSTer-devel/Template_MiSTer) by Alexey Melnikov (Sorgelig) and contributors.
- System BIOS firmware: Built-in 64 KB Socket 7 BIOS is compiled from [SeaBIOS](https://www.seabios.org/) (rel-1.16.3, LGPLv3) via `fw/build_seabios.sh`.
- Trademarks: Independent, unofficial open-source hardware recreation for MiSTer FPGA; not affiliated with Intel, Tseng Labs, MoSys, Winbond, Realtek, Creative, Yamaha, Roland, or Microsoft. All trademarks belong to their respective owners.
