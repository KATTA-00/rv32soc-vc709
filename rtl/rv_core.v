// RV32IM_Zicsr_Zifencei 5-stage in-order pipeline: IF ID EX MEM WB.
//
// Memory timing. Both ports are synchronous-read (FPGA block RAM):
//   * Instruction port: the core presents the *next* PC, so the word for
//     pc_f is on imem_rdata during IF. Holding pc_next = pc_f on a stall
//     re-reads the same word, so no extra holding register is needed.
//   * Data port: the address is presented from EX and the read data returns
//     during MEM. That keeps the classic 1-cycle load-use penalty.
//
// Control flow and hazards:
//   * Forwarding MEM->EX and WB->EX; regfile write-through WB->ID.
//   * Load-use: 1-cycle stall in ID.
//   * Branches/jumps resolve in EX with static not-taken prediction:
//     a taken transfer flushes IF/ID and ID/EX (2-cycle penalty).
//   * DIV/REM hold EX for ~33 cycles; MUL is single-cycle.
//
// Precise traps. Exceptions are recorded with the instruction as it moves
// down the pipe and acted on only at MEM (the commit point). Interrupts are
// attached to the instruction in EX *before* it issues a memory access, so
// a store or an MMIO read with side effects is never half-executed.
// CSR writes, MRET, FENCE.I and traps all flush the younger stages and
// redirect fetch; privilege and PMP changes therefore need no other hazard
// logic.
`include "rv_defs.vh"
module rv_core #(
    parameter [31:0] RESET_VEC = 32'h0000_0000,
    parameter [31:0] RAM_BASE  = 32'h0000_0000,
    parameter [31:0] RAM_SIZE  = 32'h0002_0000
)(
    input  wire        clk,
    input  wire        rst,
    // instruction port
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,
    // data port: request in EX, read data returned in MEM
    output wire        dmem_req,
    output wire        dmem_we,
    output reg  [3:0]  dmem_be,
    output wire [31:0] dmem_addr,
    output reg  [31:0] dmem_wdata,
    input  wire [31:0] dmem_rdata,
    // interrupts and time
    input  wire        irq_soft,
    input  wire        irq_timer,
    input  wire        irq_ext,
    input  wire [63:0] mtime,
    // retirement trace (WB stage), for testbenches only
    output wire        trace_valid,
    output wire [31:0] trace_pc,
    output wire [31:0] trace_instr,
    output wire        trace_wen,
    output wire [4:0]  trace_rd,
    output wire [31:0] trace_wdata
`ifdef RISCV_FORMAL
    // RISC-V Formal Interface: one record per retired (or trapping) instruction
    ,
    output reg         rvfi_valid,
    output reg  [63:0] rvfi_order,
    output reg  [31:0] rvfi_insn,
    output reg         rvfi_trap,
    output reg         rvfi_halt,
    output reg         rvfi_intr,
    output reg  [1:0]  rvfi_mode,
    output reg  [1:0]  rvfi_ixl,
    output reg  [4:0]  rvfi_rs1_addr,
    output reg  [4:0]  rvfi_rs2_addr,
    output reg  [31:0] rvfi_rs1_rdata,
    output reg  [31:0] rvfi_rs2_rdata,
    output reg  [4:0]  rvfi_rd_addr,
    output reg  [31:0] rvfi_rd_wdata,
    output reg  [31:0] rvfi_pc_rdata,
    output reg  [31:0] rvfi_pc_wdata,
    output reg  [31:0] rvfi_mem_addr,
    output reg  [3:0]  rvfi_mem_rmask,
    output reg  [3:0]  rvfi_mem_wmask,
    output reg  [31:0] rvfi_mem_rdata,
    output reg  [31:0] rvfi_mem_wdata
