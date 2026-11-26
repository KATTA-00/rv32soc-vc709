#!/usr/bin/env bash
# Board-level simulation of vc707_top in Vivado xsim, using the real UNISIM
# primitives (IBUFDS, MMCME2_BASE, BUFG) from unisims_ver + glbl.v instead of
# the behavioural stand-ins in xilinx_stubs.v. Same testbench as `make
# board-sim` (tb_vc707.v). Models ~1.1 s of board time.
# Usage: fpga/vc707/sim/run_xsim.sh     (needs Vivado's xvlog/xelab/xsim on PATH)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
RUN=$HERE/xsim
mkdir -p "$RUN"
cd "$RUN"

FW=$ROOT/sw/build/kernel.hex
[[ -f $FW ]] || FW=$ROOT/sw/prebuilt/kernel.hex
echo "Firmware image: $FW"
cp "$FW" firmware.mem                     # MEMFILE("firmware.mem") is relative to the run dir

RTL="rv_core.v rv_decode.v rv_div.v rv_csr.v rv_pmp.v soc_ram.v uart.v clint.v soc_top.v"
SRCS=()
for f in $RTL; do SRCS+=("$ROOT/rtl/$f"); done

# -d SIM: as in `make board-sim`; soc_ram zero-fills (like a configured BRAM)
# and then loads MEMFILE.
xvlog -d SIM -i "$ROOT/rtl" "${SRCS[@]}" "$HERE/../vc707_top.v" "$HERE/tb_vc707.v" \
      "$XILINX_VIVADO/data/verilog/src/glbl.v" > xvlog.out 2>&1 || { cat xvlog.out; exit 1; }
xelab -L unisims_ver -timescale 1ns/1ps -O3 tb_vc707 glbl -s tb_vc707_sim \
      > xelab.out 2>&1 || { cat xelab.out; exit 1; }
xsim tb_vc707_sim -R -log run.log
grep -q '^\[tb\] PASS' run.log
