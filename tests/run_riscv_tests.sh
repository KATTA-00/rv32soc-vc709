#!/usr/bin/env bash
# Build and run the official riscv-tests (rv32ui, rv32um, rv32mi; "p" env)
# on the Verilator model. Uses clang/lld, so no GNU RISC-V toolchain needed.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RT=$ROOT/third_party/riscv-tests
OUT=$ROOT/build/riscv-tests
SIM=$ROOT/build/sim/Vtb_soc
mkdir -p "$OUT/env"

# LLVM's assembler rejects a symbol declared .weak in the env and then .global
# in a test (GNU as accepts it). Use a copy of the env header without the
# .weak lines, and supply weak zero-valued defaults from a separate object.
sed '/\.weak stvec_handler;/d; /\.weak mtvec_handler;/d' "$RT/env/p/riscv_test.h" > "$OUT/env/riscv_test.h"
cp "$RT/env/encoding.h" "$OUT/env/"
cat > "$OUT/env/weak_handlers.S" <<'ASM'
  .weak mtvec_handler
  .weak stvec_handler
  .set mtvec_handler, 0
  .set stvec_handler, 0
ASM

CFLAGS="--target=riscv32-unknown-elf -march=rv32im_zicsr_zifencei -mabi=ilp32 -mno-relax
        -nostdlib -static -fuse-ld=lld -I$OUT/env -I$RT/env/p -I$RT/isa/macros/scalar
        -T $ROOT/tests/link.ld"

# Tests that need features this core deliberately does not implement:
#   ma_data:    hardware misaligned load/store (this core traps instead; ISA-legal)
#   breakpoint: Sdtrig debug triggers (tselect/tdata*)
declare -A EXPECTED_FAIL=([rv32ui-p-ma_data]=1 [rv32mi-p-breakpoint]=1)
pass=0; fail=0; xfail=0; failed=()
for suite in rv32ui rv32um rv32mi; do
  tests=$(make -s -f - print <<MK 2>/dev/null
include $RT/isa/$suite/Makefrag
print: ; @echo \$(${suite}_sc_tests)
MK
)
  for t in $tests; do
    name=$suite-p-$t
    elf=$OUT/$name.elf
    src="$RT/isa/$suite/$t.S"
    if grep -q tcontrol "$src" 2>/dev/null || grep -q tcontrol "$RT/isa/rv64mi/$t.S" 2>/dev/null; then
      # LLVM 18 does not know the CSR name tcontrol; use its number (0x7a5).
      sed "s/tcontrol/0x7a5/g; s|#include \"../rv64mi/|#include \"$RT/isa/rv64mi/|" "$RT/isa/rv64mi/$t.S" > "$OUT/env/$t.S"
      src="$OUT/env/$t.S"
    fi
    if ! clang $CFLAGS "$src" "$OUT/env/weak_handlers.S" -o "$elf" 2>"$OUT/$name.build.log"; then
      echo "BUILD-ERROR $name"; fail=$((fail+1)); failed+=("$name(build)"); continue
    fi
    llvm-objcopy -O binary "$elf" "$OUT/$name.bin"
    python3 "$ROOT/tools/elf2hex.py" "$OUT/$name.bin" "$OUT/$name.hex"
    tohost=$(llvm-nm "$elf" | awk '$3=="tohost"{print $1}')
    res=$("$SIM" +hex="$OUT/$name.hex" +tohost="$tohost" +max_cycles=200000 2>&1 | grep -E "\[tb\] (PASS|FAIL|TIMEOUT)")
    if [[ "$res" == *PASS* ]]; then pass=$((pass+1)); printf "PASS %-28s %s\n" "$name" "${res#*PASS }"
    elif [[ -n "${EXPECTED_FAIL[$name]:-}" ]]; then xfail=$((xfail+1)); printf "XFAIL %-27s %s (unsupported feature)\n" "$name" "$res"
    else fail=$((fail+1)); failed+=("$name"); printf "FAIL %-28s %s\n" "$name" "$res"; fi
  done
done
# Directed tests written for this core, using the same environment.
for src in "$ROOT"/tests/custom/*.S; do
  name=custom-$(basename "$src" .S)
  elf=$OUT/$name.elf
  if ! clang $CFLAGS "$src" "$OUT/env/weak_handlers.S" -o "$elf" 2>"$OUT/$name.build.log"; then
    echo "BUILD-ERROR $name"; fail=$((fail+1)); failed+=("$name(build)"); continue
  fi
  llvm-objcopy -O binary "$elf" "$OUT/$name.bin"
  python3 "$ROOT/tools/elf2hex.py" "$OUT/$name.bin" "$OUT/$name.hex"
  tohost=$(llvm-nm "$elf" | awk '$3=="tohost"{print $1}')
  res=$("$SIM" +hex="$OUT/$name.hex" +tohost="$tohost" +max_cycles=200000 2>&1 | grep -E "\[tb\] (PASS|FAIL|TIMEOUT)")
  if [[ "$res" == *PASS* ]]; then pass=$((pass+1)); printf "PASS %-28s %s\n" "$name" "${res#*PASS }"
  else fail=$((fail+1)); failed+=("$name"); printf "FAIL %-28s %s\n" "$name" "$res"; fi
done
echo "----"
echo "passed $pass, expected-fail $xfail, failed $fail ${failed[*]:-}"
[[ $fail -eq 0 ]]
