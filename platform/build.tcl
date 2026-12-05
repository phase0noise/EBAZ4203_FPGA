# EBAZ4203 platform base design.
#
# The stock bootloader has already initialised the PS (clocks, DDR, MIO), so this
# bitstream only describes the fabric: it re-creates the Ethernet PHY path that the
# stock image provides, so the network keeps working while our own design is loaded.
#
# Run from a local (non-UNC) scratch directory:
#   vivado -mode batch -source <repo>/platform/build.tcl -tclargs <outdir>
set platform_dir [file dirname [file normalize [info script]]]
set out_dir [expr {$argc > 0 ? [file normalize [lindex $argv 0]] : [pwd]}]
set with_ila [expr {$argc > 1 && [lindex $argv 1] eq "ila"}]
set part xc7z010clg400-1
set name ebaz_base

create_project -in_memory -part $part
set_property target_language Verilog [current_project]
set_property source_mgmt_mode All [current_project]
add_files -norecurse [glob [file join $platform_dir rtl *.v]]
add_files -fileset constrs_1 -norecurse [file join $platform_dir ebaz4203.xdc]
update_compile_order -fileset sources_1

create_bd_design $name

# ---------------------------------------------------------------- Processing system
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7
set_property -dict [list \
    CONFIG.PCW_USE_M_AXI_GP0 1 \
    CONFIG.PCW_EN_CLK0_PORT 1 CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ 125 \
    CONFIG.PCW_EN_CLK3_PORT 1 CONFIG.PCW_FPGA3_PERIPHERAL_FREQMHZ 25 \
    CONFIG.PCW_ENET0_PERIPHERAL_ENABLE 1 CONFIG.PCW_ENET0_ENET0_IO EMIO \
    CONFIG.PCW_ENET0_GRP_MDIO_ENABLE 1 CONFIG.PCW_ENET0_GRP_MDIO_IO EMIO \
    CONFIG.PCW_ENET0_PERIPHERAL_FREQMHZ {100 Mbps} \
    CONFIG.PCW_ENET_RESET_ENABLE 0 \
    CONFIG.PCW_GPIO_EMIO_GPIO_ENABLE 1 CONFIG.PCW_GPIO_EMIO_GPIO_IO 44 \
    CONFIG.PCW_I2C1_PERIPHERAL_ENABLE 1 CONFIG.PCW_I2C1_I2C1_IO EMIO \
    CONFIG.PCW_USE_FABRIC_INTERRUPT 1 CONFIG.PCW_IRQ_F2P_INTR 1 \
    ] [get_bd_cells ps7]
make_bd_intf_pins_external [get_bd_intf_pins ps7/DDR]
make_bd_intf_pins_external [get_bd_intf_pins ps7/FIXED_IO]

# ---------------------------------------------------------------- Ethernet (MII on EMIO)
# The PHY is 4-bit MII; the PS GEM presents 8-bit GMII, so pad receive and trim transmit.
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 zero4
set_property -dict [list CONFIG.CONST_WIDTH 4 CONFIG.CONST_VAL 0] [get_bd_cells zero4]
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant:1.1 zero1
set_property -dict [list CONFIG.CONST_WIDTH 1 CONFIG.CONST_VAL 0] [get_bd_cells zero1]
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 rxd_pad
set_property -dict [list CONFIG.NUM_PORTS 2 CONFIG.IN0_WIDTH 4 CONFIG.IN1_WIDTH 4] [get_bd_cells rxd_pad]
create_bd_cell -type ip -vlnv xilinx.com:ip:xlslice:1.0 txd_trim
set_property -dict [list CONFIG.DIN_WIDTH 8 CONFIG.DIN_FROM 3 CONFIG.DIN_TO 0 CONFIG.DOUT_WIDTH 4] [get_bd_cells txd_trim]

create_bd_port -dir I eth_rx_clk
create_bd_port -dir I eth_tx_clk
create_bd_port -dir I eth_rx_dv
create_bd_port -dir I -from 3 -to 0 eth_rxd
create_bd_port -dir O -from 3 -to 0 eth_txd
create_bd_port -dir O -from 0 -to 0 eth_tx_en
create_bd_port -dir O eth_phy_clk
connect_bd_net [get_bd_ports eth_rx_clk] [get_bd_pins ps7/ENET0_GMII_RX_CLK]
connect_bd_net [get_bd_ports eth_tx_clk] [get_bd_pins ps7/ENET0_GMII_TX_CLK]
connect_bd_net [get_bd_ports eth_rx_dv] [get_bd_pins ps7/ENET0_GMII_RX_DV]
connect_bd_net [get_bd_ports eth_rxd] [get_bd_pins rxd_pad/In0]
connect_bd_net [get_bd_pins zero4/dout] [get_bd_pins rxd_pad/In1]
connect_bd_net [get_bd_pins rxd_pad/dout] [get_bd_pins ps7/ENET0_GMII_RXD]
connect_bd_net [get_bd_pins ps7/ENET0_GMII_TXD] [get_bd_pins txd_trim/Din]
connect_bd_net [get_bd_pins zero1/dout] [get_bd_pins ps7/ENET0_GMII_RX_ER] [get_bd_pins ps7/ENET0_GMII_COL] [get_bd_pins ps7/ENET0_GMII_CRS]
connect_bd_net [get_bd_pins ps7/FCLK_CLK3] [get_bd_ports eth_phy_clk]
make_bd_intf_pins_external -name eth_mdio [get_bd_intf_pins ps7/MDIO_ETHERNET_0]

