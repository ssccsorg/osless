// regio (UART <-> AXI4-Lite register bridge), brought in as source from the Blitz card's project
// (its rtl/regio/, 2026-12-07). Project code here: changes are made in this copy.
// regio_rtu_rx.v — RTU transport layer, receive side.
// ECP5 port: the buffer write is separated from the async-reset process so
// Yosys infers a block RAM instead of 4,608 flip-flops.
//
// Receives bytes from uart_rx, detects frame boundaries via 3.5 character
// silence timeout, validates CRC-16, and presents valid packets through
// an addressable read port.
//
// Frame buffer holds up to BUF_BYTES bytes. The default, 17408, is sized
// for the regio_protocol MAX_WORDS=4096 worst-case write request
// (9 + 4096*4 + 2 = 16395 bytes, rounded up to the next multiple of 1024
// with a little margin for clean BRAM packing); a design that sets
// MAX_WORDS lower sets this lower with it. A non-power-of-2 depth costs
// only a small magnitude-comparator on the bounds check.
// pkt_valid is held high from validation until the next byte arrives
// (buffer is stable until then). Protocol layer reads bytes via
// pkt_rd_addr / pkt_rd_data (1-cycle BRAM latency).

module regio_rtu_rx #(
    parameter CLK_FREQ  = 50_000_000,
    parameter BAUD_RATE = 9600,
    parameter BUF_BYTES = 17408
) (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        rx_valid,
    input  wire [7:0]  rx_byte,

    output reg         pkt_valid,
    output reg  [15:0] pkt_len,

    input  wire [15:0] pkt_rd_addr,
    output reg  [7:0]  pkt_rd_data
);

    // Cast `35` to 64-bit so the intermediate (CLK_FREQ * 35) doesn't
    // overflow Verilog's default 32-bit signed arithmetic. The wrap
    // boundary lands between CLK_FREQ = 61 MHz (works) and 62 MHz (breaks):
    // above it pkt_valid never asserted, because FRAME_TIMEOUT had wrapped
    // to a ~4.3-billion-cycle target.
    localparam FRAME_TIMEOUT = (CLK_FREQ * 64'd35) / BAUD_RATE;
    localparam TIMEOUT_W = $clog2(FRAME_TIMEOUT + 1);

    reg [7:0]            frame_buf [0:BUF_BYTES-1];
    reg [15:0]           frame_len;
    reg [TIMEOUT_W-1:0]  timeout_cnt;
    wire [15:0]          crc_out;

    wire receiving = (frame_len != 0);
    wire timeout   = (timeout_cnt >= FRAME_TIMEOUT);

    regio_crc16 u_crc (
        .clk     (clk),
        .rst     (!receiving && !rx_valid),
        .valid   (rx_valid),
        .data_in (rx_byte),
        .crc_out (crc_out)
    );

    // Read port — registered (1-cycle BRAM latency)
    always @(posedge clk) begin
        pkt_rd_data <= frame_buf[pkt_rd_addr];
    end

    // Write port in its own process so synthesis can map the buffer to BRAM.
    always @(posedge clk) begin
        if (rx_valid && frame_len < BUF_BYTES) begin
            frame_buf[frame_len] <= rx_byte;
        end
    end

    // Frame reception
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_len   <= 0;
            timeout_cnt <= 0;
            pkt_valid   <= 0;
            pkt_len     <= 0;
        end else begin
            if (rx_valid) begin
                if (frame_len < BUF_BYTES) begin
                    frame_len <= frame_len + 1;
                end
                timeout_cnt <= 0;
                pkt_valid   <= 0;
            end else if (receiving) begin
                if (timeout) begin
                    if (frame_len >= 4 && crc_out == 16'h0000) begin
                        pkt_valid <= 1;
                        pkt_len   <= frame_len - 16'd2;
                    end
                    frame_len <= 0;
                end else begin
                    timeout_cnt <= timeout_cnt + 1;
                end
            end
        end
    end

endmodule
