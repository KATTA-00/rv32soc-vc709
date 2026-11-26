#!/usr/bin/env bash
# Generate and run the riscv-formal checks for rv_core.
# Needs: yosys + yosys-smtbmc, yices-smt2 (pip install yices-solver), third_party/{riscv-formal,sby}.
# Usage: formal/run_formal.sh [make-target-regex]   (default: all checks)
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
RF=$ROOT/third_party/riscv-formal
CORE=$RF/cores/${NAME:-rv32soc}                # separate dir per profile so runs can overlap
export PATH=$ROOT/tools/bin:$PATH

rm -rf "$CORE" && mkdir -p "$CORE"
CFG=${CFG:-$ROOT/formal/checks.cfg}          # CFG=formal/checks_deep.cfg for the deep profile
RESULTS=$(realpath -m "${RESULTS:-$ROOT/formal/results.txt}")
sed "s|@rtl@|$ROOT/rtl|g; s|@formal@|$ROOT/formal|g" "$CFG" > "$CORE/checks.cfg"
cd "$CORE" && python3 ../../checks/genchecks.py >/dev/null || exit 1

checks=$(cd checks && ls *.sby | sed 's/\.sby$//' | grep -E "${1:-.}")
echo "running $(echo "$checks" | wc -l) checks on $(nproc) cores"
cd checks
printf '%s\n' $checks | xargs -P "$(nproc)" -I{} sh -c 'sby -f {}.sby >/dev/null 2>&1; echo "{} $(cat {}/status 2>/dev/null || echo ERROR)"' | sort | tee "$RESULTS"
echo "----"
echo "PASS $(grep -c ' PASS' "$RESULTS")  FAIL $(grep -c ' FAIL' "$RESULTS")  other $(grep -vcE ' (PASS|FAIL)' "$RESULTS")"
! grep -qvE ' PASS' "$RESULTS"
