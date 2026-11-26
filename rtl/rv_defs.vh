// Shared definitions for the RV32IM 5-stage core and SoC.
`ifndef RV_DEFS_VH
`define RV_DEFS_VH

// ALU operations
`define ALU_ADD  4'd0
`define ALU_SUB  4'd1
`define ALU_SLL  4'd2
`define ALU_SLT  4'd3
`define ALU_SLTU 4'd4
`define ALU_XOR  4'd5
`define ALU_SRL  4'd6
`define ALU_SRA  4'd7
`define ALU_OR   4'd8
`define ALU_AND  4'd9

// Privilege levels (only M and U are implemented)
`define PRIV_U 2'b00
`define PRIV_M 2'b11

// Memory map. The core uses these to raise access faults on unmapped
// addresses; the SoC uses the same macros to decode, so the two cannot drift.
//   0x0000_0000  RAM (size set by RAM_SIZE parameter)
//   0x0200_0000  CLINT (msip, mtimecmp, mtime), 64 KiB window
//   0x1000_0000  UART
//   0x1000_1000  GPIO (LEDs)
//   0x1000_2000  SYSCON (simulation halt / exit code)
`define MAP_IS_CLINT(a)  ((a[31:16]) == 16'h0200)
`define MAP_IS_UART(a)   ((a[31:12]) == 20'h10000)
`define MAP_IS_GPIO(a)   ((a[31:12]) == 20'h10001)
`define MAP_IS_SYSCON(a) ((a[31:12]) == 20'h10002)
`define MAP_IS_MMIO(a)   (`MAP_IS_CLINT(a) || `MAP_IS_UART(a) || `MAP_IS_GPIO(a) || `MAP_IS_SYSCON(a))

`endif
