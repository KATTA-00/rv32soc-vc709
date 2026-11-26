// Unit test for rtl/uart.v. Self-checking; prints PASS/FAIL per check.
`timescale 1ns/1ps
module uart_tb;
    localparam CPB = 8;                       // clocks per bit
    reg clk = 0, rst = 1;
    always #5 clk = ~clk;
    reg req = 0, we = 0;
    reg [3:0] addr = 0;
    reg [31:0] wdata = 0;
    wire [31:0] rdata;
    wire txd, irq;
    reg rxd = 1;
    uart #(.CLKS_PER_BIT(CPB)) uut (.clk(clk), .rst(rst), .req(req), .we(we), .addr(addr),
        .wdata(wdata), .rdata(rdata), .txd(txd), .rxd(rxd), .irq(irq));

`ifdef COVERAGE
    import "DPI-C" function void cov_write();
    final cov_write();
`endif
    integer errors = 0, checks = 0;
    task check(input cond, input [8*64-1:0] what);
        begin
            checks = checks + 1;
            if (!cond) begin errors = errors + 1; $display("FAIL: %0s", what); end
        end
    endtask

    // bus access: one-cycle request, read data registered (valid after the edge)
    task bus_write(input [3:0] a, input [31:0] d);
        begin @(negedge clk); req = 1; we = 1; addr = a; wdata = d; @(negedge clk); req = 0; we = 0; end
    endtask
    reg [31:0] rd_val;
    task bus_read(input [3:0] a);
        begin @(negedge clk); req = 1; we = 0; addr = a; @(negedge clk); req = 0; rd_val = rdata; end
    endtask

    // drive one serial frame into rxd; stop_ok=0 sends a low stop bit
    task send(input [7:0] b, input stop_ok);
        integer k;
        begin
            rxd = 0; repeat (CPB) @(posedge clk);
            for (k = 0; k < 8; k = k + 1) begin rxd = b[k]; repeat (CPB) @(posedge clk); end
            rxd = stop_ok; repeat (CPB) @(posedge clk);
            rxd = 1; repeat (2 * CPB) @(posedge clk);
        end
    endtask

    // TX monitor: decodes every frame on txd into tx_log, from time zero, so
    // no frame can be missed while the stimulus is busy elsewhere.
    reg [7:0] tx_log [0:63];
    integer tx_n = 0, tx_bad = 0;
    reg [7:0] f;
    integer k;
    always begin
        @(negedge txd); repeat (CPB / 2) @(posedge clk);
        if (txd != 0) tx_bad = tx_bad + 1;                 // start bit
        for (k = 0; k < 8; k = k + 1) begin repeat (CPB) @(posedge clk); f[k] = txd; end
        repeat (CPB) @(posedge clk);
        if (txd != 1) tx_bad = tx_bad + 1;                 // stop bit
        tx_log[tx_n] = f; tx_n = tx_n + 1;
    end
    task wait_tx(input integer n);    // wait for n frames in total, with a timeout
        integer t;
        begin
            t = 0;
            while (tx_n < n && t < 40 * 10 * CPB) begin @(posedge clk); t = t + 1; end
            check(tx_n >= n, "TX frames arrived");
        end
    endtask

    initial begin #5_000_000 $display("uart_tb: TIMEOUT -> FAIL"); $finish; end

    // Proves the race test really hits the target cycle: a pop of a full FIFO
    // on the same edge that a valid stop bit is sampled.
    reg race_hit = 0;
    always @(posedge clk)
        if (uut.rd_rx && uut.rx_full && uut.rx_state == 2'd3 && uut.rx_cnt == 0 && uut.rx) race_hit <= 1;

    integer i;
    initial begin
        repeat (4) @(posedge clk); rst = 0;

        // ---- status after reset, register reads
        bus_read(4'h8); check(rd_val == 32'h9, "reset STATUS = tx_ready|tx_idle");
        bus_read(4'h0); check(rd_val == 0, "TXDATA reads 0");
        bus_write(4'hC, 1); bus_read(4'hC); check(rd_val == 1, "CTRL rx_ie reads back");
        bus_write(4'hC, 0);

        // ---- TX: two bytes, framing and order
        bus_write(4'h0, 8'hA5); bus_write(4'h0, 8'h3C);
        bus_read(4'h8); check(rd_val[3] == 0, "tx_idle clear while sending");
        wait_tx(2);
        check(tx_log[0] == 8'hA5, "TX byte 1");
        check(tx_log[1] == 8'h3C, "TX byte 2");
        repeat (2 * CPB) @(posedge clk);
        bus_read(4'h8); check(rd_val[3] == 1, "tx_idle set after drain");

        // ---- TX FIFO full: 18 writes, 17 frames (1 in shifter + 16 queued), 18th dropped
        for (i = 0; i < 18; i = i + 1) bus_write(4'h0, i);
        bus_read(4'h8); check(rd_val[0] == 0, "tx_ready clear when FIFO full");
        wait_tx(2 + 17);
        for (i = 0; i < 17; i = i + 1) check(tx_log[2 + i] == i, "TX FIFO order");
        repeat (4 * 10 * CPB) @(posedge clk);
        check(tx_n == 19 && uut.tx_busy == 0, "18th byte dropped, TX idle");
        check(tx_bad == 0, "all TX start/stop bits correct");

        // ---- RX: normal byte, interrupt, pop
        bus_write(4'hC, 1);
        send(8'h5A, 1);
        check(irq == 1, "irq when RX data and rx_ie");
        bus_read(4'h4); check(rd_val == 32'h15A, "RXDATA = valid|0x5A");
        check(irq == 0, "irq clears when FIFO empties");
        bus_read(4'h4); check(rd_val == 0, "RXDATA empty reads 0");

        // ---- RX glitch shorter than half a bit is ignored
        rxd = 0; repeat (CPB / 2 - 2) @(posedge clk); rxd = 1; repeat (3 * CPB) @(posedge clk);
        check(uut.rx_wp == uut.rx_rp && uut.rx_state == 0, "glitch rejected");

        // ---- RX framing error (stop bit low): byte dropped
        send(8'h77, 0);
        check(uut.rx_wp == uut.rx_rp, "framing error drops byte");

        // ---- overrun: 16 bytes fill the FIFO, the 17th sets overrun and is lost
        for (i = 0; i < 17; i = i + 1) send(8'h40 + i, 1);
        bus_read(4'h8); check(rd_val[2] == 1, "overrun flagged");
        bus_read(4'h8); check(rd_val[2] == 0, "overrun cleared by STATUS read");
        bus_read(4'h4); check(rd_val[7:0] == 8'h40, "oldest byte kept on overrun");

        // ---- pop in the same cycle as a new byte lands in a full FIFO
        send(8'h99, 1);                                       // FIFO full again (15 + 1)
        check((uut.rx_wp - uut.rx_rp) == 16, "FIFO full before race");
        fork
            send(8'hE7, 1);
            begin   // read RXDATA exactly on the stop-bit sampling edge
                // rx_cnt reaches 0 one edge before the stop bit is sampled;
                // a request set at the following negedge pops on that sampling edge.
                wait (uut.rx_state == 2'd3 && uut.rx_cnt == 0);
                @(negedge clk); req = 1; we = 0; addr = 4'h4;
                @(negedge clk); req = 0;
            end
        join
        check(race_hit, "pop and stop-bit sample landed on the same edge");
        bus_read(4'h8); check(rd_val[2] == 0, "no overrun when a pop frees the slot");
        check((uut.rx_wp - uut.rx_rp) == 16, "FIFO still full after pop+push");
        for (i = 0; i < 15; i = i + 1) bus_read(4'h4);
        bus_read(4'h4); check(rd_val[7:0] == 8'hE7, "racing byte stored at the tail");

        $display("uart_tb: %0d checks, %0d errors -> %0s", checks, errors, errors ? "FAIL" : "PASS");
        $finish;
    end
endmodule
