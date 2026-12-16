// regio (UART <-> AXI4-Lite register bridge), brought in as source from the Blitz card's project
// (its rtl/regio/, 2026-12-07). Project code here: changes are made in this copy.
// regio_protocol.v — RegIO protocol layer
//
// Parses validated frames from the transport layer, executes AXI4-Lite
// single-beat transactions, and builds response frames.
//
// Frame format (transport-layer payload, CRC stripped):
//
//   Read request  (9 bytes):
//     [fc=0x41] [addr31:24] [addr23:16] [addr15:8] [addr7:0]
//                           [count_hi]  [count_lo]
//
//   Read response (3 + count*4 bytes):
//     [fc=0x41] [count_hi] [count_lo] [w0_b3 w0_b2 w0_b1 w0_b0] [w1...] ...
//
//   Write request (9 + count*4 bytes):
//     [fc=0x42] [addr31:24] [addr23:16] [addr15:8] [addr7:0]
//                           [count_hi]  [count_lo] [data bytes]
//
//   Write response (7 bytes — echoes addr + count):
//     [fc=0x42] [addr31:24] [addr23:16] [addr15:8] [addr7:0]
//                           [count_hi]  [count_lo]
//
//   Exception (2 bytes):
//     [fc | 0x80] [code]
//
// Function codes are in the Modbus user-defined range (0x41–0x48) so they
// cannot collide with any standard Modbus FC. Addresses are 32-bit AXI byte
// addresses; bits [1:0] must be zero. Count is the number of 32-bit words.
//
// Changed in this copy: a frame must be as long as its function and its
// count say (7 bytes for a read, 7 + 4 * count for a write). One that is
// not is answered with BAD_COUNT and nothing is read or written. Without
// this a write frame shorter than its count wrote whatever an earlier
// frame had left in the buffer.