# ---------------------------------------------------------------- PL register space (GP0)
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi
# A register slice on the PS side: without it the crossbar's logic right behind M_AXI_GP0 was the
# critical path of the whole design (0.09 ns slack at 125 MHz).
set_property -dict [list CONFIG.NUM_SI 1 CONFIG.NUM_MI 4 CONFIG.S00_HAS_REGSLICE 4] [get_bd_cells axi]
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_bram_ctrl:4.1 bram_ctrl
set_property CONFIG.SINGLE_PORT_BRAM 1 [get_bd_cells bram_ctrl]
create_bd_cell -type module -reference ebaz_pl pl
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins axi/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins axi/M00_AXI] [get_bd_intf_pins bram_ctrl/S_AXI]
connect_bd_intf_net [get_bd_intf_pins axi/M01_AXI] [get_bd_intf_pins pl/s_axi]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] \
    [get_bd_pins ps7/M_AXI_GP0_ACLK] [get_bd_pins axi/ACLK] [get_bd_pins axi/S00_ACLK] \
    [get_bd_pins axi/M00_ACLK] [get_bd_pins axi/M01_ACLK] \
    [get_bd_pins bram_ctrl/s_axi_aclk] [get_bd_pins pl/s_axi_aclk]
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins rst/slowest_sync_clk]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst/ext_reset_in]
connect_bd_net [get_bd_pins rst/interconnect_aresetn] [get_bd_pins axi/ARESETN]
connect_bd_net [get_bd_pins rst/peripheral_aresetn] \
    [get_bd_pins axi/S00_ARESETN] [get_bd_pins axi/M00_ARESETN] [get_bd_pins axi/M01_ARESETN] \
    [get_bd_pins bram_ctrl/s_axi_aresetn] [get_bd_pins pl/s_axi_aresetn]
apply_bd_automation -rule xilinx.com:bd_rule:bram_cntlr \
    -config {BRAM "Auto"} [get_bd_intf_pins bram_ctrl/BRAM_PORTA]
assign_bd_address -offset 0x40000000 -range 0x2000 \
    -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs bram_ctrl/S_AXI/Mem0]
assign_bd_address -offset 0x43C00000 -range 0x10000 \
    -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs pl/s_axi/reg0]

# ---------------------------------------------------------------- UARTs (Linux ttyUL0/ttyUL1, interrupts 61/62)
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 irqs
set_property CONFIG.NUM_PORTS 2 [get_bd_cells irqs]
connect_bd_net [get_bd_pins irqs/dout] [get_bd_pins ps7/IRQ_F2P]
foreach {n mi base} {0 M02 0x42C00000 1 M03 0x42C10000} {
    create_bd_cell -type ip -vlnv xilinx.com:ip:axi_uartlite:2.0 uart$n
    set_property CONFIG.C_BAUDRATE 115200 [get_bd_cells uart$n]
    connect_bd_intf_net [get_bd_intf_pins axi/${mi}_AXI] [get_bd_intf_pins uart$n/S_AXI]
    connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins axi/${mi}_ACLK] [get_bd_pins uart$n/s_axi_aclk]
    connect_bd_net [get_bd_pins rst/peripheral_aresetn] [get_bd_pins axi/${mi}_ARESETN] [get_bd_pins uart$n/s_axi_aresetn]
    connect_bd_net [get_bd_pins uart$n/interrupt] [get_bd_pins irqs/In$n]
    connect_bd_net [get_bd_pins uart$n/tx] [get_bd_pins pl/uart${n}_tx]
    connect_bd_net [get_bd_pins pl/uart${n}_rx] [get_bd_pins uart$n/rx]
    assign_bd_address -offset $base -range 0x10000 \
        -target_address_space [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs uart$n/S_AXI/Reg]
}

# ---------------------------------------------------------------- I2C1 (PS controller, pins through the pl mux)
foreach {ps pl} {I2C1_SCL_O i2c_scl_o  I2C1_SCL_T i2c_scl_t  I2C1_SDA_O i2c_sda_o  I2C1_SDA_T i2c_sda_t} {
    connect_bd_net [get_bd_pins ps7/$ps] [get_bd_pins pl/$pl]
}
connect_bd_net [get_bd_pins pl/i2c_scl_i] [get_bd_pins ps7/I2C1_SCL_I]
connect_bd_net [get_bd_pins pl/i2c_sda_i] [get_bd_pins ps7/I2C1_SDA_I]

