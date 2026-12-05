# EBAZ4203 board constraints (XC7Z010-1CLG400)
#
# Verified on this board:  W13/W14 LEDs, DATA3 pins 19 (V20) and 20 (U19).
# Everything else comes from the EBAZ4205 reference design/wiki and is a CANDIDATE
# until proven on hardware: header pins, and the IP101 Ethernet PHY wiring.
#   https://github.com/xjtuecho/EBAZ4205/wiki/Data-Connectors
#   https://github.com/KeitetsuWorks/EBAZ4205 (ebaz4205.xdc, MIT)

# ---- Ethernet PHY (IP101, MII, 100 Mbit) wired to PL; PS GEM0 reaches it via EMIO ----
set_property -dict {PACKAGE_PIN U18 IOSTANDARD LVCMOS33} [get_ports eth_phy_clk]   ;# 25 MHz from PS FCLK3 (crystal-less boards)
set_property -dict {PACKAGE_PIN U14 IOSTANDARD LVCMOS33} [get_ports eth_rx_clk]
set_property -dict {PACKAGE_PIN U15 IOSTANDARD LVCMOS33} [get_ports eth_tx_clk]
set_property -dict {PACKAGE_PIN W16 IOSTANDARD LVCMOS33} [get_ports eth_rx_dv]
set_property -dict {PACKAGE_PIN Y16 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[0]}]
set_property -dict {PACKAGE_PIN V16 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[1]}]
set_property -dict {PACKAGE_PIN V17 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[2]}]
set_property -dict {PACKAGE_PIN Y17 IOSTANDARD LVCMOS33} [get_ports {eth_rxd[3]}]
set_property -dict {PACKAGE_PIN W19 IOSTANDARD LVCMOS33} [get_ports {eth_tx_en[0]}]
set_property -dict {PACKAGE_PIN W18 IOSTANDARD LVCMOS33} [get_ports {eth_txd[0]}]
set_property -dict {PACKAGE_PIN Y18 IOSTANDARD LVCMOS33} [get_ports {eth_txd[1]}]
set_property -dict {PACKAGE_PIN V18 IOSTANDARD LVCMOS33} [get_ports {eth_txd[2]}]
set_property -dict {PACKAGE_PIN Y19 IOSTANDARD LVCMOS33} [get_ports {eth_txd[3]}]
set_property -dict {PACKAGE_PIN W15 IOSTANDARD LVCMOS33} [get_ports eth_mdio_mdc]
set_property -dict {PACKAGE_PIN Y14 IOSTANDARD LVCMOS33} [get_ports eth_mdio_mdio_io]

# MII clocks are 25 MHz at 100 Mbit.
create_clock -name eth_rx_clk -period 40.000 [get_ports eth_rx_clk]
create_clock -name eth_tx_clk -period 40.000 [get_ports eth_tx_clk]

# ---- EMIO GPIO (PS GPIO numbers 54..97) ----
# Index 0-13 DATA1, 14-27 DATA2, 28-41 DATA3 (connector pins 5-9,11,13-20), 42 green LED, 43 red LED.
# LEDs are active low.
set_property -dict {PACKAGE_PIN A20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[0]}]
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[1]}]
set_property -dict {PACKAGE_PIN B19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[2]}]
set_property -dict {PACKAGE_PIN B20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[3]}]
set_property -dict {PACKAGE_PIN C20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[4]}]
set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[5]}]
set_property -dict {PACKAGE_PIN D20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[6]}]
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[7]}]
set_property -dict {PACKAGE_PIN H18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[8]}]
set_property -dict {PACKAGE_PIN D19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[9]}]
set_property -dict {PACKAGE_PIN F20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[10]}]
set_property -dict {PACKAGE_PIN E19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[11]}]
set_property -dict {PACKAGE_PIN F19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[12]}]
set_property -dict {PACKAGE_PIN K17 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[13]}]
set_property -dict {PACKAGE_PIN G20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[14]}]
set_property -dict {PACKAGE_PIN J18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[15]}]
set_property -dict {PACKAGE_PIN G19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[16]}]
set_property -dict {PACKAGE_PIN H20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[17]}]
set_property -dict {PACKAGE_PIN J19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[18]}]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[19]}]
set_property -dict {PACKAGE_PIN K19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[20]}]
set_property -dict {PACKAGE_PIN J20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[21]}]
set_property -dict {PACKAGE_PIN L16 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[22]}]
set_property -dict {PACKAGE_PIN L19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[23]}]
set_property -dict {PACKAGE_PIN M18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[24]}]
set_property -dict {PACKAGE_PIN L20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[25]}]
set_property -dict {PACKAGE_PIN M20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[26]}]
set_property -dict {PACKAGE_PIN L17 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[27]}]
set_property -dict {PACKAGE_PIN M19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[28]}]
set_property -dict {PACKAGE_PIN N20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[29]}]
set_property -dict {PACKAGE_PIN P18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[30]}]
set_property -dict {PACKAGE_PIN M17 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[31]}]
set_property -dict {PACKAGE_PIN N17 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[32]}]
set_property -dict {PACKAGE_PIN P20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[33]}]
set_property -dict {PACKAGE_PIN R18 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[34]}]
set_property -dict {PACKAGE_PIN R19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[35]}]
set_property -dict {PACKAGE_PIN P19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[36]}]
set_property -dict {PACKAGE_PIN T20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[37]}]
set_property -dict {PACKAGE_PIN U20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[38]}]
set_property -dict {PACKAGE_PIN T19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[39]}]
set_property -dict {PACKAGE_PIN V20 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[40]}]
set_property -dict {PACKAGE_PIN U19 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[41]}]
set_property -dict {PACKAGE_PIN W13 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[42]}]
set_property -dict {PACKAGE_PIN W14 IOSTANDARD LVCMOS33} [get_ports {gpio_tri_io[43]}]

# U15 is the N half of a clock-capable pair, so a BUFG cannot be driven from it. The TX clock only
# feeds the PS GEM at 25 MHz, so route it through fabric instead of a global buffer.
set_property CLOCK_BUFFER_TYPE NONE [get_ports eth_tx_clk]

# ---- Peripheral pads: idle-high pull-ups on UART RX and I2C (use external resistors for fast or long I2C) ----
set_property PULLTYPE PULLUP [get_ports {gpio_tri_io[36]}]
set_property PULLTYPE PULLUP [get_ports {gpio_tri_io[37]}]
set_property PULLTYPE PULLUP [get_ports {gpio_tri_io[39]}]
set_property PULLTYPE PULLUP [get_ports {gpio_tri_io[41]}]

# The Ethernet tap samples the MII wires asynchronously through two-flop synchronisers.
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *mii_meta_reg*/D}]

# The fabric clock and the two MII clocks are unrelated; every crossing between them goes through
# synchronisers or toggle handshakes (ebaz_nettap.v, ebaz_netnode.v).
set_clock_groups -asynchronous -group [get_clocks clk_fpga_0] -group [get_clocks eth_rx_clk] -group [get_clocks eth_tx_clk]
