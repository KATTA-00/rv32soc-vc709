// Combinational RV32IM + Zicsr + Zifencei decoder.
// Anything not explicitly recognised raises illegal instruction, so the core
// never silently executes reserved encodings.
`include "rv_defs.vh"
module rv_decode (
    input  wire [31:0] instr,
    input  wire [1:0]  priv,
    output reg  [31:0] imm,
    output reg  [3:0]  alu_op,
    output reg         src_a_pc,    // operand A = PC (AUIPC)
    output reg         src_a_zero,  // operand A = 0  (LUI)
    output reg         src_b_imm,   // operand B = immediate
    output reg         uses_rs1,    // used by the load-use hazard check
    output reg         uses_rs2,
    output reg         reg_write,
    output reg         is_branch,
    output reg         is_jal,
    output reg         is_jalr,
    output reg         is_load,
    output reg         is_store,
    output reg         is_mul,
    output reg         is_div,
    output reg         is_csr,
    output reg         is_mret,
    output reg         is_ecall,
    output reg         is_ebreak,
    output reg         is_fencei,
    output reg         illegal
);
    wire [6:0] opcode = instr[6:0];
    wire [2:0] f3     = instr[14:12];
    wire [6:0] f7     = instr[31:25];

    wire [31:0] imm_i = {{20{instr[31]}}, instr[31:20]};
    wire [31:0] imm_s = {{20{instr[31]}}, instr[31:25], instr[11:7]};
    wire [31:0] imm_b = {{19{instr[31]}}, instr[31], instr[7], instr[30:25], instr[11:8], 1'b0};
    wire [31:0] imm_u = {instr[31:12], 12'b0};
    wire [31:0] imm_j = {{11{instr[31]}}, instr[31], instr[19:12], instr[20], instr[30:21], 1'b0};

    always @(*) begin
        imm = 32'b0;      alu_op = `ALU_ADD;
        src_a_pc = 1'b0;  src_a_zero = 1'b0; src_b_imm = 1'b0;
        uses_rs1 = 1'b0;  uses_rs2 = 1'b0;   reg_write = 1'b0;
        is_branch = 1'b0; is_jal = 1'b0;     is_jalr = 1'b0;
        is_load = 1'b0;   is_store = 1'b0;   is_mul = 1'b0;  is_div = 1'b0;
        is_csr = 1'b0;    is_mret = 1'b0;    is_ecall = 1'b0; is_ebreak = 1'b0;
        is_fencei = 1'b0; illegal = 1'b0;

        case (opcode)
        7'b0110111: begin // LUI: rd = 0 + imm
            reg_write = 1'b1; src_a_zero = 1'b1; src_b_imm = 1'b1; imm = imm_u;
        end
        7'b0010111: begin // AUIPC: rd = pc + imm
            reg_write = 1'b1; src_a_pc = 1'b1; src_b_imm = 1'b1; imm = imm_u;
        end
        7'b1101111: begin // JAL
            reg_write = 1'b1; is_jal = 1'b1; imm = imm_j;
        end
        7'b1100111: begin // JALR
            if (f3 != 3'b000) illegal = 1'b1;
            reg_write = 1'b1; is_jalr = 1'b1; uses_rs1 = 1'b1; imm = imm_i;
        end
        7'b1100011: begin // BRANCH
            if (f3 == 3'b010 || f3 == 3'b011) illegal = 1'b1;
            is_branch = 1'b1; uses_rs1 = 1'b1; uses_rs2 = 1'b1; imm = imm_b;
        end
        7'b0000011: begin // LOAD: LB LH LW LBU LHU
            if (f3 == 3'b011 || f3 == 3'b110 || f3 == 3'b111) illegal = 1'b1;
            is_load = 1'b1; reg_write = 1'b1; uses_rs1 = 1'b1; src_b_imm = 1'b1; imm = imm_i;
        end
        7'b0100011: begin // STORE: SB SH SW
            if (f3[2] || f3 == 3'b011) illegal = 1'b1;
            is_store = 1'b1; uses_rs1 = 1'b1; uses_rs2 = 1'b1; src_b_imm = 1'b1; imm = imm_s;
        end
        7'b0010011: begin // OP-IMM
            reg_write = 1'b1; uses_rs1 = 1'b1; src_b_imm = 1'b1; imm = imm_i;
            case (f3)
            3'b000: alu_op = `ALU_ADD;
            3'b010: alu_op = `ALU_SLT;
            3'b011: alu_op = `ALU_SLTU;
            3'b100: alu_op = `ALU_XOR;
            3'b110: alu_op = `ALU_OR;
            3'b111: alu_op = `ALU_AND;
            3'b001: begin alu_op = `ALU_SLL; if (f7 != 7'b0000000) illegal = 1'b1; end
            default: begin // 3'b101
                if (f7 == 7'b0000000)      alu_op = `ALU_SRL;
                else if (f7 == 7'b0100000) alu_op = `ALU_SRA;
                else                       illegal = 1'b1;
            end
            endcase
        end
        7'b0110011: begin // OP and M extension
            reg_write = 1'b1; uses_rs1 = 1'b1; uses_rs2 = 1'b1;
            if (f7 == 7'b0000001) begin
                if (f3[2]) is_div = 1'b1; else is_mul = 1'b1;
            end else if (f7 == 7'b0000000) begin
                case (f3)
                3'b000: alu_op = `ALU_ADD;
                3'b001: alu_op = `ALU_SLL;
                3'b010: alu_op = `ALU_SLT;
                3'b011: alu_op = `ALU_SLTU;
                3'b100: alu_op = `ALU_XOR;
                3'b101: alu_op = `ALU_SRL;
                3'b110: alu_op = `ALU_OR;
                default: alu_op = `ALU_AND;
                endcase
            end else if (f7 == 7'b0100000 && f3 == 3'b000) begin
                alu_op = `ALU_SUB;
            end else if (f7 == 7'b0100000 && f3 == 3'b101) begin
                alu_op = `ALU_SRA;
            end else begin
                illegal = 1'b1;
            end
        end
        7'b0001111: begin // MISC-MEM
            if (f3 == 3'b001)      is_fencei = 1'b1; // refetch after older stores
            else if (f3 != 3'b000) illegal = 1'b1;   // FENCE is a no-op: single in-order hart
        end
        7'b1110011: begin // SYSTEM
            if (f3 == 3'b000) begin
                if (instr == 32'h0000_0073)      is_ecall = 1'b1;
                else if (instr == 32'h0010_0073) is_ebreak = 1'b1;
                else if (instr == 32'h3020_0073) begin
                    if (priv == `PRIV_M) is_mret = 1'b1; else illegal = 1'b1;
                end
                else if (instr == 32'h1050_0073) begin end // WFI: legal no-op (mstatus.TW = 0)
                else illegal = 1'b1;
            end else if (f3 == 3'b100) begin
                illegal = 1'b1;
            end else begin
                // CSRRW/S/C and immediate forms. CSR-level legality
                // (existence, privilege, read-only) is checked in MEM.
                is_csr = 1'b1; reg_write = 1'b1; uses_rs1 = ~f3[2];
            end
        end
        default: illegal = 1'b1;
        endcase

        if (instr[1:0] != 2'b11) illegal = 1'b1; // no C extension
    end
endmodule
