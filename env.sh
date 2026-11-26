# Source this file (bash/zsh) to put rvcc, rvrun and rvterm on PATH:
#   source /path/to/rv32soc-vc709/env.sh
_rv32soc_root="$(cd "$(dirname "${BASH_SOURCE[0]:-${(%):-%x}}")" && pwd)"
export PATH="$_rv32soc_root/host/bin:$PATH"
unset _rv32soc_root
