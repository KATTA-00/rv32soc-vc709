#!/usr/bin/env bash
# Boot rvOS on the Verilator model three ways and check the output
# automatically. Expected values are computed independently in Python.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SIM=$ROOT/build/sim/Vtb_soc
OUT=$ROOT/build/check
mkdir -p "$OUT"
ok=0; bad=0

check() {        # check <description> <regex> <log> [expected count]
  local n; n=$(grep -cE -- "$2" "$3")
  if [[ -n "${4:-}" && "$n" -eq "$4" ]] || [[ -z "${4:-}" && "$n" -gt 0 ]]; then
    ok=$((ok+1)); echo "ok    $1"
  else
    bad=$((bad+1)); echo "FAIL  $1   (pattern '$2' matched $n times in $(basename "$3"))"
  fi
}
absent() {       # absent <description> <regex> <log>
  if grep -qE -- "$2" "$3"; then bad=$((bad+1)); echo "FAIL  $1"; else ok=$((ok+1)); echo "ok    $1"; fi
}

read -r SPIN1 SPIN2 SPIN3 P2000 P3000 S1 S2 S3 S4 < <(python3 - <<'PY'
x, spins = 1, []
for r in range(3):
    for i in range(200000): x = (x * 1103515245 + 12345) & 0xffffffff
    spins.append('%08x' % x)
def primes(n): return [k for k in range(2, n + 1) if all(k % d for d in range(2, int(k ** 0.5) + 1))]
p2, p3 = primes(2000), primes(3000)
seed, sums = 12345, []
for r in range(4):
    a = []
    for i in range(256):
        seed = (seed * 1664525 + 1013904223) & 0xffffffff
        a.append(seed >> 8)
    s = 0
    for v in sorted(a): s = (s * 31 + v) & 0xffffffff
    sums.append('%08x' % s)
print(*spins, '%d/%d' % (len(p2), p2[-1]), '%d/%d' % (len(p3), p3[-1]), *sums)
PY
)
KDATA=$(llvm-nm "$ROOT/sw/build/kernel.elf" | awk '$3=="__uro_end"{print $1}')

echo "== demo (sim/demo.txt)"
L=$OUT/demo.log
"$SIM" +hex="$ROOT/sw/build/kernel.hex" +uart_in="$ROOT/sim/demo.txt" +max_cycles=400000000 >"$L" 2>&1
check  "boots and halts cleanly"              '\[tb\] HALT code=0 ' "$L"
absent "no panic or timeout"                  'PANIC|TIMEOUT' "$L"
check  "primes 2000 = ${P2000%/*}, largest ${P2000#*/}" "^${P2000%/*} primes <= 2000, largest ${P2000#*/} " "$L" 2
check  "fault: store access fault on UART"    'killed: store access fault at pc=[0-9a-f]{8}, mtval=10000000' "$L" 1
check  "peek: load access fault on kernel data" "killed: load access fault at pc=[0-9a-f]{8}, mtval=$KDATA" "$L" 1
check  "illegal: csrr mstatus traps"          'killed: illegal instruction at pc=[0-9a-f]{8}, mtval=30002[0-9a-f]{3}' "$L" 1
check  "2 counters x 5 lines"                 '\[[AB]/pid [0-9]+\] [1-5] at tick' "$L" 10
check  "spin round 1 x=$SPIN1 (both tasks)"   "round 1 done, [0-9]+ ticks, x=$SPIN1" "$L" 2
check  "spin round 2 x=$SPIN2 (both tasks)"   "round 2 done, [0-9]+ ticks, x=$SPIN2" "$L" 2
check  "bench reports CPI"                    '^  (primes|sort) +[0-9]+ cycles +[0-9]+ instrs  CPI [0-9]+\.[0-9]{3}' "$L" 2

echo "== interrupt stress (timer every 973 cycles)"
make -s -C "$ROOT/sw" B=build-stress EXTRA=-DCLOCK_HZ=97300 >/dev/null
L=$OUT/stress.log
"$SIM" +hex="$ROOT/sw/build-stress/kernel.hex" +uart_in="$ROOT/sim/stress.txt" +max_cycles=200000000 >"$L" 2>&1
check  "halts cleanly"                        '\[tb\] HALT code=0 ' "$L"
absent "no panic, timeout or killed task"     'PANIC|TIMEOUT|killed' "$L"
check  "primes 3000 = ${P3000%/*}, largest ${P3000#*/}" "^${P3000%/*} primes <= 3000, largest ${P3000#*/} " "$L" 1
for r in 1 2 3; do v=SPIN$r
  check "spin round $r x=${!v} (both tasks)" "round $r done, [0-9]+ ticks, x=${!v}" "$L" 2
done
for r in 1 2 3 4; do v=S$r
  check "sort round $r checksum=${!v}"        "round $r sorted checksum=${!v}" "$L" 1
done
check  "interrupts hit divide, load/store, branch and load-use stall" \
       'coverage: total=[0-9]+ mid-divide=[1-9][0-9]* on-load/store=[1-9][0-9]* on-taken-branch=[1-9][0-9]* during-load-use-stall=[1-9]' "$L"

echo "== soft reset and interactive latency (sim/regress.txt)"
L=$OUT/regress.log
"$SIM" +hex="$ROOT/sw/build/kernel.hex" +uart_in="$ROOT/sim/regress.txt" +max_cycles=100000000 >"$L" 2>&1
check  "halts cleanly"                        '\[tb\] HALT code=0 ' "$L"
check  "rebooted after the reset pulse"       'RESET pulse' "$L" 1
check  "shell is pid 1 after reset (ps, twice)" '^  1  run +[0-9]+  sh$' "$L" 3
check  "shell cannot be killed"               'kill: no such pid \(or protected\)' "$L" 1
check  "background spins are pids 2 and 3 and get killed" '\[kernel\] killed pid [23] \(spin\)' "$L" 2
lat=$(sed -nE 's/.*echo latency: max=([0-9]+) cycles.*/\1/p' "$L")
if [[ -n "$lat" && "$lat" -lt 50000 ]]; then ok=$((ok+1)); echo "ok    keystroke echo under 50k cycles with 2 CPU-bound tasks (max $lat)"
else bad=$((bad+1)); echo "FAIL  keystroke echo latency ${lat:-?} cycles (limit 50000)"; fi

echo "----"
echo "os checks: $ok passed, $bad failed"
[[ $bad -eq 0 ]]
