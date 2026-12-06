# EBAZ4203

FPGA and embedded Linux development on a repurposed EBAZ4203 mining controller.

The board has a Xilinx Zynq-7010, two Cortex-A9 cores, 512 MiB DDR3, 128 MiB NAND,
and 100 Mbit Ethernet. This repository contains the FPGA design, Linux image builders,
board programs, and Windows tools needed to use it as a development board.

Boot images are loaded over Ethernet into RAM. There is no SD card requirement and
no NAND installation: a power cycle boots the factory firmware again. A Raspberry Pi
Pico provides the serial console and JTAG connection.

[Setup guide](docs/getting-started.md) · [Hardware and wiring](docs/hardware.md) ·
[Daily workflow](docs/workflow.md) · [Test results](docs/status.md)


<img width="3000" height="4000" alt="unnamed22" src="https://github.com/user-attachments/assets/5b7589c0-0511-4a62-8f83-a8208b5d6f74" />


## What it does

| Component | Capabilities |
| --- | --- |
| FPGA base design | Keeps Ethernet connected to the CPU; routes 42 header pins and two LEDs; provides four dithered PWM channels, two UARTs, I2C, and SPI |
| Linux environment | Stock Linux 4.6 kernel, patched device tree, BusyBox initramfs, telnet console, and a web dashboard |
| Ethernet experiments | Frame counters and capture, packet matching, hardware timestamps, triggers, and commands carried in packets |
| Independent FPGA network node | ARP, ping, UDP echo, register access, and telemetry handled in logic without the CPU |
| Debug tools | Pico JTAG programming and reset, plus Vivado ILA capture and Ethernet frame decoding |

The Ethernet PHY is wired to the FPGA, so the fabric must provide the path between
the PHY and the CPU's Ethernet controller. Keep that path in place when modifying
the design. See the [hardware notes](docs/hardware.md#ethernet-phy-verified).

## First setup

The supported workflow uses **Windows, PowerShell, Vivado ML 2025.2, and Python 3**.
You will also need the board's 12 V supply, a dedicated Ethernet connection, and a
Raspberry Pi Pico wired for serial and JTAG.

```powershell
git clone https://github.com/phase0noise/EBAZ4203.git
cd EBAZ4203
python -m pip install --user -r tools\requirements.txt
```

Follow the [setup guide](docs/getting-started.md) for Pico wiring and firmware, the
USB driver, and the TFTP firewall rule. The defaults are console **COM4** and PC
address **10.42.0.10/24** on the adapter connected to the board.

Once those are configured:

```powershell
.\dev.ps1 doctor     # Check tools, drivers, and connections
.\dev.ps1 backup     # Read and verify the factory NAND backup
.\dev.ps1 sim        # Run the FPGA simulation
.\dev.ps1 build      # Build the bitstream (about 25 minutes)
.\dev.ps1 apps       # Build board programs and Linux boot images
.\dev.ps1 boot       # Load the FPGA design and Linux into RAM
.\dev.ps1 test       # Run the hardware regression checks
```

**The factory backup is required to build the Linux images:** the builder extracts
the kernel from `backup/stock-*/nand-linux.bin`. If you already have a verified
backup, restore it into `backup/` instead of taking another one. Backups and build
outputs are excluded from Git; keep a separate copy of the backup off this PC.

## Using the board

| Address | Purpose |
| --- | --- |
| `10.42.0.10` | PC: TFTP server and development tools |
| `10.42.0.20` | Linux: telnet console and dashboard at `http://10.42.0.20/` |
| `10.42.0.21` | FPGA network node, enabled with `node on` after each boot |

```powershell
.\dev.ps1 sh "uname -a" "ebazctl pins"  # Run commands on Linux
.\dev.ps1 run ditherpwm test           # Compile, transfer, and run a board program
.\dev.ps1 jtag scan                   # Check the JTAG chain
.\dev.ps1 sh "node on"                # Enable the FPGA network node
.\dev.ps1 regs id                     # Read FPGA registers over UDP
.\dev.ps1 regs watch                  # Watch Ethernet counters
```

Run `.\dev.ps1` for all commands. The [workflow guide](docs/workflow.md) covers
adding peripherals, writing board programs, capturing ILA traces, and streaming
telemetry. Register addresses are in the [register map](docs/registers.md).

## Current state and limits

The [recorded hardware results](docs/status.md) include a passing 7/7 regression
run, timing closure at 125 MHz, Linux networking, FPGA packet handling, and Pico
JTAG programming. That page distinguishes measured results from untested changes.

- **Pin coverage:** only DATA3 pins 19/20 and the LEDs have been physically verified.
  Other header assignments are candidates from the EBAZ4205 map. UART, I2C, and SPI
  checks so far use internal loopbacks.
- **FPGA networking:** the node has one reply buffer and dropped about 0.2% of
  requests during the recorded load test.
- **Known faults:** XADC temperature/voltage conversion does not work. Programming
  through Linux's `/dev/xdevcfg` hung the board; use U-Boot or JTAG.
- **Boot support:** the current system uses the stock Linux 4.6 kernel. A modern
  kernel and standalone boot without the PC are future work.

See [troubleshooting](docs/troubleshooting.md) for known failure modes and fixes,
and the [roadmap](docs/roadmap.md) for planned work.

## Repository layout

| Path | Contents |
| --- | --- |
| [`platform/`](platform/) | Verilog, self-checking simulation, Vivado build script, and pin constraints |
| [`apps/`](apps/) | Board programs, dashboard, and register definitions |
| [`linux/`](linux/) | Kernel extraction, device-tree patching, and initramfs builders |
| [`tools/`](tools/) | Boot and TFTP tools, JTAG/ILA tools, UDP clients, and hardware tests |
| [`pico/`](pico/) | Pico serial/JTAG firmware and its build script |
| [`board/`](board/) | Factory device tree and kernel configuration |
| [`docs/`](docs/) | Setup, hardware, workflow, register map, test results, and troubleshooting |
| [`legacy/`](legacy/) | Small bring-up designs for loading a bitstream and testing AXI, GPIO, and UART |
| [`dev.ps1`](dev.ps1) | Entry point for development commands |

Local builds go into `dist/`; Vivado scratch files and toolchains live under
`%LOCALAPPDATA%\EBAZ4203`. Factory NAND dumps stay in `backup/`. These generated
and local files are not included in the repository.

## Hardware precautions

- **Pins 1 and 2 of every DATA header carry 12 V. (AMENDMENT THE 2,3 DATA PLUGS HAVE 3.3V NOT 12V ON THOSE PINS)** Logic signals are 3.3 V and are 
  not 5 V tolerant. Check the [pin map](docs/hardware.md#header-pins) before connecting anything.
- Back up the NAND before experimenting. The development workflow reads the
  factory firmware and loads new images into RAM without writing NAND.
- Keep the board on a direct Ethernet cable to the development PC. The factory
  image contains mining software; the development services have no authentication.
- After a JTAG session, reset through `.\dev.ps1 jtag reset` or boot through
  `.\dev.ps1 boot` to avoid the documented ARM reset-vector-catch issue.

## References and upstream work

- [xjtuecho/EBAZ4205 wiki](https://github.com/xjtuecho/EBAZ4205/wiki) and
  [KeitetsuWorks/EBAZ4205](https://github.com/KeitetsuWorks/EBAZ4205) (MIT) provided
  starting points for pin and PHY information. Unmeasured pins remain marked as candidates.
- The Pico JTAG firmware is adapted from [kholia/xvc-pico](https://github.com/kholia/xvc-pico) (MIT).
- The initramfs uses Debian's static BusyBox package.
