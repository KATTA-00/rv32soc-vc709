// SoC: rv_core + dual-port RAM + CLINT + UART + GPIO + SYSCON.
`include "rv_defs.vh"
module soc_top #(
    parameter RAM_BYTES    = 131072,
    parameter MEMFILE      = "",
    parameter CLKS_PER_BIT = 434
)(
    input  wire        clk,
    input  wire        rst,
    output wire        uart_txd,
    input  wire        uart_rxd,
    output reg  [7:0]  gpio_o,
    output reg         halt_valid,   // SYSCON written (simulation exit)
    output reg  [31:0] halt_code
);
    localparam RAM_WORDS = RAM_BYTES / 4;
    localparam RAM_AW    = $clog2(RAM_WORDS);

    wire [31:0] imem_addr, imem_rdata;
    wire        dmem_req, dmem_we;
    wire [3:0]  dmem_be;
    wire [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    wire        irq_soft, irq_timer, irq_uart;
    wire [63:0] mtime;

    rv_core #(.RAM_BASE(32'h0), .RAM_SIZE(RAM_BYTES)) u_core (
        .clk(clk), .rst(rst),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_req(dmem_req), .dmem_we(dmem_we), .dmem_be(dmem_be),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_rdata(dmem_rdata),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .irq_ext(irq_uart), .mtime(mtime),
        .trace_valid(), .trace_pc(), .trace_instr(), .trace_wen(), .trace_rd(), .trace_wdata());

    // Address decode (EX stage, combinational)
    wire sel_ram   = dmem_addr < RAM_BYTES;
    wire sel_clint = `MAP_IS_CLINT(dmem_addr);
    wire sel_uart  = `MAP_IS_UART(dmem_addr);
    wire sel_gpio  = `MAP_IS_GPIO(dmem_addr);
    wire sel_sys   = `MAP_IS_SYSCON(dmem_addr);

    wire [31:0] ram_rdata, clint_rdata, uart_rdata;

    soc_ram #(.WORDS(RAM_WORDS), .AW(RAM_AW), .MEMFILE(MEMFILE)) u_ram (
        .clk(clk),
        .a_addr(imem_addr[RAM_AW+1:2]), .a_rdata(imem_rdata),
        .b_en(dmem_req && sel_ram), .b_we(dmem_we ? dmem_be : 4'b0000),
        .b_addr(dmem_addr[RAM_AW+1:2]), .b_wdata(dmem_wdata), .b_rdata(ram_rdata));

    clint u_clint (
        .clk(clk), .rst(rst), .req(dmem_req && sel_clint), .we(dmem_we), .be(dmem_be),
        .addr(dmem_addr[15:0]), .wdata(dmem_wdata), .rdata(clint_rdata),
        .mtime(mtime), .irq_timer(irq_timer), .irq_soft(irq_soft));

    uart #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_uart (
        .clk(clk), .rst(rst), .req(dmem_req && sel_uart), .we(dmem_we),
        .addr(dmem_addr[3:0]), .wdata(dmem_wdata), .rdata(uart_rdata),
        .txd(uart_txd), .rxd(uart_rxd), .irq(irq_uart));

    // GPIO and SYSCON
    always @(posedge clk) begin
        if (rst) begin
            gpio_o <= 8'b0; halt_valid <= 1'b0; halt_code <= 32'b0;
        end else begin
            halt_valid <= 1'b0;
            if (dmem_req && dmem_we && sel_gpio && dmem_be[0]) gpio_o <= dmem_wdata[7:0];
            if (dmem_req && dmem_we && sel_sys) begin halt_valid <= 1'b1; halt_code <= dmem_wdata; end
        end
    end

    // Read data mux, selected by the region registered at request time
    reg [2:0] rsel;
    always @(posedge clk) if (dmem_req && !dmem_we)
        rsel <= sel_ram ? 3'd0 : sel_clint ? 3'd1 : sel_uart ? 3'd2 : sel_gpio ? 3'd3 : 3'd4;
    assign dmem_rdata = (rsel == 3'd0) ? ram_rdata :
                        (rsel == 3'd1) ? clint_rdata :
                        (rsel == 3'd2) ? uart_rdata :
                        (rsel == 3'd3) ? {24'b0, gpio_o} :
                                         32'h5256_3332;  // SYSCON id "RV32"
endmodule
