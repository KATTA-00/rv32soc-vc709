# rv32soc: a 5-stage RV32IM core in Verilog, running rvOS

A classic in-order 5-stage RISC-V pipeline (RV32IM + Zicsr + Zifencei, M and U
modes, 4-entry PMP), a small SoC around it, and **rvOS**: a preemptive
multitasking kernel with user-mode isolation and a UART shell. Targets
simulation (Verilator / Icarus) and the Xilinx **VC707** and **VC709**
(Virtex-7) boards.

**Running on hardware.** This repository's design has been built with Vivado
2024.2 and run on a **VC709** board: timing met at 50 MHz with 6.0 ns of
slack, all 40 on-board serial checks passed, and the LEDs were checked
electrically over JTAG (see [FPGA: VC709](#fpga-vc709-built-and-run-on-hardware)).

**Run your own C programs on it.** rvOS can receive a program over the
UART and run it in user mode. On the machine the board is plugged into:

```
source env.sh
rvrun sdk/examples/hello.c world 42   # compile with GCC + newlib, upload, run, interact
rvterm                                # log into the board's shell
```

Guide: [`sdk/README.md`](sdk/README.md). The first commit of this repository
is the original project as received; the commits after it add the VC709 port,
the program loader, the SDK and host tools, and the hardware results.

```
make sim      # build the Verilator model
make fw       # build rvOS (clang/lld, no GNU RISC-V toolchain needed)
make run      # boot rvOS and type sim/demo.txt into its shell
make tests    # official riscv-tests + directed tests (run tools/fetch_third_party.sh first)
make check-os # boot rvOS 3 ways, check all output against Python references
make check    # both of the above
make stress   # rvOS with a timer interrupt every 973 cycles
make lint     # verilator --lint-only -Wall

formal/run_formal.sh               # riscv-formal: 53 checks, ~10 min on 4 cores
tests/run_random_vs_qemu.sh N LEN  # random programs, RTL vs qemu-riscv32
tests/run_coverage.sh              # RTL line coverage over all of the above
make board-sim                     # simulate vc707_top: MMCM, reset, 115200 baud, LEDs
make firmware-check                # static analysis, lib.c unit test, stack depth
make depth                         # structural critical-path estimate (Yosys)
```

Tool versions used: Verilator 5.020, Icarus Verilog 12.0, Yosys 0.33,
clang/lld 18.1.3, QEMU 8.2.2, Yices 2.6.5. Third-party sources are fetched at
pinned revisions by `tools/fetch_third_party.sh`.

## Layout

| Path | Contents |
|---|---|
| `rtl/rv_core.v` | Pipeline: IF/ID/EX/MEM/WB, forwarding, hazards, traps |
| `rtl/rv_decode.v` | Decoder; every unrecognised encoding is illegal |
| `rtl/rv_csr.v` | M-mode CSRs, trap entry/return, counters, interrupts, PMP config |
| `rtl/rv_pmp.v` | PMP checker (OFF/TOR/NA4/NAPOT), instantiated for fetch and data |
| `rtl/rv_div.v` | 32-cycle restoring divider |
| `rtl/soc_*.v`, `uart.v`, `clint.v` | RAM, UART, CLINT timer, SoC top and bus |
| `sim/tb_soc.v` | Testbench: UART decoder, scripted keyboard, riscv-tests `tohost`, coverage |
| `sw/` | rvOS: `kernel.c`, `user.c` (shell + programs), `trap.S`, `start.S`, `link.ld` |
| `tests/` | riscv-tests runner, directed tests (`custom/`), random-vs-QEMU generator (`random/`), UART unit test, OS checker, coverage |
| `formal/` | riscv-formal wrapper, PMA map, configs (standard and deep), results |
| `fpga/vc707/` | Board top level (MMCM, reset), XDC, Vivado batch script, board-level simulation (`sim/`, `sim/run_xsim.sh` for real UNISIM primitives) |
| `fpga/vc709/` | VC709 pins and Vivado script (same top level), JTAG-only `program.tcl`, boundary-scan LED check, `results/` from the hardware run |
| `sdk/` | Build your own C programs for rvOS: startup code, newlib glue, linker script, examples, guide |
| `host/` | `rvcc`, `rvrun`, `rvterm`: compile, upload and run programs, and the serial console |
| `tools/` | hex conversion, critical-path estimator, stack-depth analyser, third-party fetch, `board_test.py` (on-board serial test) |

## Core microarchitecture

```
        +------+    +------+    +------+    +-------+    +------+
 pc --> |  IF  | -> |  ID  | -> |  EX  | -> |  MEM  | -> |  WB  |
        +------+    +------+    +------+    +-------+    +------+
   BRAM addr = next PC   regfile     ALU, MUL,    load align,   regfile
   (sync read)           read +      DIV, branch, CSR, traps,   write
                         decode      dmem addr    commit point
                            ^          |  ^  ^         |           |
                            |          |  |  +-- MEM ->EX fwd      |
                            |          |  +---------- WB -> EX fwd |
                            +-- WB->ID write-through --------------+
```

* **Fetch.** Both memory ports are synchronous block RAM. The core drives the
  instruction RAM with the *next* PC, so the instruction for `pc_f` is
  available during IF; a stall simply re-reads the same address.
* **Data access.** Address is presented from EX, data returns in MEM. This
  keeps the standard 1-cycle load-use penalty.
* **Hazards.** Full forwarding (MEM->EX, WB->EX, WB->ID). Load-use: 1 stall.
* **Control flow.** Resolved in EX with static not-taken prediction; a taken
  branch or jump costs 2 cycles. No BTB.
* **M extension.** MUL/MULH/MULHSU/MULHU in one cycle (one 33x33 signed
  multiply, 4 DSP48E1 after synthesis). DIV/REM: radix-2 restoring divider,
  33 cycles in EX, with the ISA-defined divide-by-zero and overflow results.
* **Precise traps.** Exceptions travel with their instruction and are taken
  at MEM, the commit point. Interrupts are attached to the instruction in EX
  *before* it issues a memory request, so a store or an MMIO read with side
  effects (UART RX pop) is never half-done. An interrupt can cancel a divide
  in progress; it is re-executed after `mret`.
* **Serialising instructions.** CSR writes, `mret`, `fence.i` and traps flush
  younger stages and refetch. Privilege, `mstatus` and PMP changes therefore
  need no extra hazard logic. `fence` is a no-op (single in-order hart, no
  caches). `wfi` is a no-op (legal: `mstatus.TW` = 0).

### Privileged architecture implemented

* Modes M and U. `misa` = `0x40101100` (RV32 I M U).
* CSRs: `mstatus` (MIE, MPIE, MPP, MPRV), `mstatush`, `misa`, `mie`, `mip`,
  `mtvec` (direct mode), `mscratch`, `mepc`, `mcause`, `mtval`, `mcounteren`,
  `mcycle[h]`, `minstret[h]`, `cycle/time/instret[h]` (gated by `mcounteren`),
  hpm counters/events and `mcountinhibit` as read-only zero (U-mode reads
  of `hpmcounterN[h]` trap, since `mcounteren.HPMn` are read-only zero), ID CSRs,
  `pmpcfg0..3`, `pmpaddr0..15` (entries 0..3 implemented).
* Exceptions: instruction misaligned/access fault, illegal instruction,
  breakpoint, load/store misaligned and access fault, ecall from U and M.
* Interrupts: machine software (CLINT `msip`), timer (CLINT), external
  (UART RX, wired straight to `mip.MEIP`; there is no PLIC).

## SoC memory map

| Address | Device |
|---|---|
| `0x0000_0000` | RAM, 128 KiB (dual-port block RAM, holds code and data) |
| `0x0200_0000` | CLINT: `msip` +0x0, `mtimecmp` +0x4000, `mtime` +0xBFF8 |
| `0x1000_0000` | UART: TXDATA +0x0, RXDATA +0x4, STATUS +0x8, CTRL +0xC; 16-byte FIFOs |
| `0x1000_1000` | GPIO: 8 LEDs |
| `0x1000_2000` | SYSCON: a write ends the simulation with that exit code |

Accesses to unmapped addresses raise access faults.

## rvOS

* The kernel runs in M-mode with interrupts off and is never re-entered: one
  kernel stack, no locks. `mscratch` points at the running task's register
  frame; `trap.S` saves all 31 registers there.
* Up to 8 tasks, each in U-mode with its own 4 KiB region (stack and
  arguments). PMP layout per task:
  * entry 0, TOR `[0, __uro_end)`: R+X. Shared code and read-only data.
  * entry 1, NAPOT, the task's 4 KiB region: R+W, **not** X.
  * Everything else (kernel data, other tasks, MMIO) faults in U-mode, and
    the kernel kills the task. The linker script fails the build if user code
    defines writable globals.
* Round-robin scheduling, preempted by the CLINT timer at 100 Hz. A task
  woken by keyboard input runs next, ahead of round-robin order: with two
  CPU-bound tasks running, keystroke-to-echo latency is 4,545 cycles
  (91 us at 50 MHz) versus ~490k cycles (one tick) without this.
* The kernel has no initialised writable data (`link.ld` asserts it), so a
  reset that does not reload RAM (CPU_RESET on the board) reboots cleanly.
* Syscalls (`ecall`, number in `a7`): exit, write, getc (blocking), sleep,
  yield, getpid, uptime, spawn, wait, kill, ps, halt, load. The kernel validates
  every user pointer against the same layout the PMP enforces.
* Shell builtins: `help ps kill uptime sleep echo halt load run`. Programs:
  `hello counter spin primes sort bench`, plus `fault`, `peek` and `illegal`,
  which deliberately violate isolation to show the kernel catching them.
  Append `&` to run any program in the background. Ctrl-C kills the
  program the shell is waiting for.
* **Program slot.** `load <name>` receives a program from the host (length,
  CRC-32, then the image) into 64 KiB at `0x10000`; `run [args]` starts it in
  U-mode. PMP entry 2 (NAPOT, R+W+X) opens the slot only while that program
  runs: `pmpcfg0` is rewritten on every context switch. The host side is
  `host/rvtool.py`; programs are built with `sdk/` (see `sdk/README.md`).

## Verification

Everything below was run in this repository's environment. Each method
covers a different failure class; the last column says what it does not prove.

| Method | Result | Does not prove |
|---|---|---|
| **Formal: riscv-formal** (`formal/`), Yices 2.6.5, BMC | 53/53 checks pass (`formal/results.txt` records the final rerun): every RV32IM instruction (`insn_*`), register-file consistency (`reg`), PC continuity (`pc_fwd`, `pc_bwd`), `causal`, `unique`, `ill`, `liveness` (next instruction always retires within 50 cycles) | Unbounded correctness (depth 20 cycles, 46 for DIV/REM); M-extension arithmetic (ALTOPS stand-ins, see below); U-mode, PMP and interrupt behaviour (solver kept in M-mode, see `formal/wrapper.sv`) |
| Formal, deep profile (`checks_deep.cfg`, depth 30/56) | 52/53 pass. The `reg` check at depth 30 gave no result: the solver ran for about 2 hours until the environment's job time limit stopped it. Its depth-20 version passes in the standard profile | |
| **ISA tests**: riscv-tests rv32ui/um/mi | 64/66 pass; `ma_data` and `breakpoint` need hardware misaligned access and Sdtrig, which this core deliberately lacks | Corner cases the suite does not contain |
| **Directed tests** (`tests/custom/`, 6) | All pass: fetch faults, 24 illegal encodings, CSR read/write/WARL, PMP matrix (NA4/TOR/NAPOT, priority, MPRV), CLINT interrupts and priority, U-mode counter gating | |
| **Random differential vs QEMU** (`tests/run_random_vs_qemu.sh`) | 3,920 programs, ~2.88M instructions (459k M-ext, 271k loads, 217k stores, 351k branches/jumps) plus an exhaustive 800-op M-extension corner sweep: final registers and memory identical to qemu-riscv32 | Privileged behaviour (programs run in M-mode, no traps) |
| **OS checks** (`tests/check_os.sh`, 27) | All pass: demo, interrupt stress (~18k interrupts, results bit-exact vs Python), soft reset, keystroke latency | |
| **UART unit test** (`tests/uart_tb.v`, 43 checks) | Pass: TX framing and FIFO, RX glitch, framing error, overrun, pop/push on the same edge | |
| **Code coverage** (`tests/run_coverage.sh`) | RTL line coverage 481/482 (core, decoder, divider, CSRs and PMP: 100%). The one remaining line, the RAM's `MEMFILE` load, runs in the board-level simulation, which is not instrumented | That each line computed the right value (coverage only shows it ran) |
| **Second simulator** | Icarus: 72/72 tests give the same result and the same cycle count as Verilator; rvOS boots | |
| **Board-level simulation** (`make board-sim`) | `vc707_top` with behavioural MMCM/IBUFDS/BUFG: 50 MHz from 200 MHz, reset released after lock, PC-side UART at exactly 115200 baud both ways, LEDs count seconds, CPU_RESET reboots | Real Xilinx primitives, I/O timing, the board itself |
| **Firmware** (`make firmware-check`) | clang static analyzer: 0 warnings; `vformat` vs glibc `snprintf`: 200,000 random cases identical; worst-case stack: kernel 384/4096 B, user task 1376/4016 B, no recursion | Dynamic memory errors outside the analysed paths |
| Lint / synthesis | `verilator -Wall` clean; Yosys `synth_xilinx` with `check -assert`: no latches or loops | Vivado's result |
| **Board-level simulation, real primitives** (`fpga/vc707/sim/run_xsim.sh`, Vivado xsim with `unisims_ver`) | 8/8: 20 ns core clock from the real MMCME2_BASE, reset after lock, LEDs count seconds, CPU_RESET reboots rvOS, no UART framing errors (`fpga/vc709/results/xsim_unisim_board_sim.log`) | I/O timing, the board itself |
| **Loader checks** (`tests/check_loader.sh`, 18) | All pass: upload accepted; corrupted image and malformed header rejected; arguments passed; `.data`/`.bss` reset on every run; PMP still kills stores to kernel memory and UART MMIO from a loaded program; Ctrl-C; background run; second load or run refused while it runs | The binary upload mode (exercised on hardware by `rvrun`) |
| **On hardware, VC709** (`tools/board_test.py`) | 40/40 serial checks (the full shell command set, bench, preemption, isolation faults, 100 Hz tick against the host clock); LEDs read through JTAG boundary scan follow `uptime`; user programs compiled with GCC + newlib run with interactive input | Other boards; long-term soak |

**Negative controls.** Every new check was shown to fail on a deliberately
broken design before its pass was trusted: a REM sign bug and a forwarding
priority bug (caught by random-vs-QEMU), a broken PMP NA4 match, an ignored
CLINT `msip`, `sret` decoded as legal (each caught by its directed test), the
pre-review UART overrun logic (caught by the UART unit test), and uppercase
hex in `vformat` (caught by the host test).

**Formal setup notes.** `RISCV_FORMAL_ALTOPS` replaces MUL/DIV/REM results by
`(rs1 ± rs2) ^ constant` in both the core and the spec, which proves operand
routing, forwarding, stalls (the divider keeps its real 33-cycle timing) and
write-back without bit-blasting the arithmetic. The arithmetic itself is
covered by the random and corner-sweep comparisons against QEMU. The RVFI
port (`ifdef RISCV_FORMAL` in `rv_core.v`) is not present in normal builds.

**Problems found by this verification and fixed:** the four review findings
(map-file path, `next_pid` across soft reset, U-mode `hpmcounter` access, and
keyboard wake-up order) and the UART overrun edge case; plus defects in my own
verification scaffolding, each caught before it could hide a bug: RVFI
reported no operands for EX-stage traps, the MULHSU ALTOPS constant used the
wrong operator, the QEMU harness could compare against a stale signature, the
UART race test missed its target cycle by one, and the MMCM stand-in ran at
twice the intended frequency.

The riscv-tests run uses clang instead of GNU as. Two adaptations, both in
`tests/run_riscv_tests.sh` and neither editing upstream files: the env's
`.weak mtvec_handler` is moved to a separate object (LLVM rejects weak then
global), and `tcontrol` is replaced by its CSR number in `breakpoint`.

### Timing estimate (not a timing analysis)

`make depth` walks the Yosys-mapped netlist bit by bit. The worst
register-to-register path is the classic one: WB destination register ->
forwarding compare -> EX operand -> 32-bit compare and target add (8 CARRY4)
-> taken-branch redirect -> next-PC mux -> instruction-RAM address. That is 15
LUT levels plus a 32-bit carry chain, about 14 ns with the assumed per-element
delays in `tools/logic_depth.py` (roughly 6 ns of slack at 50 MHz). Only
Vivado place-and-route can confirm this.

### Measured performance (simulation, `bench` program)

| Kernel | Cycles | Instructions | CPI |
|---|---|---|---|
| `primes 2000` | 572,713 | 97,325 | 5.88 |
| `sort` (256 words) | 168,261 | 112,860 | 1.49 |

`primes` is divider-bound: 13,398 REMs at 33 stall cycles each are 77% of
its cycles; without them its CPI would be 1.34. `sort` pays load-use stalls
and taken-branch penalties. Both windows include a `printf` syscall.

## FPGA: VC707

```
make fw
cd fpga/vc707 && vivado -mode batch -source build.tcl
```

If clang is not installed on the Vivado machine, skip `make fw`: the script
falls back to `sw/prebuilt/kernel.hex` (identical to the image tested here).
Then program `out/rv32soc_vc707.bit` over JTAG and open the CP2103 USB-UART
at **115200 8N1**. The LEDs count seconds since boot. CPU_RESET reboots
rvOS (RAM is not reloaded; the kernel is written so that this is safe).
The shell's `halt` writes SYSCON, which only ends simulations; on the board
the system simply stops until CPU_RESET.

* Clock: 200 MHz LVDS -> MMCME2_BASE (VCO 1000 MHz) -> 50 MHz core clock.
* Pins and I/O standards come from Xilinx's board file
  (XilinxBoardStore `boards/Xilinx/vc707/1.4/part0_pins.xml`, commit `9c23992`).
* Yosys estimate for `vc707_top`: ~3.9k LUTs, ~1.4k FFs, 4 DSP48E1,
  32 RAMB36E1, 1 MMCM. Vivado's numbers will differ.

Vivado 2024.2 implements this flow for the VC707's xc7vx485t with WNS
+5.67 ns and no DRC errors, but it has not been run on a VC707 board; the
same top level runs on a VC709 (below). `read_mem` is how `build.tcl` hands
the firmware image to `$readmemh` (Vivado 2024.2 picks it up: on the VC709
build, the BRAM INIT contents decoded from the routed design match the
image bit for bit).

## FPGA: VC709 (built and run on hardware)

```
cd fpga/vc709
vivado -mode batch -source build.tcl     # -> out/rv32soc_vc709.bit (~15 min)
vivado -mode batch -source program.tcl   # JTAG only; never writes the flash
```

The VC709 port reuses `fpga/vc707/vc707_top.v` and the RTL unchanged. Only
the part (`xc7vx690tffg1761-2`) and the 200 MHz clock pins differ
(`H19`/`G18`, DIFF_SSTL15); reset, UART and LED pins are the same as on the
VC707. A prebuilt bitstream is attached to the GitHub release.

| Result (Vivado 2024.2) | |
|---|---|
| Setup WNS / TNS | **+6.003 ns** / 0 (50 MHz core clock, 20 ns period) |
| Hold WHS | +0.071 ns |
| Utilization | 3,428 LUTs (0.8%), 1,346 FFs, 32 RAMB36, 4 DSP48E1, 1 MMCM |
| DRC | no errors. Warnings: DSP48 pipelining hints, CFGBVS not set, and REQP-1839 (BRAM address pins reachable from the reset synchronizer, whose flops use an asynchronous reset) |
| Serial test | 40/40 at 115200 8N1 on the CP2103 USB-UART |
| LEDs | read through JTAG boundary scan: seconds since boot, matching `uptime` |

Reports and the full serial transcript are in `fpga/vc709/results/`.
`led_check.py` reads the LED pads non-intrusively with the boundary-scan
SAMPLE instruction, so no one has to look at the board.

## Known limitations and deviations

* PMP lock bit `L` is not implemented (reads 0), so PMP never restricts M-mode.
  The privileged spec expects `L` to be implementable; treat this as a deviation.
* `mtvec` supports direct mode only (vectored mode is WARL-legal to omit).
* No C extension, no misaligned-access hardware, no debug module or triggers,
  no caches, no PLIC, single hart.
* rvOS: fixed 8 tasks of 4 KiB, no filesystem, polled UART transmit, kernel
  code and read-only data are readable (not writable) by user tasks.

## Directions to extend

* Branch prediction (BTB + 2-bit counters) to recover the 2-cycle taken-branch penalty.
* Early-terminating or radix-4 divider: the largest single CPI cost measured.
* S-mode + Sv32 MMU + A extension: the path toward booting Linux.
