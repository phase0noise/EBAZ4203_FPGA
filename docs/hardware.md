# Hardware

## The board

| Component | Details |
| --- | --- |
| SoC | Xilinx XC7Z010-1CLG400 (2x Cortex-A9 at 666 MHz, 17600 LUT, 60 BRAM36, 80 DSP) |
| Memory | 512 MiB DDR3, 128 MiB NAND (Winbond W29N01HV) |
| Ethernet | ICPlus IP101 PHY, 100 Mbit MII, **wired to FPGA pins**: the PS MAC reaches it through EMIO |
| Console | PS UART (`ttyPS0`), 115200 8N1 |
| Boot | factory FSBL + U-Boot 2015.07 from NAND; boot mode straps select NAND |
| LEDs | green W13, red W14, both active low |
| Headers | DATA1, DATA2, DATA3, 20 pins each |

The EBAZ4205 is the same family and much better documented; most of its pin data applies, but treat it
as a candidate until checked on your own board.

## Header pins

**Pins 1 and 2 of every DATA header are 12 V.** Pins 3, 4, 12 are GND, pin 10 is not connected. All
other pins are 3.3 V LVCMOS, not 5 V tolerant. In our design every pin starts as a high-impedance input.

`pad` is the index used by the FPGA design (EMIO GPIO number = 54 + pad; `ebazctl pins` prints this).

| Pin | DATA1 (pad, FPGA pin) | DATA2 | DATA3 | DATA3 function in our design |
| --- | --- | --- | --- | --- |
| 5 | 0 A20 | 14 G20 | 28 M19 | SPI SCK |
| 6 | 1 H16 | 15 J18 | 29 N20 | SPI MOSI |
| 7 | 2 B19 | 16 G19 | 30 P18 | SPI MISO |
| 8 | 3 B20 | 17 H20 | 31 M17 | SPI CS |
| 9 | 4 C20 | 18 J19 | 32 N17 | |
| 11 | 5 H17 | 19 K18 | 33 P20 | |
| 13 | 6 D20 | 20 K19 | 34 R18 | |
| 14 | 7 D18 | 21 J20 | 35 R19 | |
| 15 | 8 H18 | 22 L16 | 36 P19 | I2C SCL |
| 16 | 9 D19 | 23 L19 | 37 T20 | I2C SDA |
| 17 | 10 F20 | 24 M18 | 38 U20 | UART1 TX |
| 18 | 11 E19 | 25 L20 | 39 T19 | UART1 RX |
| 19 | 12 F19 | 26 M20 | 40 V20 | UART0 TX (**verified**) |
| 20 | 13 K17 | 27 L17 | 41 U19 | UART0 RX (**verified**) |

LEDs are pads 42 (green, W13) and 43 (red, W14). **Verified on our EBAZ4203:** DATA3 pins 19 and 20 and
both LEDs. All other header pins come from the EBAZ4205 map and have not been measured yet.

## Ethernet PHY (verified)

| Signal | FPGA pin | Signal | FPGA pin |
| --- | --- | --- | --- |
| RX clock | U14 | TX clock | U15 |
| RX valid | W16 | TX enable | W19 |
| RXD0-3 | Y16 V16 V17 Y17 | TXD0-3 | W18 Y18 V18 Y19 |
| MDC | W15 | MDIO | Y14 |
| PHY 25 MHz clock | U18 (from PS FCLK3) | | |

Every working design drives 25 MHz on U18 for the PHY. The cost-reduced board revision is reported to
have no PHY crystal, so keep U18 driven; we have not checked whether ours has one. Any bitstream that
leaves these pins out (most examples on the internet) has no Ethernet, because the PHY's data pins only
reach the CPU through the FPGA.
U15 is the N half of a clock-capable pair and cannot drive a global clock buffer, so the TX clock runs on
local routing (`CLOCK_BUFFER_TYPE NONE` in the XDC).

## NAND layout (factory)

| Partition | Offset | Size | Contents |
| --- | --- | --- | --- |
| nand-fsbl-uboot | 0x0000000 | 3 MiB | FSBL + U-Boot: **the one part that cannot be rebuilt** |
| nand-linux | 0x0300000 | 5 MiB | kernel uImage, Linux 4.6.0-xilinx |
| nand-device-tree | 0x0800000 | 128 KiB | device tree |
| nand-rootfs | 0x0820000 | 10 MiB | ramdisk uImage |
| nand-jffs2 | 0x1220000 | 16 MiB | miner configuration |
| nand-bitstream | 0x2220000 | 94 MiB | stock FPGA image at its start (`fpga loadb 0 <addr> 0x300000`) |

## Boot flow we use

1. Power-on: BootROM, FSBL and U-Boot from NAND. The FSBL configures DDR, clocks and pins.
2. Our tool stops autoboot (`d`), then over TFTP: `fpga load` our bitstream (`.bin`; U-Boot 2015.07
   rejects Vivado 2025.2 `.bit` headers), then kernel, initramfs and device tree into RAM, then `bootm`.
3. If the FPGA is empty (cold power-up), U-Boot has no Ethernet. The tool then first loads the stock
   bitstream from NAND, or you program ours over JTAG (`.\dev.ps1 jtag program`).

A PS reset (RESET button, `reboot`, JTAG reset) does **not** clear the FPGA, so after the first boot the
network survives every reboot.

## Debug wiring

The Pico runs our firmware (`pico/xvc-firmware`): console bridge on GP0/GP1 (COM port, 115200) and JTAG
on GP6 TMS, GP7 TCK, GP8 TDO, GP9 TDI at about 1 MHz. JTAG sees two devices: the ARM DAP (IDCODE
`4BA00477`) and the FPGA (`13722093`).
