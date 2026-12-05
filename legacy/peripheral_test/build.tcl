set test_dir [file dirname [file normalize [info script]]]
# The LED assignments start from the EBAZ4205 reference for the two indicators.
set axi_gpio_design [dict create diagram peripheral_test_system module peripheral_test \
    source [file join $test_dir peripheral_test.v] control_width 6 read_port status \
    bitstream peripheral_test.bit uart_baud 115200 inputs {data3_20 U19 PULLUP} \
    outputs {data3_19 V20 PULLUP led_green_n W13 NONE led_red_n W14 NONE}]
source [file join $test_dir .. axi_counter build.tcl]
