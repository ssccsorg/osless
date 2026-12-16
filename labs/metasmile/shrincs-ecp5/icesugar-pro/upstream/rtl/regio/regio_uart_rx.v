// regio (UART <-> AXI4-Lite register bridge), brought in as source from the Blitz card's project
// (its rtl/regio/, 2026-12-07). Project code here: changes are made in this copy.
//-----------------------------------------------------------------------------
// uart_rx.v
// UART receiver, 8N1 format (8 data bits, no parity, 1 stop bit)
// LSB first. Samples at bit center for noise immunity.
//-----------------------------------------------------------------------------

module regio_uart_rx #(
    parameter CLK_FREQ  = 50_000_000,
    parameter BAUD_RATE = 9600
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       rx,         // Serial input (idles high)
    output reg        rx_valid,   // One-cycle strobe when byte is ready
    output reg  [7:0] rx_byte     // Received byte
);

    localparam CLKS_PER_BIT = CLK_FREQ / BAUD_RATE;
    localparam HALF_BIT     = CLKS_PER_BIT / 2;
    localparam CNT_WIDTH    = $clog2(CLKS_PER_BIT);

    localparam [1:0]
        S_IDLE  = 2'd0,
        S_START = 2'd1,
        S_DATA  = 2'd2,
        S_STOP  = 2'd3;

    reg [1:0]           state;
    reg [CNT_WIDTH-1:0] clk_cnt;
    reg [2:0]           bit_idx;
    reg [7:0]           shift_reg;

    // Synchronize rx to clock domain (2-stage)
    reg rx_sync1, rx_sync2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_sync1 <= 1'b1;
            rx_sync2 <= 1'b1;
        end else begin
            rx_sync1 <= rx;
            rx_sync2 <= rx_sync1;
        end
    end

    wire rx_in = rx_sync2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            clk_cnt   <= 0;
            bit_idx   <= 0;
            shift_reg <= 0;
            rx_valid  <= 0;
            rx_byte   <= 0;
        end else begin
            rx_valid <= 0;  // Default: no strobe

            case (state)
                S_IDLE: begin
                    if (rx_in == 0) begin
                        // Falling edge — possible start bit
                        clk_cnt <= 0;
                        state   <= S_START;
                    end
                end

                S_START: begin
                    // Wait to mid-bit to confirm start bit
                    if (clk_cnt == HALF_BIT - 1) begin
                        if (rx_in == 0) begin
                            // Valid start bit — sample data at bit centers
                            clk_cnt <= 0;
                            bit_idx <= 0;
                            state   <= S_DATA;
                        end else begin
                            // False start (glitch)
                            state <= S_IDLE;
                        end
                    end else begin
                        clk_cnt <= clk_cnt + 1;
                    end
                end

                S_DATA: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= 0;
                        shift_reg <= {rx_in, shift_reg[7:1]};  // LSB first
                        if (bit_idx == 7)
                            state <= S_STOP;
                        else
                            bit_idx <= bit_idx + 1;
                    end else begin
                        clk_cnt <= clk_cnt + 1;
                    end
                end

                S_STOP: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        if (rx_in == 1) begin
                            // Valid stop bit — emit byte
                            rx_valid <= 1;
                            rx_byte  <= shift_reg;
                        end
                        // Invalid stop bit: discard (framing error)
                        state <= S_IDLE;
                    end else begin
                        clk_cnt <= clk_cnt + 1;
                    end
                end
            endcase
        end
    end

endmodule
