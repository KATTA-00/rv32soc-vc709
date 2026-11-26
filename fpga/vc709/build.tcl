# Non-project Vivado flow for the VC709. Same flow as fpga/vc707/build.tcl;
# reuses the board-agnostic top level fpga/vc707/vc707_top.v unchanged.
# Usage (from this directory):
#   vivado -mode batch -source build.tcl
set here [file normalize [file dirname [info script]]]
set root [file normalize $here/../..]
set part xc7vx690tffg1761-2
file mkdir $here/out
cd $here/out

# RAM initial contents: the rvOS image, as a .mem file next to the run.
# Uses a fresh `make fw` build if present, else the prebuilt image.
set fw $root/sw/build/kernel.hex
if {![file exists $fw]} { set fw $root/sw/prebuilt/kernel.hex }
puts "Firmware image: $fw"
file copy -force $fw $here/out/firmware.mem
read_mem $here/out/firmware.mem

read_verilog [glob $root/rtl/*.v] $root/fpga/vc707/vc707_top.v
read_xdc $here/vc709.xdc

synth_design -top vc707_top -part $part -include_dirs $root/rtl
write_checkpoint -force post_synth.dcp
opt_design
place_design
phys_opt_design
route_design
write_checkpoint -force post_route.dcp

report_utilization    -file utilization.rpt
report_timing_summary -file timing.rpt
report_timing -max_paths 10 -nworst 1 -delay_type max -file timing_setup_top10.rpt
report_drc            -file drc.rpt
write_bitstream -force rv32soc_vc709.bit
