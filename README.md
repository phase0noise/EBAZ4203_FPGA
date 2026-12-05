# EBAZ4203: a Zynq-7010 dev board from a scrapped mining controller

The EBAZ4203 is the control board of a retired cryptocurrency miner. Underneath it is a perfectly good
**Xilinx Zynq-7010** (dual Cortex-A9 + 28k-cell FPGA), 512 MiB DDR3, 128 MiB NAND, 100 Mbit Ethernet and
three pin headers. This project turns one into a development platform **without an SD card and without
ever writing its flash**: everything is loaded into RAM over Ethernet, so a power cycle always brings
back the factory firmware.

What you get, all verified on a real board:

- **A base FPGA design** (`platform/`) that keeps the board's Ethernet alive in the fabric (the PHY is
  wired to the FPGA, not the CPU), plus 44 header/LED pins, 4 dithered PWM channels, 2 UARTs, I2C, SPI.
- **Our own Linux** booted over TFTP into RAM: the stock 4.6 kernel, our device tree, our BusyBox
  userland, telnet and a web dashboard at `http://10.42.0.20/`.
- **Networking done in logic:** a passive tap that counts and captures every frame, a packet engine
  (match rules, hardware timestamps, triggers, commands carried in packets), and a *network node*: the
  FPGA has its own IP (`10.42.0.21`) and answers ping, ARP, UDP echo and register access, and streams
  telemetry, all without the CPU.
- **JTAG through a Raspberry Pi Pico** (custom firmware): program the FPGA, reset the board, and use a
  built-in logic analyzer (ILA) that captures real Ethernet frames off the wire.
- **One-command workflow** from a Windows PC: `.\dev.ps1 build`, `boot`, `test`, `run`, `jtag ...`.

## Quick start

If you already have the PC side set up (see [docs/getting-started.md](docs/getting-started.md)):

```powershell
.\dev.ps1 doctor     # checks every tool, driver and connection
.\dev.ps1 boot       # bitstream + Linux into the board's RAM, about a minute, no buttons
.\dev.ps1 test       # hardware regression test, about two minutes
.\dev.ps1            # list of all tasks
```

## Documentation

| | |
| --- | --- |
| [docs/getting-started.md](docs/getting-started.md) | From a stock board to this setup: wiring, PC setup, first boot |
| [docs/hardware.md](docs/hardware.md) | The board: pin maps (verified vs. candidate), Ethernet PHY, JTAG/console wiring, NAND, boot flow |
| [docs/workflow.md](docs/workflow.md) | Daily development: build, boot, programs, adding hardware, JTAG and the ILA |
| [docs/registers.md](docs/registers.md) | Memory map and every register the FPGA design exposes |
| [docs/troubleshooting.md](docs/troubleshooting.md) | Symptom, cause, fix: everything that cost us time |
| [docs/status.md](docs/status.md) | What works, what is verified how, what does not |
| [docs/roadmap.md](docs/roadmap.md) | Where this goes next |

## Layout

| Folder | Contents |
| --- | --- |
| `platform/` | FPGA design: `rtl/` Verilog, `sim/` self-checking testbench, `build.tcl`, `ebaz4203.xdc` pins |
| `apps/` | C programs for the board (`ebazctl`, `pkt`, `node`, `ditherpwm`, `webdash`) and `ebaz_pl.h` |
| `linux/` | Builders for the boot images (kernel extract, patched device tree, initramfs) |
| `tools/` | PC side: `ebaz.py` (TFTP + console + boot), JTAG/ILA, register access over UDP, stream viewer, tests |
| `pico/` | Firmware for the Pico that is the console bridge and the JTAG cable |
| `board/` | Reference material read from the stock board (device tree, kernel config) |
| `legacy/` | The first bring-up designs, still buildable |
| `dist/` | **Generated** (bitstreams, boot images, logs, caches): delete freely, it is all rebuilt |
| `backup/` | **Irreplaceable**: the board's factory NAND contents. Never delete; keep a copy elsewhere |

Git tracks the sources and board reference files. Generated output, bitstreams, caches and `backup/`
are excluded. After cloning, restore your factory NAND backup into `backup/` or create one with
`.\dev.ps1 backup` before building the Linux images; the kernel is extracted from that backup.

## Safety

- Pins 1 and 2 of each DATA header carry **12 V**. Logic pins are 3.3 V and not 5 V tolerant.
- Nothing here writes the NAND. Back it up anyway (`.\dev.ps1 backup`) before experimenting.
- The factory image tries to mine for someone's pool account when it gets a network; keep the board on
  a direct cable.
- The board-side services (telnet, dashboard, FPGA register access) have **no authentication**. They are
  meant for a point-to-point development cable only.

## Credits

Pin and PHY information started from the EBAZ4205 community:
[xjtuecho/EBAZ4205 wiki](https://github.com/xjtuecho/EBAZ4205/wiki) and
[KeitetsuWorks/EBAZ4205](https://github.com/KeitetsuWorks/EBAZ4205) (MIT). The Pico JTAG firmware is
adapted from [kholia/xvc-pico](https://github.com/kholia/xvc-pico) (MIT). The board's userland is
Debian's static BusyBox.
