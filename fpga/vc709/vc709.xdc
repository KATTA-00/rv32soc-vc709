# VC709 (xc7vx690tffg1761-2). Pin locations and I/O standards taken from the
# Xilinx board file shipped with Vivado 2024.2:
#   data/xhub/boards/XilinxBoardStore/boards/Xilinx/vc709/1.8/part0_pins.xml
# Same top level as the VC707 (fpga/vc707/vc707_top.v). Only the 200 MHz
# system clock differs: pins H19/G18 in a 1.5 V bank, DIFF_SSTL15 per the
# board file. Reset, UART and LED pins are identical to the VC707.

# 200 MHz system clock (differential)
set_property -dict {PACKAGE_PIN H19 IOSTANDARD DIFF_SSTL15} [get_ports sysclk_p]
set_property -dict {PACKAGE_PIN G18 IOSTANDARD DIFF_SSTL15} [get_ports sysclk_n]
create_clock -name sysclk -period 5.000 [get_ports sysclk_p]

# CPU_RESET push button (active high)
set_property -dict {PACKAGE_PIN AV40 IOSTANDARD LVCMOS18} [get_ports cpu_reset]

# USB-UART (CP2103): rs232_uart_rxd is the FPGA input, rs232_uart_txd the output
set_property -dict {PACKAGE_PIN AU33 IOSTANDARD LVCMOS18} [get_ports uart_rxd]
set_property -dict {PACKAGE_PIN AU36 IOSTANDARD LVCMOS18} [get_ports uart_txd]

# User LEDs
set_property -dict {PACKAGE_PIN AM39 IOSTANDARD LVCMOS18} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN AN39 IOSTANDARD LVCMOS18} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN AR37 IOSTANDARD LVCMOS18} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN AT37 IOSTANDARD LVCMOS18} [get_ports {led[3]}]
set_property -dict {PACKAGE_PIN AR35 IOSTANDARD LVCMOS18} [get_ports {led[4]}]
set_property -dict {PACKAGE_PIN AP41 IOSTANDARD LVCMOS18} [get_ports {led[5]}]
set_property -dict {PACKAGE_PIN AP42 IOSTANDARD LVCMOS18} [get_ports {led[6]}]
set_property -dict {PACKAGE_PIN AU39 IOSTANDARD LVCMOS18} [get_ports {led[7]}]

# Asynchronous I/O: button and UART RX are synchronised in logic; LEDs and
# UART TX are slow outputs. None of these need I/O timing.
set_false_path -from [get_ports {cpu_reset uart_rxd}]
set_false_path -to   [get_ports {uart_txd led[*]}]