module regio_protocol #(
    parameter BASE_ADDR = 32'h0000_0000,
    parameter MAX_WORDS = 16'd4096
) (
    input  wire        clk,
    input  wire        rst_n,

    // Transport RX (read port)
    input  wire        pkt_valid,
    input  wire [15:0] pkt_len,
    output reg  [15:0] pkt_rd_addr,
    input  wire [7:0]  pkt_rd_data,

    // Transport TX (write port + control)
    output reg         tx_wr_en,
    output reg  [15:0] tx_wr_addr,
    output reg  [7:0]  tx_wr_data,
    output reg         tx_start,
    output reg  [15:0] tx_len,
    input  wire        tx_busy,

    // AXI4-Lite Master (32-bit data bus, single-beat only)
    output reg  [31:0] m_axi_araddr,
    output wire [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output reg         m_axi_arvalid,
    input  wire        m_axi_arready,

    input  wire [31:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast,
    input  wire        m_axi_rvalid,
    output reg         m_axi_rready,

    output reg  [31:0] m_axi_awaddr,
    output wire [7:0]  m_axi_awlen,
    output wire [2:0]  m_axi_awsize,
    output wire [1:0]  m_axi_awburst,
    output reg         m_axi_awvalid,
    input  wire        m_axi_awready,

    output reg  [31:0] m_axi_wdata,
    output wire [3:0]  m_axi_wstrb,
    output reg         m_axi_wlast,
    output reg         m_axi_wvalid,
    input  wire        m_axi_wready,

    input  wire [1:0]  m_axi_bresp,
    input  wire        m_axi_bvalid,
    output reg         m_axi_bready
);

    // Fixed AXI4-Lite signal values
    assign m_axi_arlen   = 8'd0;     // single beat
    assign m_axi_arsize  = 3'b010;   // 4 bytes per beat
    assign m_axi_arburst = 2'b01;    // INCR (ignored for single beat)
    assign m_axi_awlen   = 8'd0;
    assign m_axi_awsize  = 3'b010;
    assign m_axi_awburst = 2'b01;
    assign m_axi_wstrb   = 4'b1111;  // all bytes valid

    // Function codes
    localparam FC_READ  = 8'h41;
    localparam FC_WRITE = 8'h42;

    // Exception codes
    localparam EX_ILLEGAL_FC   = 8'h01;
    localparam EX_BAD_ADDR     = 8'h02;
    localparam EX_BAD_COUNT    = 8'h03;
    localparam EX_DEVICE_FAIL  = 8'h04;

    // States
    localparam [3:0]
        S_IDLE  = 0,
        S_FETCH = 1,   // read header bytes from RX buffer
        S_PARSE = 2,   // validate command
        S_AR    = 3,   // AXI4 read address
        S_R     = 4,   // AXI4 read data → TX buffer
        S_WF    = 5,   // fetch write data from RX buffer
        S_W     = 6,   // AXI4 write (AW + W simultaneously)
        S_B     = 7,   // AXI4 write response
        S_RESP  = 8,   // build response header in TX buffer
        S_TX    = 9,   // wait for transport TX to finish
        S_EXCEP = 10;  // build exception response

    reg [3:0] state;

    // Rising-edge detection on pkt_valid — fires once per frame.
    // pkt_valid stays high until the next byte arrives, so a level
    // trigger would cause repeated processing.
    reg pkt_valid_prev;
    wire pkt_valid_rising = pkt_valid && !pkt_valid_prev;

    // Parsed command fields (latched during S_FETCH).
    // Individual registers — NOT an unpacked array — so the synthesizer
    // doesn't infer BRAM and add a read latency.
    reg [7:0]  cmd_fc;
    reg [31:0] cmd_addr;
    reg [15:0] cmd_count;
    reg [7:0]  except_code;

    // Counters
    reg [3:0]  fetch_idx;   // header fetch / per-word state machine
    reg [15:0] word_idx;    // current AXI word being processed
    reg [15:0] resp_idx;    // response build counter

    // Latched AXI read data (split across 4 TX buffer writes)
    reg [31:0] rdata_reg;

    // Latched bytes for write data fetch (4 bytes per AXI word)
    reg [7:0]  w_b3, w_b2, w_b1;

    // Per-word data offsets within frames
    // Read response data: starts at TX buf offset 3
    // Write request data: starts at RX buf offset 7
    // 14-bit slice of word_idx + 2'b00 covers MAX_WORDS up to 16384.
    wire [15:0] rd_resp_off = 16'd3 + {word_idx[13:0], 2'b00};
    wire [15:0] wr_req_off  = 16'd7 + {word_idx[13:0], 2'b00};

    // Per-word AXI byte address
    wire [31:0] word_axi_addr = cmd_addr + {word_idx, 2'b00};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= S_IDLE;
            pkt_valid_prev <= 0;
            tx_wr_en       <= 0;
            tx_start       <= 0;
            m_axi_arvalid  <= 0;
            m_axi_rready   <= 0;
            m_axi_awvalid  <= 0;
            m_axi_wvalid   <= 0;
            m_axi_wlast    <= 0;
            m_axi_bready   <= 0;
        end else begin
            // Defaults — pulses
            tx_wr_en <= 0;
            tx_start <= 0;

            case (state)
                // ---------------------------------------------------------
                S_IDLE: begin
                    pkt_valid_prev <= pkt_valid;

                    if (pkt_valid_rising && !tx_busy) begin
                        pkt_rd_addr <= 0;
                        fetch_idx   <= 0;
                        state       <= S_FETCH;
                    end
                end

                // ---------------------------------------------------------
                // Read 7 header bytes from RX buffer (1-cycle BRAM latency).
                // At fetch_idx=N we latch the byte read at index N-1 and
                // queue the read at index N.
                S_FETCH: begin
                    case (fetch_idx)
                        1: cmd_fc          <= pkt_rd_data;
                        2: cmd_addr[31:24] <= pkt_rd_data;
                        3: cmd_addr[23:16] <= pkt_rd_data;
                        4: cmd_addr[15:8]  <= pkt_rd_data;
                        5: cmd_addr[7:0]   <= pkt_rd_data;
                        6: cmd_count[15:8] <= pkt_rd_data;
                        7: cmd_count[7:0]  <= pkt_rd_data;
                        default: ;
                    endcase

                    if (fetch_idx < 7) begin
                        pkt_rd_addr <= fetch_idx + 4'd1;
                        fetch_idx   <= fetch_idx + 4'd1;
                    end else begin
                        state <= S_PARSE;
                    end
                end

                // ---------------------------------------------------------
                // Validate command
                S_PARSE: begin
                    word_idx <= 0;
                    resp_idx <= 0;

                    if (cmd_fc != FC_READ && cmd_fc != FC_WRITE) begin
                        except_code <= EX_ILLEGAL_FC;
                        state <= S_EXCEP;
                    end else if (cmd_count == 16'd0 || cmd_count > MAX_WORDS) begin
                        except_code <= EX_BAD_COUNT;
                        state <= S_EXCEP;
                    end else if (pkt_len != ((cmd_fc == FC_READ) ? 16'd7 : (16'd7 + {cmd_count[13:0], 2'b00}))) begin
                        except_code <= EX_BAD_COUNT;
                        state <= S_EXCEP;
                    end else if (cmd_addr[1:0] != 2'b00) begin
                        except_code <= EX_BAD_ADDR;
                        state <= S_EXCEP;
                    end else if (cmd_fc == FC_READ) begin
                        state <= S_AR;
                    end else begin
                        fetch_idx <= 0;
                        state     <= S_WF;
                    end
                end

                // ---------------------------------------------------------
                // AXI4-Lite read address phase (single-beat).
                S_AR: begin
                    if (!m_axi_arvalid) begin
                        m_axi_araddr  <= BASE_ADDR + word_axi_addr;
                        m_axi_arvalid <= 1;
                    end else if (m_axi_arready) begin
                        m_axi_arvalid <= 0;
                        fetch_idx     <= 0;
                        state         <= S_R;
                    end
                end

                // ---------------------------------------------------------
                // AXI4-Lite read data — store 32-bit word into TX buffer
                // as 4 big-endian bytes at offset 3 + word_idx*4.
                S_R: begin
                    case (fetch_idx)
                        0: begin
                            m_axi_rready <= 1;
                            fetch_idx    <= 1;
                        end
                        1: begin
                            if (m_axi_rvalid) begin
                                rdata_reg    <= m_axi_rdata;
                                m_axi_rready <= 0;
                                if (m_axi_rresp != 2'b00) begin
                                    except_code <= EX_DEVICE_FAIL;
                                    resp_idx    <= 0;
                                    state       <= S_EXCEP;
                                end else begin
                                    fetch_idx <= 2;
                                end
                            end
                        end
                        2: begin
                            tx_wr_en   <= 1;
                            tx_wr_addr <= rd_resp_off;
                            tx_wr_data <= rdata_reg[31:24];
                            fetch_idx  <= 3;
                        end
                        3: begin
                            tx_wr_en   <= 1;
                            tx_wr_addr <= rd_resp_off + 16'd1;
                            tx_wr_data <= rdata_reg[23:16];
                            fetch_idx  <= 4;
                        end
                        4: begin
                            tx_wr_en   <= 1;
                            tx_wr_addr <= rd_resp_off + 16'd2;
                            tx_wr_data <= rdata_reg[15:8];
                            fetch_idx  <= 5;
                        end
                        5: begin
                            tx_wr_en   <= 1;
                            tx_wr_addr <= rd_resp_off + 16'd3;
                            tx_wr_data <= rdata_reg[7:0];
                            word_idx   <= word_idx + 16'd1;
                            if (word_idx + 16'd1 >= cmd_count) begin
                                resp_idx <= 0;
                                state    <= S_RESP;
                            end else begin
                                state <= S_AR;
                            end
                        end
                        default: fetch_idx <= 0;
                    endcase
                end

                // ---------------------------------------------------------
                // Fetch 4 bytes for the current write word from RX buffer.
                // Each byte read has 1-cycle BRAM latency, so we issue
                // address N at sub-state N and latch the data at sub-state
                // N+2 (when the BRAM output is settled).
                S_WF: begin
                    case (fetch_idx)
                        0: begin
                            pkt_rd_addr <= wr_req_off;
                            fetch_idx   <= 1;
                        end
                        1: begin
                            pkt_rd_addr <= wr_req_off + 16'd1;
                            fetch_idx   <= 2;
                        end
                        2: begin
                            // pkt_rd_data = byte 0 (word[31:24])
                            w_b3        <= pkt_rd_data;
                            pkt_rd_addr <= wr_req_off + 16'd2;
                            fetch_idx   <= 3;
                        end
                        3: begin
                            // pkt_rd_data = byte 1 (word[23:16])
                            w_b2        <= pkt_rd_data;
                            pkt_rd_addr <= wr_req_off + 16'd3;
                            fetch_idx   <= 4;
                        end
                        4: begin
                            // pkt_rd_data = byte 2 (word[15:8])
                            w_b1      <= pkt_rd_data;
                            fetch_idx <= 5;
                        end
                        5: begin
                            // pkt_rd_data = byte 3 (word[7:0])
                            // All 4 bytes ready — issue AW + W simultaneously.
                            m_axi_awaddr  <= BASE_ADDR + word_axi_addr;
                            m_axi_awvalid <= 1;
                            m_axi_wdata   <= {w_b3, w_b2, w_b1, pkt_rd_data};
                            m_axi_wlast   <= 1;
                            m_axi_wvalid  <= 1;
                            state         <= S_W;
                        end
                        default: fetch_idx <= 0;
                    endcase
                end

                // ---------------------------------------------------------
                // AXI4-Lite write — wait for both AW and W accepted.
                S_W: begin
                    if (m_axi_awready)
                        m_axi_awvalid <= 0;
                    if (m_axi_wready)
                        m_axi_wvalid  <= 0;
                    if ((m_axi_awready || !m_axi_awvalid) &&
                        (m_axi_wready  || !m_axi_wvalid)) begin
                        m_axi_bready <= 1;
                        state        <= S_B;
                    end
                end

                // ---------------------------------------------------------
                // AXI4-Lite write response — loop for more words or finish.
                S_B: begin
                    if (m_axi_bvalid) begin
                        m_axi_bready <= 0;
                        if (m_axi_bresp != 2'b00) begin
                            except_code <= EX_DEVICE_FAIL;
                            resp_idx    <= 0;
                            state       <= S_EXCEP;
                        end else begin
                            word_idx <= word_idx + 16'd1;
                            if (word_idx + 16'd1 >= cmd_count) begin
                                resp_idx <= 0;
                                state    <= S_RESP;
                            end else begin
                                fetch_idx <= 0;
                                state     <= S_WF;
                            end
                        end
                    end
                end

                // ---------------------------------------------------------
                // Build response header in TX buffer.
                //   Read response: [fc][count_hi][count_lo] (data already in buf[3..])
                //   Write response: [fc][addr3][addr2][addr1][addr0][count_hi][count_lo]
                S_RESP: begin
                    tx_wr_en   <= 1;
                    tx_wr_addr <= resp_idx;
                    resp_idx   <= resp_idx + 16'd1;

                    if (cmd_fc == FC_READ) begin
                        case (resp_idx)
                            0: tx_wr_data <= cmd_fc;
                            1: tx_wr_data <= cmd_count[15:8];
                            2: tx_wr_data <= cmd_count[7:0];
                            default: begin
                                tx_wr_en <= 0;
                                tx_len   <= 16'd3 + {cmd_count[13:0], 2'b00};
                                tx_start <= 1;
                                state    <= S_TX;
                            end
                        endcase
                    end else begin
                        case (resp_idx)
                            0: tx_wr_data <= cmd_fc;
                            1: tx_wr_data <= cmd_addr[31:24];
                            2: tx_wr_data <= cmd_addr[23:16];
                            3: tx_wr_data <= cmd_addr[15:8];
                            4: tx_wr_data <= cmd_addr[7:0];
                            5: tx_wr_data <= cmd_count[15:8];
                            6: tx_wr_data <= cmd_count[7:0];
                            default: begin
                                tx_wr_en <= 0;
                                tx_len   <= 16'd7;
                                tx_start <= 1;
                                state    <= S_TX;
                            end
                        endcase
                    end
                end

                // ---------------------------------------------------------
                // Exception response — [fc | 0x80][except_code]
                S_EXCEP: begin
                    m_axi_arvalid <= 0;
                    m_axi_rready  <= 0;
                    m_axi_awvalid <= 0;
                    m_axi_wvalid  <= 0;
                    m_axi_bready  <= 0;

                    tx_wr_en   <= 1;
                    tx_wr_addr <= resp_idx;
                    resp_idx   <= resp_idx + 16'd1;

                    case (resp_idx)
                        0: tx_wr_data <= cmd_fc | 8'h80;
                        1: tx_wr_data <= except_code;
                        default: begin
                            tx_wr_en <= 0;
                            tx_len   <= 16'd2;
                            tx_start <= 1;
                            state    <= S_TX;
                        end
                    endcase
                end

                // ---------------------------------------------------------
                // Wait for transport TX to finish before accepting next frame.
                S_TX: begin
                    if (!tx_busy && !tx_start)
                        state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
