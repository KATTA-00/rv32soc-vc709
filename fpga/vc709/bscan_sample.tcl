# Non-intrusive pin sampling over JTAG: IEEE 1149.1 SAMPLE/PRELOAD captures
# every I/O's boundary-scan cells while the configured design keeps running.
# Only SAMPLE (000001) and BYPASS (111111) are loaded (opcodes from the
# xc7vx690t_ffg1761 BSDL); EXTEST is never used, so no pin is ever driven.
# Usage: xsdb bscan_sample.tcl <count> <interval_ms>
# Prints one line per sample: "SAMPLE <epoch_ms> <ir_capture> <3389 bits, cell 0 first>"
set count    [expr {[llength $argv] > 0 ? [lindex $argv 0] : 1}]
set interval [expr {[llength $argv] > 1 ? [lindex $argv 1] : 500}]
set BSR_LEN 3389
connect
jtag targets -set -filter {name =~ "xc7vx690t*"}
puts "TARGET [jtag targets -filter {name =~ "xc7vx690t*"}]"
set seq [jtag sequence]
for {set i 0} {$i < $count} {incr i} {
    $seq clear
    $seq irshift -state IDLE -capture -integer 6 1       ;# SAMPLE/PRELOAD
    $seq drshift -state IDLE -capture -tdi 0 $BSR_LEN    ;# capture + shift out the boundary register
    $seq irshift -state IDLE -integer 6 63               ;# back to BYPASS
    set t [clock milliseconds]
    set r [$seq run -bits]
    puts "SAMPLE $t [lindex $r 0] [lindex $r 1]"
    after $interval
}
$seq delete
disconnect
