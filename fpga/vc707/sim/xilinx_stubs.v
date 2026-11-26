// Behavioural stand-ins for the three Xilinx primitives used by vc707_top,
// for simulation without Vivado's UNISIM library. They model only what the
// design relies on: clock frequency, LOCKED and reset behaviour.
`timescale 1ns/1ps
module IBUFDS (input I, input IB, output O);
    assign O = I;
endmodule

module BUFG (input I, output O);
    assign O = I;
endmodule

module MMCME2_BASE #(
    parameter real    CLKIN1_PERIOD    = 5.0,
    parameter integer DIVCLK_DIVIDE    = 1,
    parameter real    CLKFBOUT_MULT_F  = 5.0,
    parameter real    CLKOUT0_DIVIDE_F = 20.0
)(
    input  CLKIN1, input CLKFBIN, input RST, input PWRDWN,
    output CLKFBOUT,
    output reg CLKOUT0 = 1'b0,
    output reg LOCKED  = 1'b0
);
    // fout = fin * MULT / (DIVCLK * DIV0): the input-to-output period ratio
    // must be an even integer for this simple divider model.
    localparam real    RATIO_R = CLKOUT0_DIVIDE_F * DIVCLK_DIVIDE / CLKFBOUT_MULT_F;
    localparam integer RATIO   = $rtoi(RATIO_R);
    localparam real    VCO_MHZ = 1000.0 / CLKIN1_PERIOD * CLKFBOUT_MULT_F / DIVCLK_DIVIDE;
    initial begin
        if (RATIO_R != RATIO || RATIO % 2) $fatal(1, "MMCM stub: ratio %f not an even integer", RATIO_R);
        // 7-series MMCM VCO range for -2 speed grade is 600-1440 MHz (DS183; verify for your part)
        if (VCO_MHZ < 600.0 || VCO_MHZ > 1440.0) $fatal(1, "MMCM stub: VCO %f MHz out of range", VCO_MHZ);
        $display("[mmcm] fin=%0.1f MHz VCO=%0.1f MHz fout=%0.3f MHz", 1000.0 / CLKIN1_PERIOD, VCO_MHZ,
                 1000.0 / CLKIN1_PERIOD / RATIO_R);
    end
    assign CLKFBOUT = CLKIN1;
    integer cnt = 0, lock_cnt = 0;
    // Counting both input edges: toggling every RATIO edges gives an output
    // period of RATIO input periods.
    always @(posedge CLKIN1 or negedge CLKIN1) begin
        if (cnt == RATIO - 1) begin cnt <= 0; CLKOUT0 <= ~CLKOUT0; end
        else cnt <= cnt + 1;
    end
    always @(posedge CLKIN1 or posedge RST) begin
        if (RST) begin LOCKED <= 1'b0; lock_cnt <= 0; end
        else if (lock_cnt < 100) lock_cnt <= lock_cnt + 1;
        else LOCKED <= 1'b1;
    end
endmodule
