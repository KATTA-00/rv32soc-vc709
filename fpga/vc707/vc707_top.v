// VC707 top level: 200 MHz LVDS oscillator -> MMCM -> 50 MHz core clock.
// UART goes to the on-board CP2103 USB-UART (115200 8N1); the 8 user LEDs
// show whatever the kernel writes to GPIO (seconds since boot).
module vc707_top (
    input  wire       sysclk_p,
    input  wire       sysclk_n,
    input  wire       cpu_reset,   // CPU_RESET push button, active high
    input  wire       uart_rxd,    // from CP2103
    output wire       uart_txd,    // to CP2103
    output wire [7:0] led
);
    wire clk200, clk50_mmcm, clk50, clkfb, locked;

    IBUFDS u_ibufds (.I(sysclk_p), .IB(sysclk_n), .O(clk200));

    // VCO = 200 MHz * 5 = 1000 MHz; CLKOUT0 = 1000 / 20 = 50 MHz.
    MMCME2_BASE #(
        .CLKIN1_PERIOD(5.0),
        .DIVCLK_DIVIDE(1),
        .CLKFBOUT_MULT_F(5.0),
        .CLKOUT0_DIVIDE_F(20.0)
    ) u_mmcm (
        .CLKIN1(clk200), .CLKFBIN(clkfb), .CLKFBOUT(clkfb),
        .CLKOUT0(clk50_mmcm), .LOCKED(locked),
        .RST(cpu_reset), .PWRDWN(1'b0));

    BUFG u_bufg (.I(clk50_mmcm), .O(clk50));

    // Reset: asserted asynchronously while the MMCM is unlocked (which the
    // button also forces), released synchronously after 4 clean clocks.
    (* ASYNC_REG = "TRUE" *) reg [3:0] rst_sr = 4'hF;
    always @(posedge clk50 or negedge locked)
        if (!locked) rst_sr <= 4'hF;
        else         rst_sr <= {rst_sr[2:0], 1'b0};

    soc_top #(
        .RAM_BYTES(131072),
        .MEMFILE("firmware.mem"),
        .CLKS_PER_BIT(434)             // 50 MHz / 434 = 115207 baud (+0.006 %)
    ) u_soc (
        .clk(clk50), .rst(rst_sr[3]),
        .uart_txd(uart_txd), .uart_rxd(uart_rxd),
        .gpio_o(led), .halt_valid(), .halt_code());
endmodule
