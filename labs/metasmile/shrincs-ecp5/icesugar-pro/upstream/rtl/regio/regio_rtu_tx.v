// regio (UART <-> AXI4-Lite register bridge), brought in as source from the Blitz card's project
// (its rtl/regio/, 2026-12-07). Project code here: changes are made in this copy.
// regio_rtu_tx.v — RTU transport layer, transmit side.
//
// Accepts a packet from the protocol layer via an addressable write port,
// transmits bytes through uart_tx, and appends CRC-16.
//
// Protocol layer writes response bytes into the buffer, then pulses
// tx_start with tx_len. Module reads bytes sequentially, feeds each
// to both UART and CRC, then sends the two CRC bytes.

module regio_rtu_tx #(
    parameter BUF_BYTES = 17408
) (
    input  wire        clk,
    input  wire        rst_n,

    // Write port (from protocol layer)
    input  wire        wr_en,
    input  wire [15:0] wr_addr,
    input  wire [7:0]  wr_data,

    // Control
    input  wire        tx_start,
    input  wire [15:0] tx_len,
    output wire        tx_busy,

    // UART byte interface
    output reg         uart_tx_valid,
    output wire [7:0]  uart_tx_byte,
    input  wire        uart_tx_ready
);

    // Frame buffer: BUF_BYTES bytes. The default is sized for the
    // regio_protocol MAX_WORDS=4096 worst-case read response
    // (3 + 4096*4 + 2 = 16389 bytes, rounded up to the next multiple of
    // 1024 with a little margin for clean BRAM packing).
    reg [7:0]  frame_buf [0:BUF_BYTES-1];
    reg [7:0]  buf_rd;
    reg [15:0] byte_idx, len_reg;
    reg [1:0]  crc_phase;  // 0: payload, 1: crc_lo, 2: crc_hi
    reg        active;

    assign tx_busy = active;

    always @(posedge clk)
        if (wr_en) frame_buf[wr_addr] <= wr_data;

    // CRC — feed each payload byte when UART accepts it
    wire        crc_feed = active && uart_tx_valid && uart_tx_ready && (crc_phase == 0);
    wire [15:0] crc_out;

    regio_crc16 u_crc (
        .clk     (clk),
        .rst     (!active),
        .valid   (crc_feed),
        .data_in (buf_rd),
        .crc_out (crc_out)
    );

    assign uart_tx_byte = (crc_phase == 1) ? crc_out[7:0]  :
                          (crc_phase == 2) ? crc_out[15:8] : buf_rd;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active        <= 0;
            uart_tx_valid <= 0;
        end else begin
            buf_rd <= frame_buf[byte_idx];  // BRAM read — always running

            if (!active) begin
                if (tx_start) begin
                    active    <= 1;
                    len_reg   <= tx_len;
                    byte_idx  <= 0;
                    crc_phase <= 0;
                    uart_tx_valid <= 0;  // wait one cycle for BRAM
                end
            end else if (!uart_tx_valid) begin
                uart_tx_valid <= 1;  // BRAM data ready
            end else if (uart_tx_ready) begin
                if (crc_phase == 0 && byte_idx + 16'd1 < len_reg) begin
                    byte_idx      <= byte_idx + 16'd1;
                    uart_tx_valid <= 0;  // one cycle for BRAM fetch
                end else if (crc_phase == 0) begin
                    crc_phase <= 1;      // last payload byte → send CRC lo
                end else if (crc_phase == 1) begin
                    crc_phase <= 2;      // CRC lo done → send CRC hi
                end else begin
                    active        <= 0;  // CRC hi done → finished
                    uart_tx_valid <= 0;
                end
            end
        end
    end

endmodule
