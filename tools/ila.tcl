# Arm the ILA over JTAG, wait for an Ethernet frame on the MII wires, save the capture as CSV.
#   vivado -mode batch -source tools/ila.tcl -tclargs <probes.ltx> <out.csv> <mrx|mtx>
# mrx = frames from the PHY (received), mtx = frames to the PHY (sent): trigger when data-valid goes high.
# node = trigger when the network node's reply builder leaves idle.
set ltx [lindex $argv 0]
set csv [lindex $argv 1]
set dir [lindex $argv 2]

open_hw_manager
connect_hw_server -url localhost:3121 -allow_non_jtag
if {[catch {open_hw_target -xvc_url localhost:2542} err]} { puts "ILA no JTAG target: $err"; exit 2 }
set dev [lindex [get_hw_devices xc7z010*] 0]
current_hw_device $dev
set_property PROBES.FILE $ltx $dev
set_property FULL_PROBES.FILE $ltx $dev
refresh_hw_device $dev
set ila [lindex [get_hw_ilas -of_objects $dev] 0]
if {$ila eq ""} { puts "ILA none in the running bitstream (built without -Ila?)"; exit 3 }
foreach p [get_hw_probes -of_objects $ila] { puts "ILA probe [get_property NAME $p] ([get_property WIDTH $p] bits)" }

set_property CONTROL.DATA_DEPTH 4096 $ila
set_property CONTROL.TRIGGER_POSITION 128 $ila
set_property CONTROL.TRIGGER_CONDITION AND $ila
if {$dir eq "node"} {
    set p [get_hw_probes -of_objects $ila -filter {NAME =~ *node/st*}]
    if {$p eq ""} { puts "ILA no node state probe"; exit 4 }
    set_property TRIGGER_COMPARE_VALUE neq4'h0 $p
} else {
    set p [get_hw_probes -of_objects $ila -filter "NAME =~ *ila_${dir}*"]
    if {$p eq ""} { puts "ILA no probe for $dir"; exit 4 }
    # {clock, valid, data[3:0]}: trigger when valid is high
    set_property TRIGGER_COMPARE_VALUE eq6'bX1XXXX $p
}
run_hw_ila $ila
puts "ILA armed on $dir data-valid"
if {[catch {wait_on_hw_ila -timeout 1 $ila} err]} { puts "ILA no trigger within 1 minute: $err"; exit 5 }
set data [upload_hw_ila_data $ila]
write_hw_ila_data -force -csv_file $csv $data
puts "ILA captured to $csv"
