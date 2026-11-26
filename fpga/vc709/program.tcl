# Program the VC709 FPGA over JTAG (volatile configuration only; does not
# touch the configuration flash). Usage, from this directory:
#   vivado -mode batch -nojournal -source program.tcl [-tclargs <bitfile>]
set here [file normalize [file dirname [info script]]]
set bit  [expr {[llength $argv] ? [file normalize [lindex $argv 0]] : "$here/out/rv32soc_vc709.bit"}]
if {![file exists $bit]} { error "bitstream not found: $bit" }

open_hw_manager
connect_hw_server -url localhost:3121
open_hw_target
set dev [lindex [get_hw_devices xc7vx690t_*] 0]
if {$dev eq ""} { error "no xc7vx690t on the JTAG chain: [get_hw_devices]" }
current_hw_device $dev
puts "Programming $dev ([get_property PART $dev]) with $bit"
set_property PROGRAM.FILE $bit $dev
set_property PROBES.FILE {} $dev
program_hw_devices $dev
refresh_hw_device -update_hw_probes false $dev
set done [get_property REGISTER.CONFIG_STATUS.BIT14_DONE_PIN $dev]
puts "DONE pin after programming: $done"
close_hw_target
disconnect_hw_server
close_hw_manager
if {$done != 1} { error "DONE did not go high" }
