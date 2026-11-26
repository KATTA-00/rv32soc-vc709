#!/usr/bin/env bash
# Fetch the third-party sources used for verification, at pinned revisions.
#   riscv-tests + riscv-test-env   make tests
#   riscv-formal + SymbiYosys      formal/run_formal.sh
# Formal also needs yices-smt2 (pip install yices-solver; 2.6.5 was used)
# and yosys-smtbmc (ships with Yosys).
set -e
cd "$(dirname "$0")/.."
mkdir -p third_party && cd third_party

clone() {   # clone <url> <dir> <revision>
  [ -d "$2" ] && return 0
  git clone -q "$1" "$2"
  git -C "$2" checkout -q "$3"
}

clone https://github.com/riscv-software-src/riscv-tests riscv-tests 1b3f8bd665d79e5985753a558dae4e3718e2edc8
if [ ! -f riscv-tests/env/p/riscv_test.h ]; then
  rm -rf riscv-tests/env
  clone https://github.com/riscv/riscv-test-env riscv-tests/env a1c373ec89a3500630bafabf406108a8fc568bcc
fi
clone https://github.com/YosysHQ/riscv-formal riscv-formal c992aa61fdfe0846c5ed90324c596202a1c69b76
clone https://github.com/YosysHQ/sby sby yosys-0.33      # matches Yosys 0.33

echo "third_party ready: riscv-tests, riscv-formal, sby"
command -v yices-smt2 >/dev/null || echo "note: install yices-smt2 for formal (pip install yices-solver)"
