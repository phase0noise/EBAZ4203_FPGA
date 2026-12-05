# Legacy bring-up designs

The first designs used to bring this board up, kept because they still build and are the simplest
possible examples. They predate `platform/` and load through the factory U-Boot (XMODEM or TFTP).

| Design | What it proved |
| --- | --- |
| `smoke_test` | a bitstream loads and the fabric runs (configuration clock, no PS) |
| `axi_counter` | PS to PL register access over AXI GPIO; its `build.tcl` is shared by the next two |
| `gpio_probe` | DATA3 pins 19/20 as inputs, with an LFSR error counter |
| `peripheral_test` | LEDs, DATA3 UART loopback through an AXI UARTLite, PS FCLK0 at 125 MHz |

Build any of them from a local scratch directory: `vivado -mode batch -source <path>\legacy\<design>\build.tcl`.
