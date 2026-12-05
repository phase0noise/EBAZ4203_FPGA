# Troubleshooting

Observed failures, their causes, and fixes. Unresolved causes and untested leads are marked explicitly.

## The board

| Symptom | Cause | Fix |
| --- | --- | --- |
| Board silent after a reset (no console, no network), shortly after any Vivado or xsdb JTAG session | `hw_server` arms **reset vector catch** (DBGVCR = 1) on both A9 cores; it survives every reset except power-on, so the next reset freezes CPU0 at address 0. xsdb shows `ARM Cortex-A9 MPCore #0 (Vector Catch)` | `xsdb tools\jtag_cleanup.tcl` resumes it. Prevention is built in: our `init` clears DBGVCR at boot and `tools\ebaz.py` clears it before every reboot. Do not reset the board by other means right after a JTAG session; check with `devmem 0xF889001C` (0 = safe) |
| No Ethernet at all with a custom bitstream | the PHY's data pins only reach the CPU through the FPGA, and its 25 MHz clock comes from U18 | keep the MII-on-EMIO wiring and U18 from `platform/` in every design |
| U-Boot: `fpga loadb` says "Part number id not recognized" | U-Boot 2015.07 cannot parse Vivado 2025.2 `.bit` headers | load the raw `.bin` with `fpga load` (the tools do) |
| U-Boot: `tftpboot` times out right after power-up | the FPGA is empty after power-up, so U-Boot has no Ethernet | the tools load the stock bitstream from NAND first (`nand read 0x100000 0x2220000 0x300000; fpga loadb 0 0x100000 0x300000`), or `.\dev.ps1 jtag program` |
| U-Boot `ping` to the PC never answers | Windows drops ICMP echo on a Public-profile network | not a link problem; use a TFTP fetch as the link test |
| Linux hangs on boot with the stock device tree and our bitstream | the stock tree declares a UARTLite at `0x42C00000` that the fabric must provide; probing a missing PL address stalls the bus | `linux\make_boot.py` removes stock PL nodes and adds ours |
| Any read of a PL address hangs the CPU | the FPGA is not configured (or is being reconfigured); AXI accesses to it never complete | configure the PL first; stop programs that poll it (`killall webdash`) before reprogramming it live |
| `cat x.bit.bin > /dev/xdevcfg` from Linux hung the board | not found; `prog_done` read 0 afterwards and the next PL access stalled | **unsolved**: load bitstreams from U-Boot or JTAG. Untested lead: the stock tree enables only FCLK0/1 (`fclk-enable = <0x03>`) |
| Temperature/voltage read 0 (`ebazctl temp`) | the XADC accepts register writes but never completes a conversion, with the stock driver and with our logic | **unsolved**, likely its analog supply or reference is not connected on this board. Measure VCCADC/VREFP |
| Debian's ARM kernel will not boot | its `armmp` config has no Zynq, GEM or PS UART support | use the stock 4.6 kernel (what `linux\make_boot.py` does); a modern kernel needs its own build |
| Factory Linux running, no login | it is the miner image; the password is unknown | not needed: `.\dev.ps1 boot` resets the board (JTAG) and boots ours |

## The PC side

| Symptom | Cause | Fix |
| --- | --- | --- |
| TFTP never starts | Windows Firewall blocks inbound UDP 69 on the board's network | add the rule from [getting-started.md](getting-started.md) |
| Telemetry stream shows nothing | inbound UDP 4245 blocked | `tools\fpgastream.py` sends keepalives to the node first so the firewall lets replies in; use it rather than a bare listener |
| "could not reach U-Boot (is another program holding COM4?)" | a terminal or another tool has the port open, or the board is frozen (vector catch, above) | close other programs; `.\dev.ps1 jtag reset` |
| Vivado fails on paths, or is very slow | it does not like UNC paths (`\\server\share`) | the scripts build in `%LOCALAPPDATA%\EBAZ4203`; keep it that way |
| Simulation `$display` lines missing | `platform\sim\run_sim.ps1` filters xsim output by line prefix | start debug messages with `DBG` or `MON` |
| A register stays `X` in simulation although the code looks right | xsim mis-simulated an `always @*` block with overriding assignments | write such muxes as continuous `assign`s |
| Vivado drops a `mark_debug` signal from the ILA | marks on `ASYNC_REG` synchroniser flops are discarded | mark a registered copy instead (see `ila_mrx` in `ebaz_nettap.v`) |

## JTAG and the Pico

| Symptom | Cause | Fix |
| --- | --- | --- |
| Vivado finds no devices | firmware pins do not match the wiring (upstream xvc-pico uses GP16-19) | our firmware uses GP6-9; edit `pico\xvc-firmware\jtag.h` for other wiring |
| xsdb: "Invalid DAP ACK value", scans "device configuration unstable" | the upstream firmware clocked as fast as possible with all edges together; too fast for flying wires | our firmware: ~1 MHz TCK, edges separated |
| Only the first JTAG session after a Pico restart works | the upstream `xvcd-pico.exe` | use `tools\xvcd.py` (the scripts start it) |
| Console dies or COM port "not functioning" after JTAG traffic | the upstream firmware used TinyUSB from both cores | fixed in our firmware (bridge on core 0) |
| Console drops characters | the upstream bridge discarded unread input | fixed in our firmware |
| Pico needs new firmware | | `.\dev.ps1 pico -Flash` (COM port at 1200 baud reboots it into the bootloader); if the firmware is broken: hold BOOTSEL while plugging it in |
| Pico in bootloader mode does not appear in the VM | different USB ID (2E8A:0003) than normal operation | allow that ID in the VM's USB passthrough |

## Timing

The build stops with "TIMING NOT MET" instead of writing a bitstream. The failing paths are in
`%LOCALAPPDATA%\EBAZ4203\platform-build\out\ebaz_base_timing_FAILED.rpt`. Typical fixes that worked here:
a register slice on the AXI interconnect, splitting a wide decision into two pipeline stages, and
registering a block-RAM write port.
