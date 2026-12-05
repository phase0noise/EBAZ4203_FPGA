# Roadmap

Roughly in order of value for a development platform. Each item names the place in the code to start.

## Next

1. **Network node without drops.** A second reply buffer in `ebaz_netnode.v` so a request that arrives
   while a reply is being sent is queued, not dropped (0.2 % under flood today). Watch it with the ILA
   (`.\dev.ps1 build -Ila`, `.\dev.ps1 jtag ila node`).
2. **Timing headroom.** The design closes at 125 MHz with ~0.16 ns to spare. Before adding big logic,
   give compute blocks their own slower clock (FCLK1) or pipeline the packet engine and node further.
3. **Measure the header pins.** Toggle each candidate pad from `ebazctl` and check it with a meter or an
   LED; mark verified pins in `docs/hardware.md` and `platform/ebaz4203.xdc`.
4. **Real devices on UART/I2C/SPI.** A second board on UART0 (DATA3 19/20, the proven pins), an I2C
   sensor, an SPI flash (`ebazctl spi 9f 00 00 00` reads a JEDEC ID).

## Bigger steps

- **High-bandwidth path.** AXI DMA through an HP port into DDR, with PL interrupts (IRQ_F2P), for blocks
  that move real data (capture to memory, compute engines).
- **Compute in the fabric.** The 80 DSP slices are unused; a pipelined engine (fractals, filters) with
  results served by the dashboard.
- **FPGA networking.** Packet generation from the fabric beyond replies, packet capture to the PC as pcap
  with hardware timestamps, or a full UDP stack in logic.
- **Fix `/dev/xdevcfg`** so designs can be swapped from Linux without a reboot (start with the FCLK
  enables in the device tree).
- **Modern kernel.** Needs a Linux build host (or WSL); then mainline Zynq support, `spidev`, device-tree
  overlays.
- **Standalone boot.** The factory U-Boot loads the bitstream, kernel, tree and ramdisk from fixed NAND
  offsets ([hardware.md](hardware.md)). Writing our images there would boot this system without a PC.
  This is the first step that writes flash: only with the NAND backup in hand, never touching
  `nand-fsbl-uboot`.
