# Memory map and registers

All addresses as seen by the CPU (`devmem` on Linux, `md.l`/`mw.l` in U-Boot). Programs use
`apps/ebaz_pl.h`. The authoritative description is the comment block at the top of each RTL file; this
page collects them. Over the network (FPGA register access, `tools/fpgaregs.py`) the same PL-window
offsets are used without the base.

## Address map

| Address | Size | What |
| --- | --- | --- |
| `0x40000000` | 8 KiB | AXI BRAM (scratch memory in the FPGA) |
| `0x42C00000` | 64 KiB | AXI UARTLite 0, Linux `/dev/ttyUL0`, IRQ 61 |
| `0x42C10000` | 64 KiB | AXI UARTLite 1, Linux `/dev/ttyUL1`, IRQ 62 |
| `0x43C00000` | 4 KiB | **PL window**: our block `ebaz_pl`, everything below |
| `0xE0005000` | | PS I2C1, pins through the FPGA, Linux `/dev/i2c-1` |
| `0xE000A000` | | PS GPIO; EMIO banks 2 and 3 are the header/LED pads (GPIO 54 + pad) |
| `0xF8890000`, `0xF8892000` | | Cortex-A9 CPU0/CPU1 debug registers (DBGVCR at +0x01C, unlock +0xFB0) |

Clocks: FCLK0 125 MHz for the whole PL window (1 cycle = 8 ns), FCLK3 25 MHz to the Ethernet PHY.

## PL window: core (`platform/rtl/ebaz_pl.v`)

| Offset | Name | Access | Meaning |
| --- | --- | --- | --- |
| `0x000` | ID | ro | `0xEBA24203` |
| `0x004` | VERSION | ro | `0x00040000` (network node and later) |
| `0x008` | SCRATCH | rw | free for tests |
| `0x00C` | CYCLES | ro | free-running 125 MHz counter |
| `0x010 + 0x10*k` | PWM k (k = 0..3) | | +0 CTRL (bit0 enable, bit1 dither), +4 DUTY (Q0.24, `0x1000000` = 100 %), +8 RES (PWM bits 4..16, default 10), +C MEAS (high cycles in the last 2^24-cycle window) |
| `0x050 + 8*k` | ROUTE k | rw | pads driven by PWM k: LO = pads 0-31, +4 HI = pads 32-43 |
| `0x070` / `0x074` | INV LO/HI | rw | invert routed outputs per pad (reset: LED pads 42, 43) |
| `0x078` / `0x07C` | PAD_IN LO/HI | ro | live level of every pad |
| `0x080` / `0x088` | ROUTE_RXACT / TXACT | rw | pads that flash on received / sent frames (LO, +4 HI) |
| `0x090` | PERIPH_EN | rw | pin functions: bit0 UART0, 1 UART1, 2 I2C, 3 SPI; loopbacks: bit8 UART0, 9 UART1, 11 SPI |
| `0x0C0` / `0x0C8` | ROUTE_TRIG / NETPWM | rw | pads driven by the packet-engine trigger / network PWM |

A pad is, in priority order: an enabled peripheral, a routed source, otherwise PS GPIO.

## SPI master (`ebaz_spi.v`), `0x0A0`

| Offset | Name | Meaning |
| --- | --- | --- |
| `0x0A0` | CTRL | bit0 CPOL, bit1 CPHA, [15:8] DIV: SCK = 125 MHz / (2 (DIV+1)) |
| `0x0A4` | CS | bit0 = 1 drives chip select low |
| `0x0A8` | DATA | write: send a byte; read: byte received by the last transfer |
| `0x0AC` | STATUS | bit0 busy |

## Sensors (`ebaz_xadc.v`), `0x0B0`

TEMP `0x0B0` (deg C = raw x 503.975 / 65536 - 273.15), VCCINT `0x0B4`, VCCAUX `0x0B8`, VCCBRAM `0x0BC`
(V = raw x 3 / 65536). **Reads 0 on our board**; see troubleshooting.

## Ethernet tap (`ebaz_nettap.v`), `0x100`

