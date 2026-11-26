// Core-local interruptor, SiFive-compatible layout:
//   0x0000 msip, 0x4000/0x4004 mtimecmp lo/hi, 0xBFF8/0xBFFC mtime lo/hi.
// mtime increments every clock. The timer interrupt output is registered
// (one cycle of extra latency) to keep the 64-bit compare off the core's
// critical path.
module clint (
    input  wire        clk,
    input  wire        rst,
    input  wire        req,
    input  wire        we,
    input  wire [3:0]  be,
    input  wire [15:0] addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output reg  [63:0] mtime,
    output reg         irq_timer,
    output wire        irq_soft
);
    reg        msip;
    reg [63:0] mtimecmp;
    assign irq_soft = msip;

    wire [31:0] bmask = {{8{be[3]}}, {8{be[2]}}, {8{be[1]}}, {8{be[0]}}};
    function [31:0] merge;
        input [31:0] old;
        begin merge = (old & ~bmask) | (wdata & bmask); end
    endfunction

    wire wr = req && we;
    always @(posedge clk) begin
        if (rst) begin
            msip <= 1'b0;
            mtimecmp <= 64'hFFFF_FFFF_FFFF_FFFF;   // no interrupt until software programs it
            mtime <= 64'b0;
            irq_timer <= 1'b0;
        end else begin
            mtime <= mtime + 64'd1;
            if (wr) begin
                case (addr)
                16'h0000: if (be[0]) msip <= wdata[0];
                16'h4000: mtimecmp[31:0]  <= merge(mtimecmp[31:0]);
                16'h4004: mtimecmp[63:32] <= merge(mtimecmp[63:32]);
                16'hBFF8: mtime[31:0]     <= merge(mtime[31:0]);
                16'hBFFC: mtime[63:32]    <= merge(mtime[63:32]);
                default: ;
                endcase
            end
            irq_timer <= (mtime >= mtimecmp);
        end
    end

    always @(posedge clk) begin
        if (req && !we) begin
            case (addr)
            16'h0000: rdata <= {31'b0, msip};
            16'h4000: rdata <= mtimecmp[31:0];
            16'h4004: rdata <= mtimecmp[63:32];
            16'hBFF8: rdata <= mtime[31:0];
            16'hBFFC: rdata <= mtime[63:32];
            default:  rdata <= 32'b0;
            endcase
        end
    end
endmodule
