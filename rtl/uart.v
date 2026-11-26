// 8N1 UART with 16-byte TX and RX FIFOs.
// Registers (word offsets):
//   0x0 TXDATA  W: push byte (dropped if FIFO full)
//   0x4 RXDATA  R: {23'b0, valid, data}; reading pops one byte
//   0x8 STATUS  R: bit0 tx_ready (FIFO not full), bit1 rx_avail,
//                  bit2 rx_overrun (sticky, cleared by reading STATUS),
//                  bit3 tx_idle (FIFO empty and shifter idle)
//   0xC CTRL    RW: bit0 rx interrupt enable
// irq = rx_avail & rx_ie (wired to mip.MEIP in this SoC; there is no PLIC).
module uart #(
    parameter CLKS_PER_BIT = 434
)(
    input  wire        clk,
    input  wire        rst,
    input  wire        req,
    input  wire        we,
    input  wire [3:0]  addr,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata,
    output wire        txd,
    input  wire        rxd,
    output wire        irq
);
    localparam CW = $clog2(CLKS_PER_BIT + 1);

    // ---------------- TX ----------------
    reg [7:0]  txq [0:15];
    reg [4:0]  tx_wp, tx_rp;
    wire       tx_empty = (tx_wp == tx_rp);
    wire       tx_full  = (tx_wp - tx_rp) == 5'd16;
    reg [9:0]  tx_shift;
    reg [3:0]  tx_bits;
    reg [CW-1:0] tx_cnt;
    reg        tx_busy;
    assign txd = tx_busy ? tx_shift[0] : 1'b1;

    wire wr_tx = req && we && addr[3:2] == 2'd0;

    always @(posedge clk) begin
        if (rst) begin
            tx_wp <= 5'd0; tx_rp <= 5'd0; tx_busy <= 1'b0;
        end else begin
            if (wr_tx && !tx_full) begin
                txq[tx_wp[3:0]] <= wdata[7:0];
                tx_wp <= tx_wp + 5'd1;
            end
            if (!tx_busy) begin
                if (!tx_empty) begin
                    tx_shift <= {1'b1, txq[tx_rp[3:0]], 1'b0}; // stop, data, start
                    tx_rp    <= tx_rp + 5'd1;
                    tx_bits  <= 4'd10;
                    tx_cnt   <= CLKS_PER_BIT - 1;
                    tx_busy  <= 1'b1;
                end
            end else if (tx_cnt == 0) begin
                tx_cnt <= CLKS_PER_BIT - 1;
                if (tx_bits == 4'd1) tx_busy <= 1'b0;
                else begin
                    tx_shift <= {1'b1, tx_shift[9:1]};
                    tx_bits  <= tx_bits - 4'd1;
                end
            end else begin
                tx_cnt <= tx_cnt - 1'b1;
            end
        end
    end

    // ---------------- RX ----------------
    reg [1:0]  rx_sync;
    wire       rx = rx_sync[1];
    localparam RX_IDLE = 2'd0, RX_START = 2'd1, RX_DATA = 2'd2, RX_STOP = 2'd3;
    reg [1:0]  rx_state;
    reg [CW-1:0] rx_cnt;
    reg [2:0]  rx_bit;
    reg [7:0]  rx_shift;
    reg [7:0]  rxq [0:15];
    reg [4:0]  rx_wp, rx_rp;
    wire       rx_empty = (rx_wp == rx_rp);
    wire       rx_full  = (rx_wp - rx_rp) == 5'd16;
    reg        rx_overrun, rx_ie;

    wire rd_rx   = req && !we && addr[3:2] == 2'd1;
    wire rd_stat = req && !we && addr[3:2] == 2'd2;

    always @(posedge clk) begin
        if (rst) begin
            rx_sync <= 2'b11; rx_state <= RX_IDLE;
            rx_wp <= 5'd0; rx_rp <= 5'd0; rx_overrun <= 1'b0; rx_ie <= 1'b0;
        end else begin
            rx_sync <= {rx_sync[0], rxd};
            if (rd_rx && !rx_empty) rx_rp <= rx_rp + 5'd1;
            if (rd_stat) rx_overrun <= 1'b0;
            if (req && we && addr[3:2] == 2'd3) rx_ie <= wdata[0];

            case (rx_state)
            RX_IDLE: if (!rx) begin rx_cnt <= CLKS_PER_BIT / 2; rx_state <= RX_START; end
            RX_START: begin
                if (rx_cnt == 0) begin
                    if (!rx) begin rx_state <= RX_DATA; rx_cnt <= CLKS_PER_BIT - 1; rx_bit <= 3'd0; end
                    else rx_state <= RX_IDLE;             // glitch, not a start bit
                end else rx_cnt <= rx_cnt - 1'b1;
            end
            RX_DATA: begin
                if (rx_cnt == 0) begin
                    rx_shift <= {rx, rx_shift[7:1]};      // LSB first
                    rx_cnt   <= CLKS_PER_BIT - 1;
                    if (rx_bit == 3'd7) rx_state <= RX_STOP;
                    rx_bit <= rx_bit + 3'd1;
                end else rx_cnt <= rx_cnt - 1'b1;
            end
            default: begin // RX_STOP: sample mid stop bit
                if (rx_cnt == 0) begin
                    if (rx) begin
                        // A pop this same cycle frees a slot, so only a full FIFO
                        // with no pop is an overrun.
                        if (rx_full && !(rd_rx && !rx_empty)) rx_overrun <= 1'b1;
                        else begin
                            rxq[rx_wp[3:0]] <= rx_shift;
                            rx_wp <= rx_wp + 5'd1;
                        end
                    end
                    rx_state <= RX_IDLE;
                end else rx_cnt <= rx_cnt - 1'b1;
            end
            endcase
        end
    end

    assign irq = !rx_empty && rx_ie;

    // Registered read data (matches the 1-cycle latency of the RAM)
    always @(posedge clk) begin
        if (req && !we) begin
            case (addr[3:2])
            2'd0: rdata <= 32'b0;
            2'd1: rdata <= rx_empty ? 32'b0 : {23'b0, 1'b1, rxq[rx_rp[3:0]]};
            2'd2: rdata <= {28'b0, tx_empty && !tx_busy, rx_overrun, !rx_empty, !tx_full};
            default: rdata <= {31'b0, rx_ie};
            endcase
        end
    end
endmodule
