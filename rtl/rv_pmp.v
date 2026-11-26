// Physical Memory Protection checker for 4 entries, granularity G=0 (4 bytes).
// Supports OFF / TOR / NA4 / NAPOT. The lock bit L is not implemented
// (reads 0), so M-mode accesses are never restricted.
// Accesses are at most 4 bytes and never cross a 4-byte boundary (misaligned
// accesses trap earlier), so checking the word address is sufficient.
`include "rv_defs.vh"
module rv_pmp (
    input  wire [31:0]  addr,
    input  wire [1:0]   priv,
    input  wire [2:0]   need,      // {X, W, R}
    input  wire [31:0]  cfg,       // pmpcfg0: one byte per entry
    input  wire [127:0] pmpaddr,   // {pmpaddr3, pmpaddr2, pmpaddr1, pmpaddr0}
    output reg          ok
);
    wire [31:0] w = {2'b00, addr[31:2]}; // pmpaddr holds address bits [33:2]

    function entry_match;
        input [1:0]  a_field;
        input [31:0] pa;
        input [31:0] prev;   // previous entry's pmpaddr (TOR lower bound)
        input [31:0] wa;
        reg   [31:0] dont_care;
        begin
            // NAPOT: pa = base | (2^k - 1); pa ^ (pa+1) sets the low k+1 bits.
            dont_care = pa ^ (pa + 32'd1);
            case (a_field)
            2'd0: entry_match = 1'b0;                              // OFF
            2'd1: entry_match = (wa >= prev) && (wa < pa);         // TOR
            2'd2: entry_match = (wa == pa);                        // NA4
            default: entry_match = ((wa ^ pa) & ~dont_care) == 32'b0; // NAPOT
            endcase
        end
    endfunction

    wire m0 = entry_match(cfg[4:3],   pmpaddr[31:0],   32'b0,           w);
    wire m1 = entry_match(cfg[12:11], pmpaddr[63:32],  pmpaddr[31:0],   w);
    wire m2 = entry_match(cfg[20:19], pmpaddr[95:64],  pmpaddr[63:32],  w);
    wire m3 = entry_match(cfg[28:27], pmpaddr[127:96], pmpaddr[95:64],  w);

    // Lowest-numbered matching entry decides. With no match, M-mode is
    // allowed and U-mode is denied (at least one entry is implemented).
    always @(*) begin
        if (priv == `PRIV_M) ok = 1'b1;
        else if (m0) ok = ((cfg[2:0]   & need) == need);
        else if (m1) ok = ((cfg[10:8]  & need) == need);
        else if (m2) ok = ((cfg[18:16] & need) == need);
        else if (m3) ok = ((cfg[26:24] & need) == need);
        else         ok = 1'b0;
    end
endmodule
