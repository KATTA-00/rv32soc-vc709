// Dual-port synchronous RAM: port A = instruction fetch (read only),
// port B = data (read/write with byte enables). Written in the style Vivado
// infers as block RAM; both ports have 1-cycle read latency.
module soc_ram #(
    parameter WORDS   = 32768,
    parameter AW      = 15,
    parameter MEMFILE = ""
)(
    input  wire          clk,
    input  wire [AW-1:0] a_addr,
    output reg  [31:0]   a_rdata,
    input  wire          b_en,
    input  wire [3:0]    b_we,
    input  wire [AW-1:0] b_addr,
    input  wire [31:0]   b_wdata,
    output reg  [31:0]   b_rdata
);
    (* ram_style = "block" *) reg [31:0] mem [0:WORDS-1];

`ifdef SIM
    // Simulation: +hex=<file> overrides the MEMFILE parameter.
    reg [8*256-1:0] hexfile;
    integer i;
    initial begin
        for (i = 0; i < WORDS; i = i + 1) mem[i] = 32'b0;
        if ($value$plusargs("hex=%s", hexfile)) $readmemh(hexfile, mem);
        else if (MEMFILE != "") $readmemh(MEMFILE, mem);
    end
`else
    initial if (MEMFILE != "") $readmemh(MEMFILE, mem);
`endif

    always @(posedge clk) a_rdata <= mem[a_addr];

    always @(posedge clk) begin
        if (b_en) begin
            if (b_we[0]) mem[b_addr][7:0]   <= b_wdata[7:0];
            if (b_we[1]) mem[b_addr][15:8]  <= b_wdata[15:8];
            if (b_we[2]) mem[b_addr][23:16] <= b_wdata[23:16];
            if (b_we[3]) mem[b_addr][31:24] <= b_wdata[31:24];
            b_rdata <= mem[b_addr];
        end
    end
endmodule
