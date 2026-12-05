# Vivado hardware-manager script for the Pico XVC cable (see tools\jtag.ps1, which starts the servers).
#   vivado -mode batch -source tools/jtag.tcl -tclargs scan
#   vivado -mode batch -source tools/jtag.tcl -tclargs program <file.bit> [<file.ltx>]
set cmd  [lindex $argv 0]
set bit  [lindex $argv 1]
set ltx  [lindex $argv 2]

open_hw_manager
connect_hw_server -url localhost:3121 -allow_non_jtag
if {[catch {open_hw_target -xvc_url localhost:2542} err]} {
    puts "JTAG no devices on the chain (wiring, firmware pins, or board power): $err"
    exit 2
}
set zynq ""
foreach d [get_hw_devices] {
    puts "JTAG device [get_property NAME $d] part [get_property PART $d] idcode [get_property IDCODE_HEX $d]"
    if {[string match "xc7z*" [get_property PART $d]]} { set zynq $d }
}
if {$zynq eq ""} { puts "JTAG no Zynq PL device found"; exit 3 }
refresh_hw_device -quiet $zynq
puts "JTAG DONE pin: [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $zynq]"

if {$cmd eq "program"} {
    if {![file exists $bit]} { puts "JTAG missing bitstream $bit"; exit 4 }
    set_property PROGRAM.FILE $bit $zynq
    if {$ltx ne "" && [file exists $ltx]} { set_property PROBES.FILE $ltx $zynq }
    set t0 [clock milliseconds]
    program_hw_devices $zynq
    refresh_hw_device $zynq
    puts "JTAG programmed in [expr {([clock milliseconds] - $t0) / 1000.0}] s, DONE pin: [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $zynq]"
}
close_hw_target
puts "JTAG ok"
