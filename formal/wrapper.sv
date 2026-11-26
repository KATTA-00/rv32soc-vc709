// riscv-formal wrapper for rv_core. All inputs are unconstrained except that
// the solver may not feed MRET or writes to mstatus. That keeps the core in
// M-mode with mstatus.MIE = 0: privilege-dependent behaviour (PMP, U-mode) and
// interrupts are outside the ISA spec models, and are covered by simulation.
module rvfi_wrapper (
    input clock,
    input reset,
    `RVFI_OUTPUTS
);
    (* keep *) `rvformal_rand_reg [31:0] imem_rdata;
    (* keep *) `rvformal_rand_reg [31:0] dmem_rdata;
    (* keep *) `rvformal_rand_reg        irq_soft, irq_timer, irq_ext;
    (* keep *) `rvformal_rand_reg [63:0] mtime;

    (* keep *) wire [31:0] imem_addr, dmem_addr, dmem_wdata;
    (* keep *) wire        dmem_req, dmem_we;
    (* keep *) wire [3:0]  dmem_be;

    rv_core uut (
        .clk(clock), .rst(reset),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_req(dmem_req), .dmem_we(dmem_we), .dmem_be(dmem_be),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_rdata(dmem_rdata),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .irq_ext(irq_ext), .mtime(mtime),
        .trace_valid(), .trace_pc(), .trace_instr(), .trace_wen(), .trace_rd(), .trace_wdata(),
        `RVFI_CONN
    );

    wire is_csr_insn = imem_rdata[6:0] == 7'b1110011 && imem_rdata[14:12] != 3'b000
                                                     && imem_rdata[14:12] != 3'b100;
    always @* begin
        assume (imem_rdata != 32'h3020_0073);                       // no MRET
        assume (!(is_csr_insn && imem_rdata[31:20] == 12'h300));    // no mstatus access
    end
endmodule
