set source_dir [file dirname [file normalize [info script]]]
set part xc7z010clg400-1

read_verilog [file join $source_dir smoke_test.v]
synth_design -top smoke_test -part $part
create_clock -name configuration_clock -period 10 [get_pins startup/CFGMCLK]
opt_design
place_design
route_design

set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
report_utilization
report_timing_summary
write_bitstream -force smoke_test.bit
