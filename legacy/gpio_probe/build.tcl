set probe_dir [file dirname [file normalize [info script]]]
set axi_gpio_design [dict create diagram gpio_probe_system module gpio_probe \
    source [file join $probe_dir gpio_probe.v] control_width 3 read_port status \
    bitstream gpio_probe.bit inputs {data3_19 V20 PULLUP data3_20 U19 PULLDOWN}]
source [file join $probe_dir .. axi_counter build.tcl]
