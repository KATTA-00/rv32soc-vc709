// Physical memory attributes of the rv32soc map, for riscv-formal: which
// addresses must NOT trap. Must agree with rv_core's in_ram/MAP_IS_MMIO.
module rv32soc_pma (
    input  [31:0] address,
    input  [1:0]  log2len,
    output        A, R, W, X
);
    wire ram  = address < 32'h0002_0000;                 // 128 KiB RAM at 0
    wire mmio = address[31:16] == 16'h0200 ||            // CLINT
                address[31:12] == 20'h10000 ||           // UART
                address[31:12] == 20'h10001 ||           // GPIO
                address[31:12] == 20'h10002;             // SYSCON
    assign X = ram;
    assign R = ram || mmio;
    assign W = ram || mmio;
    assign A = 1'b0;
endmodule