`endif
);
    function in_ram;
        input [31:0] a;
        begin in_ram = (a - RAM_BASE) < RAM_SIZE; end
    endfunction

    // =====================================================================
    // Pipeline control (computed further down)
    // =====================================================================
    wire        flush_mem;        // trap / mret / csr / fence.i at MEM
    wire [31:0] mem_redirect_pc;
    wire        redirect_ex;      // taken branch or jump in EX
    wire [31:0] ex_target;
    wire        stall_ex;         // divider busy
    wire        stall_id;         // load-use hazard

    wire [1:0]  priv, data_priv;
    wire [31:0] pmpcfg0;
    wire [127:0] pmpaddr;

    // =====================================================================
    // IF
    // =====================================================================
    reg  [31:0] pc_f;
    reg  [31:0] pc_next;
    always @(*) begin
        if (rst)              pc_next = RESET_VEC;
        else if (flush_mem)   pc_next = mem_redirect_pc;
        else if (stall_ex)    pc_next = pc_f;
        else if (redirect_ex) pc_next = ex_target;
        else if (stall_id)    pc_next = pc_f;
        else                  pc_next = pc_f + 32'd4;
    end
    assign imem_addr = pc_next;
    always @(posedge clk) pc_f <= pc_next;

    wire f_pmp_ok;
    rv_pmp u_pmp_i (.addr(pc_f), .priv(priv), .need(3'b100),
                    .cfg(pmpcfg0), .pmpaddr(pmpaddr), .ok(f_pmp_ok));
    wire f_fault = !in_ram(pc_f) || !f_pmp_ok;  // instruction access fault

    // IF/ID
    reg        d_valid;
    reg [31:0] d_pc, d_instr;
    reg        d_ffault;
    always @(posedge clk) begin
        if (rst || flush_mem || redirect_ex && !stall_ex) begin
            d_valid <= 1'b0;
        end else if (!(stall_ex || stall_id)) begin
            d_valid  <= 1'b1;
            d_pc     <= pc_f;
            d_instr  <= imem_rdata;
            d_ffault <= f_fault;
        end
    end

    // =====================================================================
    // ID
    // =====================================================================
    wire [31:0] dec_imm;
    wire [3:0]  dec_alu_op;
    wire dec_src_a_pc, dec_src_a_zero, dec_src_b_imm, dec_uses_rs1, dec_uses_rs2, dec_reg_write;
    wire dec_is_branch, dec_is_jal, dec_is_jalr, dec_is_load, dec_is_store, dec_is_mul, dec_is_div;
    wire dec_is_csr, dec_is_mret, dec_is_ecall, dec_is_ebreak, dec_is_fencei, dec_illegal;

    rv_decode u_dec (
        .instr(d_instr), .priv(priv), .imm(dec_imm), .alu_op(dec_alu_op),
        .src_a_pc(dec_src_a_pc), .src_a_zero(dec_src_a_zero), .src_b_imm(dec_src_b_imm),
        .uses_rs1(dec_uses_rs1), .uses_rs2(dec_uses_rs2), .reg_write(dec_reg_write),
        .is_branch(dec_is_branch), .is_jal(dec_is_jal), .is_jalr(dec_is_jalr),
        .is_load(dec_is_load), .is_store(dec_is_store), .is_mul(dec_is_mul), .is_div(dec_is_div),
        .is_csr(dec_is_csr), .is_mret(dec_is_mret), .is_ecall(dec_is_ecall),
        .is_ebreak(dec_is_ebreak), .is_fencei(dec_is_fencei), .illegal(dec_illegal));

    wire [4:0] d_rs1 = d_instr[19:15];
    wire [4:0] d_rs2 = d_instr[24:20];
    wire [4:0] d_rd  = d_instr[11:7];

    // Register file: 2 asynchronous read ports, 1 write port (WB).
    reg  [31:0] rf [0:31];
    wire        w_wen;
    wire [4:0]  w_rd_w;
    wire [31:0] w_result_w;
    wire [31:0] d_rs1_val = (d_rs1 == 5'd0) ? 32'b0 :
                            (w_wen && w_rd_w == d_rs1) ? w_result_w : rf[d_rs1];
    wire [31:0] d_rs2_val = (d_rs2 == 5'd0) ? 32'b0 :
                            (w_wen && w_rd_w == d_rs2) ? w_result_w : rf[d_rs2];

    // Exceptions detected up to ID, in priority order.
    reg        d_exc;
    reg [31:0] d_cause, d_tval;
    always @(*) begin
        d_exc = 1'b1; d_cause = 32'd0; d_tval = 32'd0;
        if (d_ffault)           begin d_cause = 32'd1; d_tval = d_pc;    end // instr access fault
        else if (dec_illegal)   begin d_cause = 32'd2; d_tval = d_instr; end
        else if (dec_is_ebreak) begin d_cause = 32'd3; d_tval = d_pc;    end
        else if (dec_is_ecall)  begin d_cause = (priv == `PRIV_M) ? 32'd11 : 32'd8; end
        else                    d_exc = 1'b0;
    end

    // ID/EX
    reg        e_valid;
    reg [31:0] e_pc, e_instr, e_imm, e_rs1_val, e_rs2_val;
    reg [4:0]  e_rs1, e_rs2, e_rd;
    reg [3:0]  e_alu_op;
    reg        e_src_a_pc, e_src_a_zero, e_src_b_imm, e_reg_write;
    reg        e_is_branch, e_is_jal, e_is_jalr, e_is_load, e_is_store, e_is_mul, e_is_div;
    reg        e_is_csr, e_is_mret, e_is_fencei;
    reg        e_exc;
    reg [31:0] e_cause, e_tval;
    wire [31:0] fwd_a, fwd_b;

    // Load-use hazard: the loaded value is only available from WB.
    assign stall_id = d_valid && e_valid && e_is_load && (e_rd != 5'd0) &&
                      ((dec_uses_rs1 && e_rd == d_rs1) || (dec_uses_rs2 && e_rd == d_rs2));

    always @(posedge clk) begin
        if (rst || flush_mem) begin
            e_valid <= 1'b0;
        end else if (stall_ex) begin
            // Holding in EX: keep operands current, because the forwarding
            // sources they came from keep moving down the pipe.
            e_rs1_val <= fwd_a;
            e_rs2_val <= fwd_b;
        end else if (redirect_ex || stall_id) begin
            e_valid <= 1'b0;
        end else begin
            e_valid      <= d_valid;
            e_pc         <= d_pc;
            e_instr      <= d_instr;
            e_imm        <= dec_imm;
            e_rs1        <= d_rs1;
            e_rs2        <= d_rs2;
            e_rd         <= d_rd;
            e_rs1_val    <= d_rs1_val;
            e_rs2_val    <= d_rs2_val;
            e_alu_op     <= dec_alu_op;
            e_src_a_pc   <= dec_src_a_pc;
            e_src_a_zero <= dec_src_a_zero;
            e_src_b_imm  <= dec_src_b_imm;
            e_reg_write  <= dec_reg_write && !d_exc;
            e_is_branch  <= dec_is_branch && !d_exc;
            e_is_jal     <= dec_is_jal    && !d_exc;
            e_is_jalr    <= dec_is_jalr   && !d_exc;
            e_is_load    <= dec_is_load   && !d_exc;
            e_is_store   <= dec_is_store  && !d_exc;
            e_is_mul     <= dec_is_mul    && !d_exc;
            e_is_div     <= dec_is_div    && !d_exc;
            e_is_csr     <= dec_is_csr    && !d_exc;
            e_is_mret    <= dec_is_mret   && !d_exc;
            e_is_fencei  <= dec_is_fencei && !d_exc;
            e_exc        <= d_exc;
            e_cause      <= d_cause;
            e_tval       <= d_tval;
        end
    end

    // =====================================================================
    // EX
    // =====================================================================
    // MEM-stage state needed for forwarding (declared here, driven below)
    reg        m_valid, m_reg_write, m_is_load;
    reg [4:0]  m_rd;
    reg [31:0] m_result;
    reg        w_valid, w_reg_write;
    reg [4:0]  w_rd;
    reg [31:0] w_result;

    // A load in MEM never needs forwarding to EX: the load-use stall makes
    // the consumer wait until the load is in WB.
    wire fa_mem = m_valid && m_reg_write && !m_is_load && m_rd != 5'd0 && m_rd == e_rs1;
    wire fa_wb  = w_valid && w_reg_write && w_rd != 5'd0 && w_rd == e_rs1;
    wire fb_mem = m_valid && m_reg_write && !m_is_load && m_rd != 5'd0 && m_rd == e_rs2;
    wire fb_wb  = w_valid && w_reg_write && w_rd != 5'd0 && w_rd == e_rs2;
    assign fwd_a = fa_mem ? m_result : fa_wb ? w_result : e_rs1_val;
    assign fwd_b = fb_mem ? m_result : fb_wb ? w_result : e_rs2_val;

    // ALU
    wire [31:0] op_a = e_src_a_zero ? 32'b0 : e_src_a_pc ? e_pc : fwd_a;
    wire [31:0] op_b = e_src_b_imm ? e_imm : fwd_b;
    wire [4:0]  shamt = op_b[4:0];
    reg  [31:0] alu_y;
    always @(*) begin
        case (e_alu_op)
        `ALU_ADD:  alu_y = op_a + op_b;
        `ALU_SUB:  alu_y = op_a - op_b;
        `ALU_SLL:  alu_y = op_a << shamt;
        `ALU_SLT:  alu_y = {31'b0, $signed(op_a) < $signed(op_b)};
        `ALU_SLTU: alu_y = {31'b0, op_a < op_b};
        `ALU_XOR:  alu_y = op_a ^ op_b;
        `ALU_SRL:  alu_y = op_a >> shamt;
        `ALU_SRA:  alu_y = $signed(op_a) >>> shamt;
        `ALU_OR:   alu_y = op_a | op_b;
        default:   alu_y = op_a & op_b;
        endcase
    end

    // Branch / jump resolution
    wire [2:0] e_f3 = e_instr[14:12];
    reg br_cond;
    always @(*) begin
        case (e_f3)
        3'b000:  br_cond = (fwd_a == fwd_b);
        3'b001:  br_cond = (fwd_a != fwd_b);
        3'b100:  br_cond = ($signed(fwd_a) <  $signed(fwd_b));
        3'b101:  br_cond = ($signed(fwd_a) >= $signed(fwd_b));
        3'b110:  br_cond = (fwd_a <  fwd_b);
        default: br_cond = (fwd_a >= fwd_b);
        endcase
    end
    wire        br_taken  = e_is_jal || e_is_jalr || (e_is_branch && br_cond);
    wire [31:0] jalr_sum  = fwd_a + e_imm;
    assign      ex_target = e_is_jalr ? {jalr_sum[31:1], 1'b0} : (e_pc + e_imm);

    // Multiplier: one 33x33 signed product covers MUL/MULH/MULHSU/MULHU.
    wire        mul_a_signed = (e_f3 == 3'b001) || (e_f3 == 3'b010);
    wire        mul_b_signed = (e_f3 == 3'b001);
    wire signed [32:0] mul_a = {mul_a_signed & fwd_a[31], fwd_a};
    wire signed [32:0] mul_b = {mul_b_signed & fwd_b[31], fwd_b};
    wire signed [65:0] mul_p = mul_a * mul_b;
`ifdef RISCV_FORMAL_ALTOPS
    // riscv-formal stand-in arithmetic (same functions as the spec models):
    // proves routing, forwarding and writeback of M-extension results without
    // bit-blasting a 33x33 multiplier. The real arithmetic is checked separately.
    reg [31:0] mul_y;
    always @(*) case (e_f3[1:0])
        2'b00:   mul_y = (fwd_a + fwd_b) ^ 32'h5876063e;  // MUL
        2'b01:   mul_y = (fwd_a + fwd_b) ^ 32'hf6583fb7;  // MULH
        2'b10:   mul_y = (fwd_a - fwd_b) ^ 32'hecfbe137;  // MULHSU (spec uses minus)
        default: mul_y = (fwd_a + fwd_b) ^ 32'h949ce5e8;  // MULHU
    endcase
`else
    wire [31:0] mul_y = (e_f3 == 3'b000) ? mul_p[31:0] : mul_p[63:32];
`endif

    // Divider
    wire        irq_pending;
    wire [31:0] irq_cause;
    wire        irq_take_ex = e_valid && irq_pending;
    wire        div_done;
    wire [31:0] div_y;
    wire        div_req = e_valid && e_is_div && !e_exc && !irq_take_ex && !flush_mem;
    rv_div u_div (.clk(clk), .rst(rst), .req(div_req), .op(e_f3[1:0]),
                  .a(fwd_a), .b(fwd_b), .done(div_done), .result(div_y));

    // Data address checks
    wire [31:0] e_addr = alu_y;     // rs1 + imm for loads and stores
    reg  ls_misaligned;
    always @(*) begin
        case (e_f3[1:0])
        2'b00:   ls_misaligned = 1'b0;
        2'b01:   ls_misaligned = e_addr[0];
        default: ls_misaligned = (e_addr[1:0] != 2'b00);
        endcase
    end
    wire d_pmp_ok;
    rv_pmp u_pmp_d (.addr(e_addr), .priv(data_priv), .need(e_is_store ? 3'b010 : 3'b001),
                    .cfg(pmpcfg0), .pmpaddr(pmpaddr), .ok(d_pmp_ok));
    wire ls_access_ok = (in_ram(e_addr) || `MAP_IS_MMIO(e_addr)) && d_pmp_ok;

    // Exceptions detected in EX. An interrupt takes precedence: the
    // instruction is cancelled and will be re-executed after the handler.
    reg        ex_exc;
    reg [31:0] ex_cause, ex_tval;
    always @(*) begin
        ex_exc = e_exc; ex_cause = e_cause; ex_tval = e_tval;
        if (irq_take_ex) begin
            ex_exc = 1'b1; ex_cause = irq_cause; ex_tval = 32'b0;
        end else if (!e_exc) begin
            if (br_taken && ex_target[1]) begin
                ex_exc = 1'b1; ex_cause = 32'd0; ex_tval = ex_target;   // instr addr misaligned
            end else if (e_is_load && ls_misaligned) begin
                ex_exc = 1'b1; ex_cause = 32'd4; ex_tval = e_addr;
            end else if (e_is_load && !ls_access_ok) begin
                ex_exc = 1'b1; ex_cause = 32'd5; ex_tval = e_addr;
            end else if (e_is_store && ls_misaligned) begin
                ex_exc = 1'b1; ex_cause = 32'd6; ex_tval = e_addr;
            end else if (e_is_store && !ls_access_ok) begin
                ex_exc = 1'b1; ex_cause = 32'd7; ex_tval = e_addr;
            end
        end
    end

    assign redirect_ex = e_valid && br_taken && !ex_exc;
    assign stall_ex    = div_req && !div_done;

    // Data memory request. Issued only for an instruction that will commit
    // unless something older traps, and an older trap is exactly flush_mem.
    assign dmem_req  = e_valid && (e_is_load || e_is_store) && !ex_exc && !flush_mem;
    assign dmem_we   = e_is_store;
    assign dmem_addr = {e_addr[31:2], 2'b00};
    always @(*) begin
        case (e_f3[1:0])
        2'b00:   begin dmem_be = 4'b0001 << e_addr[1:0];       dmem_wdata = {4{fwd_b[7:0]}};  end
        2'b01:   begin dmem_be = {e_addr[1], e_addr[1], ~e_addr[1], ~e_addr[1]};
                       dmem_wdata = {2{fwd_b[15:0]}}; end
        default: begin dmem_be = 4'b1111;                       dmem_wdata = fwd_b;            end
        endcase
    end

    wire [31:0] ex_result = (e_is_jal || e_is_jalr) ? e_pc + 32'd4 :
                            e_is_mul ? mul_y :
                            e_is_div ? div_y : alu_y;

    // EX/MEM
    reg [31:0] m_pc, m_instr, m_tval, m_cause, m_csr_src;
    reg [2:0]  m_f3;
    reg [1:0]  m_addr_lo;
    reg        m_exc, m_is_csr, m_is_mret, m_is_fencei;
    always @(posedge clk) begin
        if (rst || flush_mem || stall_ex) begin
            m_valid <= 1'b0;                 // stall_ex inserts a bubble
        end else begin
            m_valid     <= e_valid;
            m_pc        <= e_pc;
            m_instr     <= e_instr;
            m_rd        <= e_rd;
            m_f3        <= e_f3;
            m_addr_lo   <= e_addr[1:0];
            m_result    <= ex_result;
            m_reg_write <= e_reg_write && !ex_exc;
            m_is_load   <= e_is_load   && !ex_exc;
            m_is_csr    <= e_is_csr    && !ex_exc;
            m_is_mret   <= e_is_mret   && !ex_exc;
            m_is_fencei <= e_is_fencei && !ex_exc;
            m_csr_src   <= e_instr[14] ? {27'b0, e_instr[19:15]} : fwd_a;
            m_exc       <= ex_exc;
            m_cause     <= ex_cause;
            m_tval      <= ex_tval;
        end
    end

    // =====================================================================
    // MEM (commit point)
    // =====================================================================
    // Load data alignment and extension
    wire [31:0] ld_shift = dmem_rdata >> {m_addr_lo, 3'b000};
    reg  [31:0] ld_data;
    always @(*) begin
        case (m_f3)
        3'b000:  ld_data = {{24{ld_shift[7]}},  ld_shift[7:0]};
        3'b001:  ld_data = {{16{ld_shift[15]}}, ld_shift[15:0]};
        3'b100:  ld_data = {24'b0, ld_shift[7:0]};
        3'b101:  ld_data = {16'b0, ld_shift[15:0]};
        default: ld_data = dmem_rdata;
        endcase
    end

    wire        csr_acc = m_valid && !m_exc && m_is_csr;
    wire [31:0] csr_rdata;
    wire        csr_illegal;
    wire        mem_trap = m_valid && (m_exc || (m_is_csr && csr_illegal));
    wire        mem_mret = m_valid && !m_exc && m_is_mret;
    wire        mem_refetch = m_valid && !m_exc && ((m_is_csr && !csr_illegal) || m_is_fencei);
    wire [31:0] mtvec, mepc;

    assign flush_mem       = mem_trap || mem_mret || mem_refetch;
    assign mem_redirect_pc = mem_trap ? mtvec : mem_mret ? mepc : (m_pc + 32'd4);

    rv_csr u_csr (
        .clk(clk), .rst(rst),
        .acc(csr_acc), .addr(m_instr[31:20]), .op(m_f3), .src(m_csr_src),
        .src_nz(m_instr[19:15] != 5'd0), .rdata(csr_rdata), .illegal(csr_illegal),
        .trap(mem_trap), .trap_cause(m_exc ? m_cause : 32'd2), .trap_pc(m_pc),
        .trap_tval(m_exc ? m_tval : m_instr),
        .mret(mem_mret), .instret_inc(m_valid && !mem_trap),
        .irq_soft(irq_soft), .irq_timer(irq_timer), .irq_ext(irq_ext), .mtime(mtime),
        .irq_pending(irq_pending), .irq_cause(irq_cause),
        .priv(priv), .data_priv(data_priv), .mtvec_o(mtvec), .mepc_o(mepc),
        .pmpcfg0_o(pmpcfg0), .pmpaddr_o(pmpaddr));

    wire [31:0] mem_wb_value = m_is_load ? ld_data : m_is_csr ? csr_rdata : m_result;

    // MEM/WB
    reg [31:0] w_pc, w_instr;
    always @(posedge clk) begin
        if (rst) begin
            w_valid <= 1'b0;
            w_reg_write <= 1'b0;
        end else begin
            w_valid     <= m_valid && !mem_trap;
            w_reg_write <= m_valid && m_reg_write && !mem_trap;
            w_rd        <= m_rd;
            w_pc        <= m_pc;
            w_instr     <= m_instr;
            w_result    <= mem_wb_value;
        end
    end

    // =====================================================================
    // WB
    // =====================================================================
    assign w_wen      = w_valid && w_reg_write && (w_rd != 5'd0);
    assign w_rd_w     = w_rd;
    assign w_result_w = w_result;
    always @(posedge clk) begin
        if (w_wen) rf[w_rd] <= w_result;
    end

`ifdef RISCV_FORMAL
    // =====================================================================
    // RVFI. Side-band copies of what each instruction actually used, carried
    // alongside the pipeline and reported when it commits at MEM. An
    // instruction cancelled by an interrupt is not reported (it re-executes);
    // the first instruction of the interrupt handler gets rvfi_intr instead.
    // =====================================================================
    reg e_uses_rs1, e_uses_rs2;
    always @(posedge clk)
        if (!(rst || flush_mem || stall_ex || redirect_ex || stall_id)) begin
            e_uses_rs1 <= dec_uses_rs1;
            e_uses_rs2 <= dec_uses_rs2;
        end

    reg [4:0]  m_fv_rs1_addr, m_fv_rs2_addr;
    reg [31:0] m_fv_rs1_rdata, m_fv_rs2_rdata, m_fv_npc, m_fv_mem_addr, m_fv_mem_wdata;
    reg [3:0]  m_fv_be;
    reg        m_fv_store;
    always @(posedge clk)
        if (!(rst || flush_mem || stall_ex)) begin
            // Operands are reported even if EX raises an exception (misaligned
            // target, misaligned/unmapped access): the spec needs them to decide
            // that the trap is correct. Exceptions from IF/ID read no registers.
            m_fv_rs1_addr  <= (e_uses_rs1 && !e_exc) ? e_rs1 : 5'd0;
            m_fv_rs2_addr  <= (e_uses_rs2 && !e_exc) ? e_rs2 : 5'd0;
            m_fv_rs1_rdata <= (e_uses_rs1 && !e_exc && e_rs1 != 5'd0) ? fwd_a : 32'd0;
            m_fv_rs2_rdata <= (e_uses_rs2 && !e_exc && e_rs2 != 5'd0) ? fwd_b : 32'd0;
            m_fv_npc       <= br_taken ? ex_target : e_pc + 32'd4;
            m_fv_mem_addr  <= dmem_addr;
            m_fv_mem_wdata <= dmem_wdata;
            m_fv_be        <= dmem_be;
            m_fv_store     <= e_is_store && !ex_exc;
        end

    wire mem_irq_trap = mem_trap && m_exc && m_cause[31];
    wire fv_retire    = m_valid && !mem_irq_trap;
    wire fv_rd_we     = m_valid && m_reg_write && !mem_trap && m_rd != 5'd0;
    wire fv_load      = m_is_load && !mem_trap;
    wire fv_store     = m_fv_store && !mem_trap;
    reg  [63:0] fv_count;
    reg         fv_intr_next;
    always @(posedge clk) begin
        if (rst) begin
            rvfi_valid <= 1'b0; fv_count <= 64'd0; fv_intr_next <= 1'b0;
        end else begin
            rvfi_valid <= fv_retire;
            if (fv_retire) begin
                fv_count       <= fv_count + 64'd1;
                fv_intr_next   <= 1'b0;
                rvfi_order     <= fv_count;
                rvfi_insn      <= m_instr;
                rvfi_trap      <= mem_trap;
                rvfi_halt      <= 1'b0;
                rvfi_intr      <= fv_intr_next;
                rvfi_mode      <= priv;
                rvfi_ixl       <= 2'd1;
                rvfi_rs1_addr  <= m_fv_rs1_addr;
                rvfi_rs2_addr  <= m_fv_rs2_addr;
                rvfi_rs1_rdata <= m_fv_rs1_rdata;
                rvfi_rs2_rdata <= m_fv_rs2_rdata;
                rvfi_rd_addr   <= fv_rd_we ? m_rd : 5'd0;
                rvfi_rd_wdata  <= fv_rd_we ? mem_wb_value : 32'd0;
                rvfi_pc_rdata  <= m_pc;
                rvfi_pc_wdata  <= mem_trap ? mtvec : mem_mret ? mepc : m_fv_npc;
                rvfi_mem_addr  <= m_fv_mem_addr;
                rvfi_mem_rmask <= fv_load  ? m_fv_be : 4'b0;
                rvfi_mem_wmask <= fv_store ? m_fv_be : 4'b0;
                rvfi_mem_rdata <= fv_load  ? dmem_rdata : 32'd0;
                rvfi_mem_wdata <= fv_store ? m_fv_mem_wdata : 32'd0;
            end
            if (mem_irq_trap) fv_intr_next <= 1'b1;
        end
    end
`endif

    assign trace_valid = w_valid;
    assign trace_pc    = w_pc;
    assign trace_instr = w_instr;
    assign trace_wen   = w_wen;
    assign trace_rd    = w_rd;
    assign trace_wdata = w_result;
endmodule
