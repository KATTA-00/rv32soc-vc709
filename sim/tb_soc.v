// Testbench for soc_top. Works with Verilator (--binary --timing) and Icarus.
// Plusargs:
//   +hex=<file>         RAM image ($readmemh, 32-bit words)
//   +uart_in=<file>     bytes typed into the UART, one line per shell prompt
//   +tohost=<hex addr>  riscv-tests mode: a store to this address ends the run
//   +max_cycles=<n>     timeout (default 50M)
//   +trace              print every retired instruction
//   +sig_file=<f> +sig_begin=<hex> +sig_end=<hex>
//                       on PASS, dump RAM words in [begin, end) to <f>
`timescale 1ns/1ps
module tb_soc;
    parameter CLKS_PER_BIT = 16;      // fast UART for simulation
    parameter RAM_BYTES    = 131072;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #10 clk = ~clk;            // 50 MHz

    wire       txd;
    reg        rxd = 1'b1;
    wire [7:0] gpio;
    wire       halt_valid;
    wire [31:0] halt_code;

    soc_top #(.RAM_BYTES(RAM_BYTES), .CLKS_PER_BIT(CLKS_PER_BIT)) dut (
        .clk(clk), .rst(rst), .uart_txd(txd), .uart_rxd(rxd),
        .gpio_o(gpio), .halt_valid(halt_valid), .halt_code(halt_code));

`ifdef COVERAGE
    import "DPI-C" function void cov_write();
    final cov_write();
