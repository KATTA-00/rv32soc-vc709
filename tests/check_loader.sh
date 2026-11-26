#!/usr/bin/env bash
# Loader test on the Verilator model: upload a program over the simulated
# UART with the shell's "load", run it, and check isolation, .data/.bss
# reinitialisation, Ctrl-C and error handling. Needs `make sim fw` and
# clang + ld.lld (LLVM 18) on PATH.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/build/loader
mkdir -p "$OUT"
ok=0; bad=0
check() {        # check <description> <regex> [expected count]
  local n; n=$(grep -cE -- "$2" "$OUT/run.log")
  if [[ -n "${3:-}" && "$n" -eq "$3" ]] || [[ -z "${3:-}" && "$n" -gt 0 ]]; then
    ok=$((ok+1)); echo "ok    $1"
  else
    bad=$((bad+1)); echo "FAIL  $1   (pattern '$2' matched $n times)"
  fi
}

clang --target=riscv32-unknown-elf -march=rv32im_zicsr -mabi=ilp32 -O2 -ffreestanding -fno-builtin \
      -nostdlib -static -fuse-ld=lld -mno-relax -I"$ROOT/sw" -Wl,-T,"$ROOT/sdk/app.ld" \
      "$ROOT/sdk/crt0.S" "$ROOT/tests/app/app_test.c" -o "$OUT/app_test.elf" || exit 1
llvm-objcopy -O binary "$OUT/app_test.elf" "$OUT/app_test.bin"

python3 - "$OUT/app_test.bin" "$OUT/script.txt" <<'PY'
import sys, zlib
img = open(sys.argv[1], 'rb').read()
good = 'H%08x%08x' % (len(img), zlib.crc32(img)) + img.hex()
badcrc = 'H%08x%08x' % (len(img), zlib.crc32(img) ^ 1) + img.hex()
lines = [
    'help', 'run',
    'load t1', '!' + badcrc, 'run',                       # rejected; nothing loaded
    'load t1', '!Z0000000400000000',                      # unknown mode letter
    'load t1', '!' + good,
    'run alpha beta', 't1 gamma', 'run store-kernel', 'run write-mmio',
    'run spin', '!\x03',                                  # Ctrl-C kills the foreground program
    'run spin &', 'load t1', 'run', 'ps', 'halt',
]
open(sys.argv[2], 'w').write('\n'.join(lines) + '\n')
PY

"$ROOT/build/sim/Vtb_soc" +hex="$ROOT/sw/build/kernel.hex" +uart_in="$OUT/script.txt" \
    +max_cycles=60000000 > "$OUT/run.log" 2>&1

check "boots and halts cleanly"                      '\[tb\] HALT code=0 '
check "no panic or timeout"                          'PANIC|TIMEOUT' 0
check "help shows the host-program line"             '^host programs: load <name>'
check "run with nothing loaded is refused"           '^run: no program loaded' 2
check "corrupted upload is rejected"                 '^load: error: checksum mismatch' 1
check "malformed header is rejected"                 '^load: error: bad header' 1
check "good upload accepted"                         "^load: t1: [0-9]+ bytes, crc [0-9a-f]{8} OK" 1
check "run passes all arguments"                     '^app: name=t1 args=alpha beta data=5 bss=0$' 1
check "runs by name, .data restored, .bss cleared"   '^app: name=t1 args=gamma data=5 bss=0$' 1
check "exit code reported"                           '^\[pid [0-9]+ exited with 6\]' 2
check "store to kernel memory killed (PMP)"          'killed: store access fault at pc=000[0-9a-f]{5}, mtval=00000100' 1
check "store to UART MMIO killed (PMP)"              'killed: store access fault at pc=000[0-9a-f]{5}, mtval=10000000' 1
check "Ctrl-C kills the foreground program"          '^\^C$' 1
check "  ... with a kernel message"                  '^\[kernel\] killed pid [0-9]+ \(t1\)' 1
check "background run starts"                        '^\[[0-9]+\] run started in background' 1
check "load refused while it runs"                   '^load: the loaded program is still running' 1
check "second instance refused"                      '^run: the loaded program is already running' 1
check "ps shows it by name"                          '^ +[0-9]+ +\w+ +[0-9]+  t1 &$' 1
echo "----"
echo "loader checks: $ok passed, $bad failed"
[[ $bad -eq 0 ]]
