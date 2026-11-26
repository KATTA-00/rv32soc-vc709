# Top-level build: firmware, simulation, tests.
RTL := rtl/rv_core.v rtl/rv_decode.v rtl/rv_div.v rtl/rv_csr.v rtl/rv_pmp.v \
       rtl/soc_ram.v rtl/uart.v rtl/clint.v rtl/soc_top.v

VFLAGS := --binary --timing -DSIM -Irtl --top-module tb_soc -Wno-fatal -Wall \
          -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY -Wno-UNUSEDPARAM \
          --timescale 1ns/1ps -Wno-BLKSEQ -O3 --x-assign fast --x-initial fast -j 4

.PHONY: all sim fw run lint tests check check-os stress clean iverilog

all: sim fw

sim: build/sim/Vtb_soc

build/sim/Vtb_soc: $(RTL) sim/tb_soc.v
	mkdir -p build/sim
	verilator $(VFLAGS) --Mdir build/sim $(RTL) sim/tb_soc.v -o Vtb_soc >build/sim/verilator.log 2>&1 \
	  || (cat build/sim/verilator.log; false)
	@grep -E "%Warning|%Error" build/sim/verilator.log || true

fw:
	$(MAKE) -C sw

# Boot the OS and drive the shell with sim/demo.txt
run: sim fw
	build/sim/Vtb_soc +hex=sw/build/kernel.hex +uart_in=sim/demo.txt +max_cycles=400000000

lint:
	verilator --lint-only -Wall -Irtl -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-PINCONNECTEMPTY --top-module soc_top $(RTL)

tests: sim
	tests/run_riscv_tests.sh

iverilog:
	mkdir -p build/iv
	iverilog -g2012 -DSIM -Irtl -o build/iv/tb.vvp $(RTL) sim/tb_soc.v

clean:
	rm -rf build
	$(MAKE) -C sw clean

# Interrupt stress: timer every 973 cycles, so traps land at every pipeline
# position (mid-divide, load-use stall, branch shadow, CSR flush).
stress: sim
	$(MAKE) -C sw B=build-stress EXTRA=-DCLOCK_HZ=97300
	build/sim/Vtb_soc +hex=sw/build-stress/kernel.hex +uart_in=sim/stress.txt +max_cycles=200000000

# Everything: ISA tests plus automatic OS checks against Python references.
check-os: sim fw
	tests/check_os.sh

check: tests check-os

# Board-level simulation of fpga/vc707/vc707_top.v (behavioural MMCM/IBUFDS/BUFG
# stand-ins), PC-side UART at exactly 115200 baud, CPU_RESET, LEDs. ~3 min.
board-sim: fw
	cp sw/build/kernel.hex fpga/vc707/sim/firmware.mem
	cd fpga/vc707/sim && verilator --binary --timing -DSIM -I../../../rtl --top-module tb_vc707 \
	  -Wno-fatal -Wno-lint -Wno-style -O3 -j 4 --Mdir obj xilinx_stubs.v ../vc707_top.v \
	  $(addprefix ../../../,$(RTL)) tb_vc707.v -o Vtb_vc707 > build.log 2>&1
	cd fpga/vc707/sim && obj/Vtb_vc707 | tee run.log | grep -E "^\[tb\]|\[mmcm\]"

# Structural critical-path estimate from the Yosys netlist (not a timing analysis).
depth:
	mkdir -p build/yosys && cd build/yosys && ln -sfn ../../rtl rtl && \
	  yosys -q -p "read_verilog -Irtl $(addprefix ,$(RTL)); synth_xilinx -family xc7 -top soc_top -flatten; write_json soc_top.json" && \
	  python3 ../../tools/logic_depth.py soc_top.json soc_top

# Firmware: static analyzer, host unit test of lib.c, worst-case stack depth.
firmware-check: fw
	tests/firmware_check.sh
