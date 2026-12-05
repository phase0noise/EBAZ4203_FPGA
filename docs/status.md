# Status

Recorded on 2026-12-04, design version `0x00040000`. "Verified" means tested on the physical board,
with the measurements below. The recorded `.\dev.ps1 test` run passed 7/7 checks; run it again to
check a new build.

## Verified on hardware

| Capability | How it was verified |
| --- | --- |
| Project FPGA design with an Ethernet path (no stock bitstream) | boots, TFTP and Linux networking through it |
| Bitstream build from scripts | timing met at 125 MHz, WNS +0.164 ns (with ILA); 51 % of LUTs, 7 of 60 BRAM, 80 DSP free |
| Load bitstream over TFTP from U-Boot | 0.3 s per bitstream |
| Linux over TFTP into RAM | eth0 100/Full, telnet, dashboard, LEDs, PL access |
| Factory NAND backup | 6 partitions, 38 MiB, CRC-checked against the board |
| 4 dithered PWM channels, float duty from Linux | measured duty equals the Q0.24 request, 0 cycles error in 2^24 |
| 2 UARTs, I2C, SPI, pin mux | internal loopbacks (`ebazctl selftest`) |
| Ethernet tap | 500/500 frames, exact byte count, 0 CRC errors in 115780 frames under stress |
| Packet engine | 1000/1000 matches, 0 false matches, 1107/1107 network commands; ping response timed at 38-47 us |
| Network node (10.42.0.21): ARP, ping, UDP echo, register access | 20 s stress next to Linux traffic: 31404 echoes, 8386 web pages from Linux, 0 CRC or kernel errors |
| Telemetry stream from the fabric | 10302 packets in 10 s, 0 lost, every interval identical |
| JTAG through the Pico | chain scan, both CPUs visible, PL programming in 53 s, remote reset |
| ILA over JTAG | received and sent frames captured off the MII wires and decoded with FCS OK; node state machine recorded cycle by cycle |
| Hands-free operation | `boot` recovers the board from factory Linux or a hang via JTAG reset |

## Known limitations and pending work

| Item | Current state |
| --- | --- |
| On-chip temperature and voltages (XADC) | never converts; cause unproven |
| Reprogramming the PL from Linux (`/dev/xdevcfg`) | hung the board; use U-Boot or JTAG |
| Header pins other than DATA3 19/20 and the LEDs | candidates from the EBAZ4205 map, not measured |
| External devices on UART/I2C/SPI | only internal loopbacks tested |
| Network node under load | 0.2 % of requests dropped (one reply buffer); a reply waits for a gap in Linux's traffic (1.7 ms worst seen) |
| Telemetry timer | 8 ns too long per interval; fixed in the RTL, not yet in a build |
| Standalone boot (no PC) | not done: would need writing NAND |
| Modern kernel | needs a Linux build host |

## Security note

Telnet, the dashboard, network commands and (with `node on writes`) FPGA register writes have no
authentication. They are meant for a direct cable between the board and one PC.
