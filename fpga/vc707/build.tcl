# Non-project Vivado flow for the VC707.
# Usage (from this directory, after `make fw` at the repo root):
#   vivado -mode batch -source build.tcl
set here [file normalize [file dirname [info script]]]
set root [file normalize $here/../..]
set part xc7vx485tffg1761-2
file mkdir $here/out
cd $here/out

# RAM initial contents: the rvOS image, as a .mem file next to the run.
# Uses a fresh `make fw` build if present, else the prebuilt image.
set fw $root/sw/build/kernel.hex
if {![file exists $fw]} { set fw $root/sw/prebuilt/kernel.hex }
puts "Firmware image: $fw"
file copy -force $fw $here/out/firmware.mem
read_mem $here/out/firmware.mem

read_verilog [glob $root/rtl/*.v] $here/vc707_top.v
read_xdc $here/vc707.xdc

synth_design -top vc707_top -part $part -include_dirs $root/rtl
opt_design
place_design
phys_opt_design
route_design

report_utilization    -file utilization.rpt
report_timing_summary -file timing.rpt
report_drc            -file drc.rpt
write_bitstream -force rv32soc_vc707.bit