| Offset | Name | Meaning |
| --- | --- | --- |
| `0x100` | CTRL | write bit0 clear counters, bit1 arm capture |
| `0x104` | CAP_FILTER | [15:0] EtherType to capture (0 = any), bit16 transmit side |
| `0x108` | CAP_STATUS | bit0 captured, bit1 armed, [27:16] captured length |
| `0x110`-`0x134` | RX counters | frames, bytes, CRC errors, broadcast, multicast, ARP, IPv4, IPv6, max length, last length |
| `0x140`-`0x164` | TX counters | the same for frames sent to the PHY (including the network node's) |
| `0x180`-`0x1BC` | CAPTURE | first 64 bytes of the captured frame (little-endian words) |

Byte counts and lengths include the 4-byte FCS.

## Packet engine (`ebaz_pktengine.v`), `0x200`-`0x5FF`

Four rules, each matching the first 64 bytes of received or sent frames against a value/mask pattern.

| Offset | Name | Meaning |
| --- | --- | --- |
| `0x200 + 0x40*r` | rule r | +00 CTRL (bit0 enable, 1 transmit, 2 trigger, 3 log, 4 command), +04 MINLEN, +08 OFFSET (of the 4-byte tag), +0C HITS, +10 BYTES, +14/+18 last hit time (64-bit), +1C TAG |
| `0x300` | TRIG_WIDTH | trigger pulse in cycles (reset 10 ms) |
| `0x304` | NET_DUTY | duty of the network-controlled PWM (Q0.24) |
| `0x308` / `0x30C` | NET_CMDS / NET_MEAS | commands executed / measured duty |
| `0x310` | LAT_CFG | bit0 enable, [3:2] start rule, [5:4] stop rule |
| `0x314`-`0x328` | latency | count, last, min, max, sum (64-bit), in cycles |
| `0x32C` | CTRL | write bit0: clear counters, latency and log |
| `0x330` / `0x334` | TIME | 64-bit free-running time |
| `0x340` | LOG_STATUS | [7:0] events waiting, [31:16] dropped |
| `0x344`-`0x350` | log head | time (64-bit), info ([11:0] length, [12] transmit, [17:16] rule), tag |
| `0x354` | LOG_POP | write: drop the head entry |
| `0x400 + 0x80*r` | pattern r | 16 value words, then +0x40 16 mask words (frame byte 0 in bits 7:0) |

Remote command (rules with the command bit): tag byte 0 = opcode, bytes 1-3 = value. 1 sets NET_DUTY,
2 toggles the trigger, 3 pulses it. `tools/netcmd.py` sends them (UDP to port 4242, payload `EBAZ`).

## Network node (`ebaz_netnode.v`), `0x600`-`0x6BC`

| Offset | Name | Meaning |
| --- | --- | --- |
| `0x600` | CTRL | bit0 enable, 1 transmit injection, 2 allow register writes, 3 ARP, 4 ping, 5 UDP echo, 6 UDP registers (reset 0; `node on` writes `0x7B`) |
| `0x604` / `0x608` | MAC | reset `02:eb:a2:42:03:01` |
| `0x60C` | IP | reset 10.42.0.21 |
| `0x610` | PORT | register protocol port (reset 4243) |
| `0x614`-`0x620` | replies | ARP, ping, UDP echo, register packets |
| `0x624` / `0x628` | DROP_BUSY / DROP_BAD | requests lost while busy / unanswerable frames for us |
| `0x62C` | TX_FRAMES | frames injected |
| `0x630` / `0x634` | LAST_LAT / MAX_LAT | request end to reply start, cycles |
| `0x638` | OPS | register operations done |
| `0x63C` | CLEAR | write bit0: clear counters |
| `0x640` | S_CTRL | stream: bit0 enable, [20:16] number of registers (1..16) |
| `0x644` | S_PERIOD | interval in cycles (reset 1 ms, minimum 10 us) |
| `0x648`-`0x654` | collector | MAC HI/LO, IP, UDP port (sent from port 4244) |
| `0x658` / `0x65C` | S_SENT / S_SKIPPED | |
| `0x680 + 4*i` | S_ADDR i | PL offset of stream register i (reset `0x00C`, `0x110`, `0x140`, `0x630`) |

**Register protocol** (UDP to 10.42.0.21:4243, big-endian): `EBRG`, 4-byte sequence, up to 32
operations of 8 bytes (opcode 1 read / 2 write, 0, 12-bit PL offset, 4 data bytes). Reply `EBRR`, same
sequence, opcode | 0x80 done or | 0x40 refused, data. Writes need CTRL bit2 (`node on writes`).

**Stream payload** (to the collector): `EBTS`, 32-bit sequence, 64-bit timestamp (cycles), N 32-bit
values. UDP sent to port 4244 of the node is accepted silently (firewall keepalives).

## PS GPIO for the pads

EMIO bank 2 = GPIO 54-85 = pads 0-31, bank 3 = GPIO 86-97 = pads 32-43.

| | Bank 2 | Bank 3 |
| --- | --- | --- |
| DATA (write) | `0xE000A048` | `0xE000A04C` |
| DATA_RO (read) | `0xE000A068` | `0xE000A06C` |
| DIRM (1 = output) | `0xE000A284` | `0xE000A2C4` |
| OEN (1 = drive) | `0xE000A288` | `0xE000A2C8` |

Linux numbers these GPIOs from base 906 (`/sys/class/gpio`); the LEDs are `ebaz:green` and `ebaz:red`
under `/sys/class/leds`.
