// Coverage dump for Verilator --binary builds (5.020's generated main does not
// write coverage). Called from tb_soc's final block when COVERAGE is defined.
#include "verilated.h"
#include "verilated_cov.h"
extern "C" void cov_write() {
    Verilated::threadContextp()->coveragep()->write("coverage.dat");
}
