# Getting started: from a stock EBAZ4203 to this setup

This is the path we took, in the order that works. Budget an afternoon; most of it is waiting for
Vivado. Everything runs from a Windows PC (ours is a Windows Server VM with USB passthrough).

## 1. What you need

| Item | Why |
| --- | --- |
| EBAZ4203 board + 12 V supply | the board (the EBAZ4205 is a close sibling, see [hardware.md](hardware.md)) |
| Raspberry Pi Pico (or Pico W) + USB cable | console bridge **and** JTAG cable, one device |
| A spare Ethernet port on the PC and a cable | the board is wired straight to the PC |
| Soldering iron, 6 thin wires | Pico to the board's console and JTAG pads |
| Vivado ML 2025.2 (Standard, free) | FPGA builds, JTAG, ILA (`C:\AMDDesignTools\2025.2`) |
| Python 3 | all PC-side tools |

## 2. Wiring

Power the board from its own supply; connect grounds. **Power the board before plugging in the Pico**:
the Pico can back-feed an unpowered board through the console pin.

| Pico | Board |
| --- | --- |
| GND | GND |
| GP0 (UART TX) | console RX |
| GP1 (UART RX) | console TX |
| GP6 | JTAG TMS |
| GP7 | JTAG TCK |
| GP8 | JTAG TDO |
| GP9 | JTAG TDI |

The Pico firmware in `pico/` assumes exactly these pins (change them in `pico/xvc-firmware/jtag.h`).
JTAG is optional for the basic flow (console + Ethernet are enough), but it removes every button press
and gives you the logic analyzer.

Cable the board's Ethernet port directly to the PC. Give that PC port the address **10.42.0.10/24**.

## 3. PC setup

```powershell
python -m pip install --user -r tools\requirements.txt          # pyserial, fdt, pyusb, libusb-package
```

1. **Firewall.** Allow TFTP from the board, once, from an administrator PowerShell:
   `New-NetFirewallRule -DisplayName 'EBAZ TFTP' -Direction Inbound -Action Allow -Protocol UDP -LocalPort 69 -RemoteAddress 10.42.0.20`
2. **Pico firmware.** Hold BOOTSEL while plugging the Pico in; it appears as a drive `RPI-RP2`. Copy
   `dist\pico\xvcPico-ebaz.uf2` onto it (build it first with `.\dev.ps1 pico`, which also downloads its
   toolchain). Later updates need no button: `.\dev.ps1 pico -Flash`.
3. **USB driver for JTAG.** The Pico shows up as a COM port plus vendor interfaces. Install the
   **libusbK** driver for *interface 3* with [Zadig](https://zadig.akeo.ie/) (Options, List all devices).
4. Find the Pico's COM port. The tools assume **COM4**; change `PORT` at the top of `tools\ebaz.py`
   otherwise.
5. `.\dev.ps1 doctor` should now report everything except the board's Linux as ok.

## 4. Meet the board

Open the COM port at 115200 8N1 (any terminal) and power-cycle the board. You will see the factory
U-Boot, then `Hit 'd' to stop autoboot`. Without a key it boots the factory Linux (a miner; you cannot
log in). Our tools always stop it at U-Boot and load everything into RAM.

## 5. Back up the NAND first

```powershell
.\dev.ps1 backup
```

Read-only. Copies all six NAND partitions (38 MiB) into `backup\stock-<date>\`, each checked with a CRC
computed on the board. **Keep this folder safe and off the PC too.** It is also where our boot flow takes
the kernel from.

## 6. Build and boot

```powershell
.\dev.ps1 sim      # optional: simulate the FPGA design first (~5 min)
.\dev.ps1 build    # FPGA bitstream (~25 min)
.\dev.ps1 apps     # board programs + boot images (downloads its compiler on first use)
.\dev.ps1 boot     # into the board's RAM; the first time it may need RESET (or JTAG) to catch U-Boot
.\dev.ps1 test     # 7 hardware checks, ~2 minutes
```

After `boot`: `telnet 10.42.0.20`, the dashboard at `http://10.42.0.20/`, and `ping 10.42.0.21` (the
FPGA itself, after `.\dev.ps1 sh "node on"`). Continue with [workflow.md](workflow.md).

## If it does not work

[troubleshooting.md](troubleshooting.md) lists everything that went wrong for us. The two most likely:
TFTP blocked by the firewall (step 3.1), and a board that looks dead after a JTAG session (vector catch,
explained there).
