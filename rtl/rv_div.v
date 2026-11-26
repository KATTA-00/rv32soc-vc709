// Iterative radix-2 restoring divider for DIV/DIVU/REM/REMU.
// Latency: 1 cycle to load + 32 iterations, then `done` is high for one cycle.
// The pipeline holds `req` high while the instruction sits in EX; dropping
// `req` (flush or interrupt) aborts the operation immediately.
module rv_div (
    input  wire        clk,
    input  wire        rst,
    input  wire        req,
    input  wire [1:0]  op,      // funct3[1:0]: 00 DIV, 01 DIVU, 10 REM, 11 REMU
    input  wire [31:0] a,       // dividend
    input  wire [31:0] b,       // divisor
    output wire        done,
    output reg  [31:0] result
);
    localparam IDLE = 2'd0, BUSY = 2'd1, DONE = 2'd2;
    reg [1:0]  state;
    reg [5:0]  count;
    reg [31:0] quo, rem, dvs;
    reg        neg_q, neg_r, is_rem, by_zero;
    reg [31:0] a_orig;
`ifdef RISCV_FORMAL_ALTOPS
    reg [31:0] b_orig;
    always @(posedge clk) if (state == IDLE) b_orig <= b;
`endif

    wire is_signed = ~op[0];
    wire a_neg = is_signed & a[31];
    wire b_neg = is_signed & b[31];

    // One restoring step: shift the next dividend bit into the partial
    // remainder and subtract the divisor if it fits. rem < dvs is invariant,
    // so the 33-bit shifted value minus dvs always fits back in 32 bits.
    wire [32:0] shifted = {rem, quo[31]};
    wire [33:0] diff    = {1'b0, shifted} - {2'b00, dvs};
    wire        fits    = ~diff[33];

    assign done = (state == DONE);

    always @(posedge clk) begin
        if (rst || !req) begin
            state <= IDLE;
        end else begin
            case (state)
            IDLE: begin
                quo     <= a_neg ? -a : a;    // magnitudes; -(-2^31) = 2^31 is fine unsigned
                dvs     <= b_neg ? -b : b;
                rem     <= 32'b0;
                neg_q   <= a_neg ^ b_neg;
                neg_r   <= a_neg;             // remainder takes the dividend's sign
                is_rem  <= op[1];
                by_zero <= (b == 32'b0);
                a_orig  <= a;
                count   <= 6'd32;
                state   <= BUSY;
            end
            BUSY: begin
                rem   <= fits ? diff[31:0] : shifted[31:0];
                quo   <= {quo[30:0], fits};
                count <= count - 6'd1;
                if (count == 6'd1) state <= DONE;
            end
            default: state <= IDLE; // DONE lasts one cycle: the pipeline always advances on done
            endcase
        end
    end

    // Final sign fix-up. Division by zero follows the ISA: quotient all ones,
    // remainder = dividend. Signed overflow (-2^31 / -1) falls out naturally:
    // magnitude quotient 2^31 with no negation gives 0x8000_0000, remainder 0.
`ifdef RISCV_FORMAL_ALTOPS
    // riscv-formal stand-in (see rv_core.v); latency is unchanged.
    reg [1:0] op_q;
    always @(posedge clk) if (state == IDLE) op_q <= op;
    always @(*) case (op_q)
        2'b00:   result = (a_orig - b_orig) ^ 32'h7f8529ec;  // DIV
        2'b01:   result = (a_orig - b_orig) ^ 32'h10e8fd70;  // DIVU
        2'b10:   result = (a_orig - b_orig) ^ 32'h8da68fa5;  // REM
        default: result = (a_orig - b_orig) ^ 32'h3138d0e1;  // REMU
    endcase
`else
    always @(*) begin
        if (by_zero)     result = is_rem ? a_orig : 32'hFFFF_FFFF;
        else if (is_rem) result = neg_r ? -rem : rem;
        else             result = neg_q ? -quo : quo;
    end
`endif
endmodule