# ---------------------------------------------------------------- Ethernet tap (observes the MII nets)
connect_bd_net [get_bd_ports eth_rx_clk] [get_bd_pins pl/mii_rxc]
connect_bd_net [get_bd_ports eth_rx_dv] [get_bd_pins pl/eth_rx_dv]
connect_bd_net [get_bd_ports eth_rxd] [get_bd_pins pl/eth_rxd]
connect_bd_net [get_bd_ports eth_tx_clk] [get_bd_pins pl/mii_txc]
# The MAC's transmit stream goes through the pl block (network node merges its replies), then to the PHY.
connect_bd_net [get_bd_pins ps7/ENET0_GMII_TX_EN] [get_bd_pins pl/gem_tx_en]
connect_bd_net [get_bd_pins txd_trim/Dout] [get_bd_pins pl/gem_txd]
connect_bd_net [get_bd_pins pl/phy_tx_en] [get_bd_ports eth_tx_en]
connect_bd_net [get_bd_pins pl/phy_txd] [get_bd_ports eth_txd]

# ---------------------------------------------------------------- Header and LED pads: PS EMIO GPIO <-> pl router
create_bd_port -dir IO -from 43 -to 0 gpio_tri_io
connect_bd_net [get_bd_pins pl/pad] [get_bd_ports gpio_tri_io]
connect_bd_net [get_bd_pins ps7/GPIO_O] [get_bd_pins pl/gpio_o]
connect_bd_net [get_bd_pins ps7/GPIO_T] [get_bd_pins pl/gpio_t]
connect_bd_net [get_bd_pins pl/gpio_i] [get_bd_pins ps7/GPIO_I]

validate_bd_design
save_bd_design

set bd_file [get_files ${name}.bd]
set_property synth_checkpoint_mode None $bd_file
generate_target all $bd_file
add_files -norecurse [make_wrapper -files $bd_file -top]
# Adding RTL for the module reference earlier makes Vivado auto-pick it as top; override that.
set_property top ${name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

synth_design -top ${name}_wrapper -part $part

# Optional ILA: every net marked mark_debug in the RTL becomes a probe (one probe per signal group),
# sampled on the 125 MHz fabric clock, 4096 samples deep. Read it with tools\ila.ps1 over JTAG.
if {$with_ila} {
    set dbg [get_nets -hier -filter {MARK_DEBUG == 1}]
    set groups [dict create]
    foreach n $dbg { regsub {\[\d+\]$} $n {} b; dict lappend groups $b $n }
    set clk_net [get_nets -of_objects [get_pins -of_objects [lindex [get_cells -hier -filter {NAME =~ *node/st_reg*}] 0] -filter {REF_PIN_NAME == C}]]
    create_debug_core u_ila_0 ila
    set_property -dict [list C_DATA_DEPTH 4096 C_INPUT_PIPE_STAGES 1 C_TRIGIN_EN false C_TRIGOUT_EN false ALL_PROBE_SAME_MU true] [get_debug_cores u_ila_0]
    set_property port_width 1 [get_debug_ports u_ila_0/clk]
    connect_debug_port u_ila_0/clk $clk_net
    set i 0
    dict for {b ns} $groups {
        if {$i > 0} { create_debug_port u_ila_0 probe }
        set_property port_width [llength $ns] [get_debug_ports u_ila_0/probe$i]
        connect_debug_port u_ila_0/probe$i [lsort -dictionary $ns]
        puts "ILA probe$i = $b ([llength $ns] bits)"
        incr i
    }
    set_property C_CLK_INPUT_FREQ_HZ 125000000 [get_debug_cores dbg_hub]
    set_property C_ENABLE_CLK_DIVIDER false [get_debug_cores dbg_hub]
    set_property C_USER_SCAN_CHAIN 1 [get_debug_cores dbg_hub]
    connect_debug_port dbg_hub/clk $clk_net
}

opt_design
place_design
phys_opt_design
route_design
# Never ship a bitstream that misses timing.
file mkdir $out_dir
if {[get_property SLACK [get_timing_paths -max_paths 1 -setup]] < 0 || [get_property SLACK [get_timing_paths -max_paths 1 -hold]] < 0} {
    report_timing_summary -file [file join $out_dir ${name}_timing_FAILED.rpt]
    error "TIMING NOT MET - bitstream not written"
}

set_property BITSTREAM.CONFIG.UNUSEDPIN PULLNONE [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
file mkdir $out_dir
report_utilization -file [file join $out_dir ${name}_utilization.rpt]
report_timing_summary -file [file join $out_dir ${name}_timing.rpt]
report_io -file [file join $out_dir ${name}_io.rpt]
write_bitstream -force -bin_file [file join $out_dir ${name}.bit]
if {$with_ila} { write_debug_probes -force [file join $out_dir ${name}.ltx] }
puts "BUILD DONE: [file join $out_dir ${name}.bit]"
