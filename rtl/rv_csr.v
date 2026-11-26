// Machine-mode CSR file, trap entry/return state, counters, interrupts and
// PMP configuration. CSR instructions are executed at the MEM stage, which is
// also the pipeline's commit point, so every CSR side effect is precise.
`include "rv_defs.vh"
module rv_csr (
    input  wire         clk,
    input  wire         rst,
    // CSR instruction access (MEM stage)
    input  wire         acc,         // valid, exception-free CSR instruction in MEM
    input  wire [11:0]  addr,
    input  wire [2:0]   op,          // funct3
    input  wire [31:0]  src,         // rs1 value or zero-extended uimm
    input  wire         src_nz,      // rs1/uimm field != 0 (decides whether S/C write)
    output reg  [31:0]  rdata,
    output wire         illegal,
    // Trap / return (MEM stage)
    input  wire         trap,
    input  wire [31:0]  trap_cause,
    input  wire [31:0]  trap_pc,
    input  wire [31:0]  trap_tval,
    input  wire         mret,
    input  wire         instret_inc,
    // Interrupt sources
    input  wire         irq_soft,
    input  wire         irq_timer,
    input  wire         irq_ext,
    input  wire [63:0]  mtime,
    output wire         irq_pending, // an enabled interrupt should be taken
    output reg  [31:0]  irq_cause,
    // State used elsewhere in the pipeline
    output reg  [1:0]   priv,
    output wire [1:0]   data_priv,   // effective privilege for loads/stores (MPRV)
    output wire [31:0]  mtvec_o,
    output wire [31:0]  mepc_o,
    output wire [31:0]  pmpcfg0_o,
    output wire [127:0] pmpaddr_o
);
    // ---- state -----------------------------------------------------------
    reg        mstatus_mie, mstatus_mpie, mstatus_mprv;
    reg [1:0]  mstatus_mpp;
    reg        mie_msie, mie_mtie, mie_meie;
    reg [31:0] mtvec, mscratch, mepc, mcause, mtval;
    reg [2:0]  mcounteren;
    reg [63:0] mcycle, minstret;
    reg [31:0] pmpcfg0;
    reg [31:0] pmpaddr0, pmpaddr1, pmpaddr2, pmpaddr3;

    assign mtvec_o   = mtvec;
    assign mepc_o    = mepc;
    assign pmpcfg0_o = pmpcfg0;
    assign pmpaddr_o = {pmpaddr3, pmpaddr2, pmpaddr1, pmpaddr0};
    assign data_priv = (priv == `PRIV_M && mstatus_mprv) ? mstatus_mpp : priv;

    wire [31:0] mstatus = {14'b0, mstatus_mprv, 4'b0, mstatus_mpp, 3'b0,
                           mstatus_mpie, 3'b0, mstatus_mie, 3'b0};
    wire [31:0] mie_r   = {20'b0, mie_meie, 3'b0, mie_mtie, 3'b0, mie_msie, 3'b0};
    wire [31:0] mip_r   = {20'b0, irq_ext,  3'b0, irq_timer, 3'b0, irq_soft, 3'b0};
    // misa: MXL=1 (RV32), extensions I, M, U
    localparam [31:0] MISA = 32'h4010_1100;

    // ---- interrupts ------------------------------------------------------
    wire [31:0] pend = mip_r & mie_r;
    assign irq_pending = (pend != 32'b0) && (priv == `PRIV_U || mstatus_mie);
    always @(*) begin // priority MEI > MSI > MTI
        if (pend[11])     irq_cause = 32'h8000_000B;
        else if (pend[3]) irq_cause = 32'h8000_0003;
        else              irq_cause = 32'h8000_0007;
    end

    // ---- read mux and legality ---------------------------------------------
    reg exists;
    reg cnt_gated; // user-mode counter that mcounteren does not enable
    always @(*) begin
        exists = 1'b1; rdata = 32'b0; cnt_gated = 1'b0;
        casez (addr)
        12'h300: rdata = mstatus;
        12'h301: rdata = MISA;
        12'h304: rdata = mie_r;
        12'h305: rdata = mtvec;
        12'h306: rdata = {29'b0, mcounteren};   // HPM3..31 enables are read-only 0
        12'h310: rdata = 32'b0;             // mstatush: all fields zero (little-endian, no S)
        12'h320: rdata = 32'b0;             // mcountinhibit: not implemented, reads 0
        12'h340: rdata = mscratch;
        12'h341: rdata = mepc;
        12'h342: rdata = mcause;
        12'h343: rdata = mtval;
        12'h344: rdata = mip_r;
        12'h3A0: rdata = pmpcfg0;
        12'h3A1, 12'h3A2, 12'h3A3: rdata = 32'b0;   // entries 4..15 absent
        12'h3B0: rdata = pmpaddr0;
        12'h3B1: rdata = pmpaddr1;
        12'h3B2: rdata = pmpaddr2;
        12'h3B3: rdata = pmpaddr3;
        12'h3B4, 12'h3B5, 12'h3B6, 12'h3B7,
        12'h3B8, 12'h3B9, 12'h3BA, 12'h3BB,
        12'h3BC, 12'h3BD, 12'h3BE, 12'h3BF: rdata = 32'b0;
        12'hB00: rdata = mcycle[31:0];
        12'hB02: rdata = minstret[31:0];
        12'hB80: rdata = mcycle[63:32];
        12'hB82: rdata = minstret[63:32];
        12'hC00: begin rdata = mcycle[31:0];    cnt_gated = ~mcounteren[0]; end
        12'hC01: begin rdata = mtime[31:0];     cnt_gated = ~mcounteren[1]; end
        12'hC02: begin rdata = minstret[31:0];  cnt_gated = ~mcounteren[2]; end
        12'hC80: begin rdata = mcycle[63:32];   cnt_gated = ~mcounteren[0]; end
        12'hC81: begin rdata = mtime[63:32];    cnt_gated = ~mcounteren[1]; end
        12'hC82: begin rdata = minstret[63:32]; cnt_gated = ~mcounteren[2]; end
        12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'hF15: rdata = 32'b0; // IDs, hartid 0
        default: begin
            // hpm counters/events 3..31 exist as hard-wired zero
            if ((addr >= 12'hB03 && addr <= 12'hB1F) || (addr >= 12'hB83 && addr <= 12'hB9F) ||
                (addr >= 12'h323 && addr <= 12'h33F))
                rdata = 32'b0;
            else if ((addr >= 12'hC03 && addr <= 12'hC1F) || (addr >= 12'hC83 && addr <= 12'hC9F)) begin
                rdata = 32'b0;
                cnt_gated = 1'b1;   // mcounteren.HPMn are read-only 0: U-mode access traps
            end
            else
                exists = 1'b0;
        end
        endcase
    end

    // CSRRW/CSRRWI always write; S/C forms write only when the rs1/uimm field is non-zero.
    wire writes = (op[1:0] == 2'b01) || src_nz;
    assign illegal = !exists
                  || (priv < addr[9:8])                    // insufficient privilege
                  || (addr[11:10] == 2'b11 && writes)      // read-only CSR
                  || (priv == `PRIV_U && cnt_gated);

    reg [31:0] wval;
    always @(*) begin
        case (op[1:0])
        2'b01:   wval = src;
        2'b10:   wval = rdata | src;
        default: wval = rdata & ~src;
        endcase
    end

    // pmpcfg byte WARL: keep R, W, X, A; L and reserved bits read 0;
    // the reserved combination W=1,R=0 is turned into W=0.
    function [7:0] cfg_legal;
        input [7:0] v;
        begin
            cfg_legal = {3'b000, v[4:3], v[2], v[1] & v[0], v[0]};
        end
    endfunction

    wire do_write = acc && !illegal && writes;

    // ---- sequential --------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            priv <= `PRIV_M;
            mstatus_mie <= 1'b0; mstatus_mpie <= 1'b0; mstatus_mpp <= `PRIV_U; mstatus_mprv <= 1'b0;
            mie_msie <= 1'b0; mie_mtie <= 1'b0; mie_meie <= 1'b0;
            mtvec <= 32'b0; mscratch <= 32'b0; mepc <= 32'b0; mcause <= 32'b0; mtval <= 32'b0;
            mcounteren <= 3'b0;
            mcycle <= 64'b0; minstret <= 64'b0;
            pmpcfg0 <= 32'b0;
            pmpaddr0 <= 32'b0; pmpaddr1 <= 32'b0; pmpaddr2 <= 32'b0; pmpaddr3 <= 32'b0;
        end else begin
            // A write to either half of a counter replaces that cycle's increment.
            if (!(do_write && (addr == 12'hB00 || addr == 12'hB80)))
                mcycle <= mcycle + 64'd1;
            if (instret_inc && !(do_write && (addr == 12'hB02 || addr == 12'hB82)))
                minstret <= minstret + 64'd1;

            if (trap) begin
                mepc   <= trap_pc;
                mcause <= trap_cause;
                mtval  <= trap_tval;
                mstatus_mpie <= mstatus_mie;
                mstatus_mie  <= 1'b0;
                mstatus_mpp  <= priv;
                priv         <= `PRIV_M;
            end else if (mret) begin
                priv         <= mstatus_mpp;
                mstatus_mie  <= mstatus_mpie;
                mstatus_mpie <= 1'b1;
                mstatus_mpp  <= `PRIV_U;
                if (mstatus_mpp != `PRIV_M) mstatus_mprv <= 1'b0;
            end else if (do_write) begin
                case (addr)
                12'h300: begin
                    mstatus_mie  <= wval[3];
                    mstatus_mpie <= wval[7];
                    mstatus_mpp  <= (wval[12:11] == `PRIV_M) ? `PRIV_M : `PRIV_U; // WARL: only M or U
                    mstatus_mprv <= wval[17];
                end
                12'h304: begin mie_msie <= wval[3]; mie_mtie <= wval[7]; mie_meie <= wval[11]; end
                12'h305: mtvec      <= {wval[31:2], 2'b00};  // direct mode only
                12'h306: mcounteren <= wval[2:0];
                12'h340: mscratch   <= wval;
                12'h341: mepc       <= {wval[31:2], 2'b00};  // IALIGN = 32
                12'h342: mcause     <= wval;
                12'h343: mtval      <= wval;
                12'h3A0: pmpcfg0    <= {cfg_legal(wval[31:24]), cfg_legal(wval[23:16]),
                                        cfg_legal(wval[15:8]),  cfg_legal(wval[7:0])};
                12'h3B0: pmpaddr0   <= wval;
                12'h3B1: pmpaddr1   <= wval;
                12'h3B2: pmpaddr2   <= wval;
                12'h3B3: pmpaddr3   <= wval;
                12'hB00: mcycle[31:0]    <= wval;
                12'hB80: mcycle[63:32]   <= wval;
                12'hB02: minstret[31:0]  <= wval;
                12'hB82: minstret[63:32] <= wval;
                default: ;
                endcase
            end
        end
    end
endmodule
