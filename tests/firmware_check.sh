#!/usr/bin/env bash
# Firmware checks: clang static analyzer, host unit test of sw/lib.c against
# glibc snprintf, and worst-case stack depth from -fstack-usage + call graph.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT/sw"
TARGET="--target=riscv32-unknown-elf -march=rv32im_zicsr_zifencei -mabi=ilp32"

for f in kernel.c user.c lib.c; do
  n=$(clang --analyze $TARGET -ffreestanding -fno-builtin -o /dev/null "$f" 2>&1 | grep -c "warning:" || true)
  echo "static analyzer $f: $n warnings"
  [ "$n" -eq 0 ]
done

mkdir -p "$ROOT/build/hosttest" "$ROOT/build/stack"
gcc -O1 -w -I"$ROOT/sw" -o "$ROOT/build/hosttest/test_lib" "$ROOT/tests/host/test_lib.c"
"$ROOT/build/hosttest/test_lib"

# Same code generation flags as sw/Makefile, plus -fstack-usage.
for f in kernel lib user; do
  clang $TARGET -mcmodel=medlow -mno-relax -msmall-data-limit=0 -O2 -ffreestanding -fno-builtin -fno-pic \
    -fno-asynchronous-unwind-tables -fno-unwind-tables -fno-common -ffunction-sections -fstack-usage \
    -c "$f.c" -o "$ROOT/build/stack/$f.o"
done
python3 "$ROOT/tools/stack_depth.py" "$ROOT/sw/build/kernel.elf" "$ROOT/build/stack"
