set source_dir [file dirname [file normalize [info script]]]
set part xc7z010clg400-1

if {![info exists axi_gpio_design]} {
    set axi_gpio_design [dict create diagram counter_system module axi_counter \
        source [file join $source_dir axi_counter.v] control_width 2 \
        read_port count bitstream axi_counter.bit inputs {}]
}

set diagram [dict get $axi_gpio_design diagram]
set module [dict get $axi_gpio_design module]
set inputs [dict get $axi_gpio_design inputs]
set outputs {}
if {[dict exists $axi_gpio_design outputs]} {
    set outputs [dict get $axi_gpio_design outputs]
}
set has_uart [dict exists $axi_gpio_design uart_baud]
create_project -in_memory -part $part
set_property target_language Verilog [current_project]
set_property source_mgmt_mode All [current_project]
add_files -norecurse [list [dict get $axi_gpio_design source] \
    [file join $source_dir .. board fpga_clock_reset.v]]
update_compile_order -fileset sources_1
create_bd_design $diagram

# This bitstream runs after the factory bootloader has initialized the PS and DDR.
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7
set_property CONFIG.PCW_USE_M_AXI_GP0 1 [get_bd_cells ps7]
if {$has_uart} {
    # The factory bootloader already programs FCLK0 to 125 MHz.
    set_property -dict {CONFIG.PCW_EN_CLK0_PORT 1 CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ 125} [get_bd_cells ps7]
}
make_bd_intf_pins_external [get_bd_intf_pins ps7/DDR]
make_bd_intf_pins_external [get_bd_intf_pins ps7/FIXED_IO]

create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi
set_property -dict [list CONFIG.NUM_SI 1 CONFIG.NUM_MI [expr {1 + $has_uart}]] [get_bd_cells axi]
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 gpio
set_property -dict [list CONFIG.C_IS_DUAL 1 CONFIG.C_GPIO_WIDTH 32 \
    CONFIG.C_ALL_INPUTS 1 CONFIG.C_GPIO2_WIDTH [dict get $axi_gpio_design control_width] \
    CONFIG.C_ALL_OUTPUTS_2 1] [get_bd_cells gpio]
create_bd_cell -type module -reference $module peripheral

connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi/M00_AXI] [get_bd_intf_pins gpio/S_AXI]
set clock_source peripheral/clock
set clock_loads {ps7/M_AXI_GP0_ACLK axi/ACLK axi/S00_ACLK axi/M00_ACLK gpio/s_axi_aclk}
set reset_loads {axi/ARESETN axi/S00_ARESETN axi/M00_ARESETN gpio/s_axi_aresetn}
if {$has_uart} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_uartlite:2.0 uartlite
    set_property CONFIG.C_BAUDRATE [dict get $axi_gpio_design uart_baud] [get_bd_cells uartlite]
    connect_bd_intf_net [get_bd_intf_pins axi/M01_AXI] [get_bd_intf_pins uartlite/S_AXI]
    connect_bd_net [get_bd_pins uartlite/tx] [get_bd_pins peripheral/uart_tx]
    connect_bd_net [get_bd_pins peripheral/uart_rx] [get_bd_pins uartlite/rx]
    set clock_source ps7/FCLK_CLK0
    lappend clock_loads peripheral/fabric_clock axi/M01_ACLK uartlite/s_axi_aclk
    lappend reset_loads axi/M01_ARESETN uartlite/s_axi_aresetn
    assign_bd_address -offset 0x42c00000 -range 0x10000 \
        -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs uartlite/S_AXI/Reg]
}
connect_bd_net [get_bd_pins $clock_source] [get_bd_pins $clock_loads]
connect_bd_net [get_bd_pins peripheral/resetn] [get_bd_pins $reset_loads]
connect_bd_net [get_bd_pins peripheral/[dict get $axi_gpio_design read_port]] [get_bd_pins gpio/gpio_io_i]
connect_bd_net [get_bd_pins gpio/gpio2_io_o] [get_bd_pins peripheral/control]

foreach {name pin bias} $inputs {
    set port [create_bd_port -dir I $name]
    connect_bd_net $port [get_bd_pins peripheral/$name]
}
foreach {name pin bias} $outputs {
    set port [create_bd_port -dir O $name]
    connect_bd_net $port [get_bd_pins peripheral/$name]
}
assign_bd_address -offset 0x41200000 -range 0x10000 \
    -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs gpio/S_AXI/Reg]
validate_bd_design
save_bd_design

set bd_file [get_files ${diagram}.bd]
set_property synth_checkpoint_mode None $bd_file
generate_target all $bd_file
add_files -norecurse [make_wrapper -files $bd_file -top]
synth_design -top ${diagram}_wrapper -part $part
if {!$has_uart} {
    create_clock -name configuration_clock -period 10 [get_pins -hier -filter {REF_PIN_NAME == CFGMCLK}]
}
foreach {name pin bias} $inputs {
    set_property -dict [list PACKAGE_PIN $pin IOSTANDARD LVCMOS33 PULLTYPE $bias] [get_ports $name]
}
foreach {name pin bias} $outputs {
    set_property -dict [list PACKAGE_PIN $pin IOSTANDARD LVCMOS33 PULLTYPE $bias DRIVE 4 SLEW SLOW] [get_ports $name]
}
opt_design
place_design
route_design

set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
report_timing_summary
write_bitstream -force [dict get $axi_gpio_design bitstream]
