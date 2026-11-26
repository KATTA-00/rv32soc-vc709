// Board-level test of vc707_top: 200 MHz differential clock, CPU_RESET button,
// and a PC-side UART at exactly 115200 baud (not 50 MHz/434), so the FPGA's
// 0.006 % baud error is exercised in both directions.
`timescale 1ns/1ps
module tb_vc707;
    reg clk = 0;
    always #2.5 clk = ~clk;                       // 200 MHz
    reg cpu_reset = 1'b1;
    reg rxd = 1'b1;
    wire txd;
    wire [7:0] led;
    vc707_top dut (.sysclk_p(clk), .sysclk_n(~clk), .cpu_reset(cpu_reset),
                   .uart_rxd(rxd), .uart_txd(txd), .led(led));

    localparam real BIT = 1.0e9 / 115200.0;       // 8680.56 ns

    reg [7:0] c, last = 0;
    reg prompt = 0;
    integer banners = 0, errors = 0, frame_errors = 0, i;
    reg [8*16-1:0] tail = 0;                      // last 16 received characters
    always begin                                  // PC receiver
        @(negedge txd); #(BIT / 2);
        for (i = 0; i < 8; i = i + 1) begin #(BIT); c[i] = txd; end
        #(BIT);
        if (txd !== 1'b1) begin frame_errors = frame_errors + 1; $display("\n[tb] framing error"); end
        if (c != 8'h0D) $write("%c", c);
        $fflush;
        tail = {tail[8*15-1:0], c};
        if (last == "$" && c == " ") prompt = 1;
        if (tail[8*7-1:0] == "booting") banners = banners + 1;
        last = c;
    end

    task send(input [7:0] b);                     // PC transmitter
        integer k;
        begin
            rxd = 0; #(BIT);
            for (k = 0; k < 8; k = k + 1) begin rxd = b[k]; #(BIT); end
            rxd = 1; #(BIT);
        end
    endtask
    task type_line(input [8*32-1:0] s);
        integer k;
        begin
            wait (prompt); prompt = 0;
            for (k = 31; k >= 0; k = k - 1) if (s[k*8 +: 8] != 0) send(s[k*8 +: 8]);
            send(8'h0D);                          // a terminal's Enter key sends CR
        end
    endtask
    task check_that(input cond, input [8*48-1:0] what);
        begin
            if (cond) $display("\n[tb] ok: %0s", what);
            else begin errors = errors + 1; $display("\n[tb] FAIL: %0s", what); end
        end
    endtask

    realtime t0, t1;
    initial begin
        #200 cpu_reset = 1'b0;
        @(posedge dut.clk50); t0 = $realtime; @(posedge dut.clk50); t1 = $realtime;
        check_that(t1 - t0 == 20.0, "core clock period is 20 ns (50 MHz)");
        wait (dut.rst_sr[3] == 1'b0);
        check_that(dut.locked == 1'b1, "reset released only after MMCM lock");
        type_line("hello vc707");
        type_line("uptime");
        wait (prompt);
        check_that(led == 8'd0, "LEDs read 0 before one second");
        // just past one second (polled: some simulators, e.g. xsim, never
        // re-evaluate a bare wait() on $realtime since it is not a signal)
        while ($realtime < 1.02e9) @(posedge clk);
        check_that(led == 8'd1, "LEDs count seconds (1 after 1 s)");
        prompt = 1;
        type_line("ps");
        wait (prompt);
        check_that(banners == 1, "one boot so far");
        cpu_reset = 1'b1; #1000 cpu_reset = 1'b0; // press and release CPU_RESET
        prompt = 0;
        wait (prompt);
        check_that(banners == 2, "CPU_RESET reboots rvOS");
        check_that(led == 8'd0, "LEDs restart from 0 after reset");
        prompt = 1;
        type_line("ps");
        wait (prompt);
        check_that(frame_errors == 0, "no UART framing errors");
        $display("[tb] %0s", errors ? "FAIL" : "PASS");
        $finish;
    end
    initial begin #3.0e9 $display("\n[tb] TIMEOUT -> FAIL"); $finish; end
endmodule