`endif

    reg [63:0] cycles = 0;
    reg [63:0] max_cycles;
    reg [31:0] tohost;
    reg        have_tohost;
    reg        have_sig;
    reg [8*256-1:0] sig_file;
    reg [31:0] sig_begin, sig_end, sig_a;
    integer    sig_fd;
    reg        trace_en;
    reg        prompt_seen = 1'b0;
    reg [7:0]  last_char = 8'h00;
    integer    cov_irq = 0, cov_irq_div = 0, cov_irq_mem = 0, cov_irq_br = 0, cov_irq_ldstall = 0;
    reg        echo_pending = 1'b0;
    reg [7:0]  echo_char = 8'h00;
    reg [63:0] echo_sent_at = 0, echo_max = 0;
    integer    echo_count = 0;

    initial begin
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd50_000_000;
        have_tohost = $value$plusargs("tohost=%h", tohost);
        have_sig = $value$plusargs("sig_file=%s", sig_file);
        if (!$value$plusargs("sig_begin=%h", sig_begin)) sig_begin = 0;
        if (!$value$plusargs("sig_end=%h", sig_end)) sig_end = 0;
        trace_en    = $test$plusargs("trace");
        repeat (5) @(posedge clk);
        rst = 1'b0;
    end

    always @(posedge clk) begin
        cycles <= cycles + 64'd1;
        if (cycles >= max_cycles) begin
            $display("\n[tb] TIMEOUT after %0d cycles", cycles);
            $finish;
        end
        if (halt_valid) begin
            $display("\n[tb] HALT code=%0d cycles=%0d instret=%0d",
                     halt_code, cycles, dut.u_core.u_csr.minstret);
            $display("[tb] interrupt coverage: total=%0d mid-divide=%0d on-load/store=%0d on-taken-branch=%0d during-load-use-stall=%0d",
                     cov_irq, cov_irq_div, cov_irq_mem, cov_irq_br, cov_irq_ldstall);
            $display("[tb] keystroke echo latency: max=%0d cycles over %0d keys", echo_max, echo_count);
            $finish;
        end
        // Where in the pipeline did interrupts land? (instruction in EX that got cancelled)
        if (dut.u_core.irq_take_ex && !dut.u_core.flush_mem) begin
            cov_irq <= cov_irq + 1;
            if (dut.u_core.e_is_div && dut.u_core.u_div.state != 2'd0) cov_irq_div <= cov_irq_div + 1;
            if (dut.u_core.e_is_load || dut.u_core.e_is_store) cov_irq_mem <= cov_irq_mem + 1;
            if (dut.u_core.br_taken) cov_irq_br <= cov_irq_br + 1;
            if (dut.u_core.stall_id) cov_irq_ldstall <= cov_irq_ldstall + 1;
        end
        if (have_tohost && dut.dmem_req && dut.dmem_we && dut.dmem_addr == tohost) begin
            if (dut.dmem_wdata == 32'd1) begin
                $display("[tb] PASS cycles=%0d", cycles);
                if (have_sig) begin   // dump RAM words [sig_begin, sig_end) for comparison
                    sig_fd = $fopen(sig_file, "w");
                    for (sig_a = sig_begin; sig_a < sig_end; sig_a = sig_a + 4)
                        $fwrite(sig_fd, "%08x\n", dut.u_ram.mem[sig_a[16:2]]);
                    $fclose(sig_fd);
                end
            end
            else $display("[tb] FAIL test=%0d cycles=%0d", dut.dmem_wdata >> 1, cycles);
            $finish;
        end
        if (trace_en && dut.u_core.trace_valid)
            $display("[trace] pc=%08h instr=%08h %s x%0d=%08h", dut.u_core.trace_pc,
                     dut.u_core.trace_instr, dut.u_core.trace_wen ? "w" : " ",
                     dut.u_core.trace_rd, dut.u_core.trace_wdata);
    end

    // ---- UART receiver model: decode txd and print -----------------------
    reg [7:0] rx_c;
    integer   rx_i;
    always begin
        @(negedge txd);
        repeat (CLKS_PER_BIT / 2) @(posedge clk);       // middle of start bit
        for (rx_i = 0; rx_i < 8; rx_i = rx_i + 1) begin
            repeat (CLKS_PER_BIT) @(posedge clk);
            rx_c[rx_i] = txd;
        end
        repeat (CLKS_PER_BIT) @(posedge clk);           // stop bit
        if (echo_pending && rx_c == echo_char) begin
            echo_pending = 1'b0;
            echo_count = echo_count + 1;
            if (cycles - echo_sent_at > echo_max) echo_max = cycles - echo_sent_at;
        end
        if (rx_c != 8'h0D) $write("%c", rx_c);
        $fflush;
        if (last_char == "$" && rx_c == " ") prompt_seen = 1'b1;
        last_char = rx_c;
    end

    // ---- UART transmitter model: type a script into the shell ---------------
    task send_byte;
        input [7:0] b;
        integer k;
        begin
            rxd = 1'b0;
            repeat (CLKS_PER_BIT) @(posedge clk);
            for (k = 0; k < 8; k = k + 1) begin
                rxd = b[k];
                repeat (CLKS_PER_BIT) @(posedge clk);
            end
            rxd = 1'b1;
            repeat (4 * CLKS_PER_BIT) @(posedge clk);     // stop bit + idle gap
        end
    endtask

    // A line starting with '#' (e.g. "#RESET") is not typed: the testbench
    // pulses the SoC reset instead, like pressing CPU_RESET on the board.
    // RAM is not reloaded, exactly as on the FPGA.
    // A line starting with '!' is raw data (e.g. a program image for the
    // shell's "load"): typed without waiting for a prompt, after a pause that
    // lets the receiver get ready, and with no echo expected. Neither the '!'
    // nor the line's newline is typed (a stray newline would make the shell
    // print an extra prompt, which would release the next line too early).
    reg [8*256-1:0] in_file;
    integer fd, ch;
    reg line_start, directive, raw;
    initial begin
        if ($value$plusargs("uart_in=%s", in_file)) begin
            fd = $fopen(in_file, "r");
            line_start = 1'b1;
            directive = 1'b0;
            raw = 1'b0;
            ch = $fgetc(fd);
            while (ch != -1) begin
                if (line_start) begin
                    raw = (ch == "!");
                    if (raw) begin
                        repeat (100000) @(posedge clk);
                        ch = $fgetc(fd);                  // skip the '!'
                    end else begin
                        wait (prompt_seen);               // send each line at a fresh prompt
                        prompt_seen = 1'b0;
                    end
                    line_start = 1'b0;
                    directive = (ch == "#");
                end
                if (directive) begin
                    if (ch == 10) begin
                        $display("\n[tb] RESET pulse at cycle %0d", cycles);
                        rst = 1'b1;
                        repeat (10) @(posedge clk);
                        rst = 1'b0;
                        line_start = 1'b1;
                    end
                end else begin
                    if (!(raw && ch == 10)) send_byte(ch[7:0]);
                    if (ch >= 32 && ch < 127 && !raw) begin  // expect this key echoed back
                        echo_pending = 1'b1;
                        echo_char = ch[7:0];
                        echo_sent_at = cycles;
                    end
                    if (ch == 10) line_start = 1'b1;
                end
                ch = $fgetc(fd);
            end
        end
    end
endmodule
