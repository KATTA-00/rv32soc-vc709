#!/usr/bin/env bash
# RTL line/branch coverage over every regression: riscv-tests, directed
# tests, OS demo/stress/reset runs, random programs and the M-ext corner sweep.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
COV=$ROOT/build/cov; mkdir -p "$COV/runs"
SIM=$COV/obj/Vtb_cov
RTL="rv_core.v rv_decode.v rv_div.v rv_csr.v rv_pmp.v soc_ram.v uart.v clint.v soc_top.v"
if [[ ! -x $SIM || -n "$(find "$ROOT/rtl" "$ROOT/sim/tb_soc.v" -newer "$SIM")" || "$ROOT/tests/run_coverage.sh" -nt "$SIM" ]]; then
  verilator --binary --timing -DSIM -DCOVERAGE -I"$ROOT/rtl" --top-module tb_soc -Wno-fatal -Wno-lint -Wno-style \
    --timescale 1ns/1ps -O3 --x-assign fast --x-initial fast -j 4 --coverage-line \
    --Mdir "$COV/obj" $(for f in $RTL; do echo "$ROOT/rtl/$f"; done) "$ROOT/sim/tb_soc.v" "$ROOT/sim/cov_write.cpp" -o Vtb_cov > "$COV/build.log" 2>&1 || exit 1
fi
rm -rf "$COV/runs"/*; n=0
run() {   # run <name> <args...>: each run in its own dir, keep its coverage.dat
  local d=$COV/runs/$1; shift; mkdir -p "$d"
  (cd "$d" && "$SIM" "$@" > sim.log 2>&1); n=$((n+1))
}
for elf in "$ROOT"/build/riscv-tests/*.elf; do
  b=$(basename "$elf" .elf)
  run "$b" +hex="${elf%.elf}.hex" +tohost=$(llvm-nm "$elf" | awk '$3=="tohost"{print $1}') +max_cycles=200000
done
run demo    +hex="$ROOT/sw/build/kernel.hex" +uart_in="$ROOT/sim/demo.txt" +max_cycles=400000000
run stress  +hex="$ROOT/sw/build-stress/kernel.hex" +uart_in="$ROOT/sim/stress.txt" +max_cycles=200000000
run regress +hex="$ROOT/sw/build/kernel.hex" +uart_in="$ROOT/sim/regress.txt" +max_cycles=100000000
# a sample of random programs and the corner sweep
R=$ROOT/build/random; D=$ROOT/tests/random
CC="clang --target=riscv32-unknown-elf -march=rv32im_zicsr -mabi=ilp32 -mno-relax -nostdlib -static -fuse-ld=lld -T $D/link.ld"
for s in corners $(seq 500000 500049); do
  python3 "$D/gen.py" $s 500 > "$R/c$s.S" && $CC -DRTL "$R/c$s.S" "$D/common.S" -o "$R/c$s.elf" &&
  llvm-objcopy -O binary "$R/c$s.elf" "$R/c$s.bin" && python3 "$ROOT/tools/elf2hex.py" "$R/c$s.bin" "$R/c$s.hex" &&
  run "rand_$s" +hex="$R/c$s.hex" +tohost=$(llvm-nm "$R/c$s.elf" | awk '$3=="tohost"{print $1}') +max_cycles=2000000
done
# UART unit test (its own top level)
if [[ ! -x $COV/uart/Vuart_tb || "$ROOT/tests/uart_tb.v" -nt "$COV/uart/Vuart_tb" || "$ROOT/rtl/uart.v" -nt "$COV/uart/Vuart_tb" ]]; then
  verilator --binary --timing -DCOVERAGE --top-module uart_tb -Wno-fatal -Wno-lint -Wno-style --coverage-line \
    --Mdir "$COV/uart" "$ROOT/rtl/uart.v" "$ROOT/tests/uart_tb.v" "$ROOT/sim/cov_write.cpp" -o Vuart_tb > "$COV/uart_build.log" 2>&1 || exit 1
fi
mkdir -p "$COV/runs/uart_unit" && (cd "$COV/runs/uart_unit" && "$COV/uart/Vuart_tb" > sim.log 2>&1); n=$((n+1))
grep -h "uart_tb:" "$COV/runs/uart_unit/sim.log"
verilator_coverage --write "$COV/merged.dat" "$COV"/runs/*/coverage.dat > /dev/null
rm -rf "$COV/annotated"
verilator_coverage --annotate "$COV/annotated" --annotate-all --annotate-min 1 --annotate-points "$COV/merged.dat" > "$COV/summary.txt" 2>&1
# Instance-independent line coverage: a source line counts as covered if
# any instance executed it (the UART is instantiated by both the SoC and its
# unit test, and Verilator keeps per-instance points).
verilator_coverage --write-info "$COV/merged.info" "$COV/merged.dat" > /dev/null
python3 - "$COV/merged.info" <<'PY' | tee "$COV/rtl_lines.txt"
import sys, collections
hits, cur = collections.defaultdict(dict), None
for l in open(sys.argv[1]):
    l = l.strip()
    if l.startswith("SF:"): cur = l[3:].split("/")[-1]
    elif l.startswith("DA:") and cur:
        ln, c = l[3:].split(",")[:2]
        hits[cur][int(ln)] = hits[cur].get(int(ln), 0) + int(c)
T = M = 0
for f in ["rv_core.v", "rv_decode.v", "rv_div.v", "rv_csr.v", "rv_pmp.v", "uart.v", "clint.v", "soc_ram.v", "soc_top.v"]:
    d = hits.get(f, {}); z = sorted(k for k, v in d.items() if v == 0)
    T += len(d); M += len(z)
    print(f"  {f:11s} {len(d)-len(z):4d}/{len(d):<4d} lines" + (f"  never executed: {z}" if z else ""))
print(f"RTL line coverage: {T-M}/{T} ({100*(T-M)/T:.1f}%)")
PY
echo "runs: $n"; cat "$COV/summary.txt"
