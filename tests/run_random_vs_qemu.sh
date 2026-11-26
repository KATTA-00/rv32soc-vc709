#!/usr/bin/env bash
# Differential testing: random RV32IM programs on the RTL vs qemu-riscv32.
# Compares x1..x31 and a 256-byte buffer after each program.
# Usage: tests/run_random_vs_qemu.sh [count=200] [length=400] [first_seed=1]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
N=${1:-200}; LEN=${2:-400}; S0=${3:-1}
OUT=$ROOT/build/random; mkdir -p "$OUT"
D=$ROOT/tests/random
CC="clang --target=riscv32-unknown-elf -march=rv32im_zicsr -mabi=ilp32 -mno-relax -nostdlib -static -fuse-ld=lld -T $D/link.ld"
pass=0; fail=0
SEEDS=$(seq "$S0" $((S0 + N - 1)))
[[ "${CORNERS:-0}" == 1 ]] && SEEDS="corners"   # CORNERS=1: exhaustive M-extension corner pairs
for s in $SEEDS; do
  rm -f "$OUT/r$s".*                     # never compare against a previous run's output
  python3 "$D/gen.py" "$s" "$LEN" > "$OUT/r$s.S"
  $CC -DRTL "$OUT/r$s.S" "$D/common.S" -o "$OUT/r$s.rtl.elf" || { echo "build error seed $s"; fail=$((fail+1)); continue; }
  $CC       "$OUT/r$s.S" "$D/common.S" -o "$OUT/r$s.qemu.elf" || { echo "build error seed $s"; fail=$((fail+1)); continue; }
  llvm-objcopy -O binary "$OUT/r$s.rtl.elf" "$OUT/r$s.bin"
  python3 "$ROOT/tools/elf2hex.py" "$OUT/r$s.bin" "$OUT/r$s.hex"
  sig=$(llvm-nm "$OUT/r$s.rtl.elf" | awk '$3=="sig"{print $1}')
  tohost=$(llvm-nm "$OUT/r$s.rtl.elf" | awk '$3=="tohost"{print $1}')
  sig_end=$(printf "%x" $((0x$sig + 384)))
  "${SIM:-$ROOT/build/sim/Vtb_soc}" +hex="$OUT/r$s.hex" +tohost="$tohost" +max_cycles=2000000 \
      +sig_file="$OUT/r$s.rtl.sig" +sig_begin="$sig" +sig_end="$sig_end" > "$OUT/r$s.rtl.log" 2>&1
  qemu-riscv32 "$OUT/r$s.qemu.elf" | od -An -v -tx4 -w4 | tr -d ' ' > "$OUT/r$s.qemu.sig"
  if ! grep -q "\[tb\] PASS" "$OUT/r$s.rtl.log"; then
    fail=$((fail+1)); echo "RTL DID NOT FINISH seed $s: $(grep -E '\[tb\]' "$OUT/r$s.rtl.log" | head -1)"
  elif [[ -s "$OUT/r$s.rtl.sig" ]] && cmp -s "$OUT/r$s.rtl.sig" "$OUT/r$s.qemu.sig"; then
    pass=$((pass+1)); rm -f "$OUT/r$s".{S,rtl.elf,qemu.elf,bin,hex,rtl.log}
  else
    fail=$((fail+1)); echo "MISMATCH seed $s (files kept in $OUT)"
    diff <(nl -v0 "$OUT/r$s.rtl.sig") <(nl -v0 "$OUT/r$s.qemu.sig") | head -6
  fi
done
echo "random vs qemu: $pass match, $fail mismatch ($(echo $SEEDS | wc -w) programs${CORNERS:+ (corner sweep)})"
[[ $fail -eq 0 ]]
