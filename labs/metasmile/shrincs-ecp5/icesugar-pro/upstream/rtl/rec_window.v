// rec_window.v -- records through a window of registers: what lets a
// register bus (a UART bridge, say) carry an application's request and
// response streams.
//
// The window, a page of 32-bit words (AXI4-Lite), offsets into it:
//
//   0x000  NAME      R  "rec1": a window that cannot say its name is not one
//   0x004  STATUS    R  [0] a request can be taken; [1] a response is there;
//                       [15:8] requests waiting; [31:16] bytes of the
//                       response not read yet: its length, until the first
//                       word is read (0 if none is there)
//   0x100  REQUEST   W  REQ_WORDS words: a request, in one block write
//   0x800  RESPONSE  R  to the end of the page, every word of it: the next
//                       four bytes of the response
//
// A request has a fixed size, so there is no second step: its words are
// written in order from the first, and the write of the last hands it to
// the queue. A write of the first word always begins a request anew (one
// left half written is written over). If the queue has no room for a
// whole request, the write of the first word is answered with an error
// (SLVERR), and so is a word written out of turn: a bridge that reports
// bus errors makes the host's write fail. STATUS[0] says the same for a
// bus that cannot report them. A request refused never reaches the
// application.
//
// The queue holds QUEUE_WORDS words of requests. They leave it as a
// stream of bytes, the lowest byte of each word first, the last byte of
// each request marked (TLAST).
//
// A response comes in as a stream, is kept whole (up to 2**RSP_AW words),
// and only then shows in STATUS. It is read from the RESPONSE page in
// block reads; each word read is taken away, and the word that holds the
// response's last byte frees the store for the next response. Nothing is
// taken from the response stream while one is kept: what waits behind it
// waits, and nothing is dropped. A read when no response is there is
// answered with an error. A host that lost its place in a response (an
// answer of the bus damaged on its way) reads STATUS, reads what is left
// and has lost that response: the window keeps no copy of what was read.
//
// One access at a time in each direction; responses are registered.
module rec_window #(
    parameter REQ_WORDS   = 10,         // words of a request (at most 255)
    parameter QUEUE_AW    = 7,          // the queue holds 2**QUEUE_AW words (at least a request; at most 2**12)
    parameter RSP_AW      = 11          // a response is at most 2**RSP_AW words (RSP_AW at most 13)
) (
    input  wire        clk,
    input  wire        rst,
    // the bus
    input  wire [11:0] s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output wire        s_axil_awready,
    input  wire [31:0] s_axil_wdata,
    input  wire [3:0]  s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output wire        s_axil_wready,
    output reg  [1:0]  s_axil_bresp,
    output reg         s_axil_bvalid,
    input  wire        s_axil_bready,
    input  wire [11:0] s_axil_araddr,
    input  wire        s_axil_arvalid,
    output wire        s_axil_arready,
    output reg  [31:0] s_axil_rdata,
    output reg  [1:0]  s_axil_rresp,
    output reg         s_axil_rvalid,
    input  wire        s_axil_rready,
    // requests out
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg  [7:0]  m_axis_tdata,
    output reg         m_axis_tlast,
    // responses in
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire [7:0]  s_axis_tdata,
    input  wire        s_axis_tlast
);
    localparam [1:0]  OKAY = 2'b00, SLVERR = 2'b10;
    localparam [31:0] NAME = 32'h72656331;                // "rec1"
    localparam [11:0] A_NAME = 12'h000, A_STATUS = 12'h004, A_REQUEST = 12'h100;
    localparam integer I_REQ = REQ_WORDS;
    localparam [QUEUE_AW:0] REQ_W = I_REQ[QUEUE_AW:0];
    localparam [9:0]        REQ_N = I_REQ[9:0];
    localparam [7:0]        REQ_L = I_REQ[7:0] - 8'd1;    // a request's last word

    // ---- the queue of requests ------------------------------------------------------
    // Words are written past `q_in`, which moves only when a request is
    // whole; so what is read out is whole requests and nothing else.
    reg  [QUEUE_AW:0] q_in, q_out;      // (one bit more than the address: full and empty differ)
    reg  [7:0]        q_next;           // the word of the request expected next; 0: none begun (and the first
                                        // word is never "the next": it is taken by the rule of its own)
    reg  [7:0]        q_waiting;        // requests whole and not yet all sent on
    wire [QUEUE_AW:0] q_used = q_in - q_out;
    wire              q_room = (q_used <= {1'b1, {QUEUE_AW{1'b0}}} - REQ_W);

    wire [11:0] wa      = s_axil_awaddr;
    wire [11:0] w_off   = wa - A_REQUEST;
    wire        w_req   = (wa >= A_REQUEST) && (w_off[11:2] < REQ_N) && (wa[1:0] == 2'd0);
    wire [7:0]  w_word  = w_off[9:2];
    wire        w_first = (w_word == 8'd0);
    // The first word if there is room; any other only in its turn.
    wire        w_take  = w_req && (s_axil_wstrb == 4'hf) && (w_first ? q_room : (w_word == q_next));
    wire        wr_fire = s_axil_awvalid && s_axil_wvalid && (!s_axil_bvalid || s_axil_bready);
    assign s_axil_awready = wr_fire;
    assign s_axil_wready  = wr_fire;

    wire [31:0] q_word;
    wire [QUEUE_AW+8:0] w_ext = {{(QUEUE_AW + 1){1'b0}}, w_word};
    wire [QUEUE_AW:0] q_at = q_in + w_ext[QUEUE_AW:0];
    node_ram #(.AW(QUEUE_AW), .DW(32)) u_queue (
        .clk(clk), .we(wr_fire && w_take), .waddr(q_at[QUEUE_AW-1:0]), .wdata(s_axil_wdata),
        .raddr(q_out[QUEUE_AW-1:0]), .q(q_word));

    // Out of the queue: a word at a time, its four bytes lowest first.
    reg [1:0]  o_st;                    // 0 nothing in hand, 1 the memory is answering, 2 bytes going out
    reg [31:0] o_sh;
    reg [1:0]  o_byte;
    reg [7:0]  o_word;                  // which word of its request this is
    wire       o_can = !m_axis_tvalid || m_axis_tready;
    wire       sent_one = (o_st == 2'd2) && o_can && (o_byte == 2'd3) && (o_word == REQ_L);

    // ---- the response kept -----------------------------------------------------------
    reg               rx_there;         // a whole response is kept
    reg  [RSP_AW+2:0] rx_len;           // its length in bytes
    reg  [RSP_AW+2:0] rx_n;             // bytes of the one coming in
    reg  [23:0]       rx_sh;            // the bytes of a word not yet full, the latest on top
    reg               rx_flush;         // the last, part-filled, word is still to be written
    reg  [RSP_AW:0]   rx_rd;            // the word read next
    wire              rx_take = s_axis_tvalid && s_axis_tready;
    wire              rx_full = rx_n[RSP_AW+2];                                 // no more can be kept
    assign s_axis_tready = !rx_there && !rx_flush;
    wire              rx_we    = (rx_take && !rx_full && rx_n[1:0] == 2'd3) || rx_flush;
    // A part-filled last word has one, two or three bytes, which belong at its bottom.
    wire [31:0]       rx_part  = (rx_n[1:0] == 2'd1) ? {24'd0, rx_sh[23:16]} :
                                 (rx_n[1:0] == 2'd2) ? {16'd0, rx_sh[23:8]} : {8'd0, rx_sh};
    wire [31:0]       rx_wdata = rx_flush ? rx_part : {s_axis_tdata, rx_sh};
    wire [31:0]       rx_q;
    node_ram #(.AW(RSP_AW), .DW(32)) u_response (
        .clk(clk), .we(rx_we), .waddr(rx_n[RSP_AW+1:2]), .wdata(rx_wdata),
        .raddr(rx_rd[RSP_AW-1:0]), .q(rx_q));
    wire [RSP_AW:0]   rx_words = rx_len[RSP_AW+2:2] + {{RSP_AW{1'b0}}, |rx_len[1:0]};

    // ---- reads --------------------------------------------------------------------------
    reg [1:0]  rd_ph;                   // 0 nothing in hand, 1 the address is taken, 2 answer
    reg [11:0] ra;
    wire       rd_fire = s_axil_arvalid && (rd_ph == 2'd0) && (!s_axil_rvalid || s_axil_rready);
    assign s_axil_arready = rd_fire;
    wire       r_rsp = ra[11];
    wire [RSP_AW+2:0] rx_left = rx_len - {rx_rd[RSP_AW:0], 2'b00};
    wire [31:0] status = {{(13 - RSP_AW){1'b0}}, rx_there ? rx_left : {(RSP_AW + 3){1'b0}},
                          q_waiting, 6'd0, rx_there, q_room};

    always @(posedge clk) begin
        if (rst) begin
            s_axil_bvalid <= 1'b0;
            s_axil_rvalid <= 1'b0;
            rd_ph         <= 2'd0;
            q_in          <= {(QUEUE_AW + 1){1'b0}};
            q_out         <= {(QUEUE_AW + 1){1'b0}};
            q_next        <= 8'd0;
            q_waiting     <= 8'd0;
            o_st          <= 2'd0;
            o_word        <= 8'd0;
            m_axis_tvalid <= 1'b0;
            rx_there      <= 1'b0;
            rx_flush      <= 1'b0;
            rx_n          <= {(RSP_AW + 3){1'b0}};
            rx_rd         <= {(RSP_AW + 1){1'b0}};
        end else begin
            // ---- a write: a word of a request, or nothing this window takes ----
            if (s_axil_bvalid && s_axil_bready) s_axil_bvalid <= 1'b0;
            if (wr_fire) begin
                s_axil_bvalid <= 1'b1;
                s_axil_bresp  <= w_take ? OKAY : SLVERR;
                q_next        <= 8'd0;
                if (w_take) begin
                    if (w_word == REQ_L) q_in   <= q_in + REQ_W;         // whole: it is in the queue
                    else                 q_next <= w_word + 8'd1;
                end
            end
            q_waiting <= q_waiting + {7'd0, wr_fire && w_take && w_word == REQ_L} - {7'd0, sent_one};

            // ---- requests out of the queue --------------------------------------------
            if (m_axis_tvalid && m_axis_tready) m_axis_tvalid <= 1'b0;
            case (o_st)
                2'd0: if (q_out != q_in) o_st <= 2'd1;
                2'd1: begin
                    o_sh   <= q_word;
                    o_byte <= 2'd0;
                    o_st   <= 2'd2;
                end
                default: if (o_can) begin
                    m_axis_tvalid <= 1'b1;
                    m_axis_tdata  <= o_sh[7:0];
                    m_axis_tlast  <= (o_byte == 2'd3) && (o_word == REQ_L);
                    o_sh          <= {8'd0, o_sh[31:8]};
                    o_byte        <= o_byte + 2'd1;
                    if (o_byte == 2'd3) begin
                        q_out  <= q_out + {{QUEUE_AW{1'b0}}, 1'b1};
                        o_word <= (o_word == REQ_L) ? 8'd0 : (o_word + 8'd1);
                        o_st   <= 2'd0;
                    end
                end
            endcase

            // ---- a response coming in: four bytes to a word, the lowest first ----
            if (rx_take) begin
                rx_sh <= {s_axis_tdata, rx_sh[23:8]};
                if (!rx_full) rx_n <= rx_n + {{(RSP_AW + 2){1'b0}}, 1'b1};
                if (s_axis_tlast) begin
                    rx_flush <= (rx_n[1:0] != 2'd3) && !rx_full;
                    rx_there <= (rx_n[1:0] == 2'd3) || rx_full;
                    rx_len   <= rx_full ? rx_n : (rx_n + {{(RSP_AW + 2){1'b0}}, 1'b1});
                end
            end
            if (rx_flush) begin
                rx_flush <= 1'b0;
                rx_there <= 1'b1;
            end

            // ---- a read ------------------------------------------------------------------
            if (s_axil_rvalid && s_axil_rready) s_axil_rvalid <= 1'b0;
            if (rd_fire) begin
                ra    <= s_axil_araddr;
                rd_ph <= 2'd1;
            end else if (rd_ph == 2'd1) begin
                rd_ph <= 2'd2;
            end else if (rd_ph == 2'd2) begin
                rd_ph         <= 2'd0;
                s_axil_rvalid <= 1'b1;
                s_axil_rresp  <= OKAY;
                s_axil_rdata  <= 32'd0;
                if (r_rsp) begin
                    if (rx_there && ra[1:0] == 2'd0) begin
                        s_axil_rdata <= rx_q;
                        rx_rd        <= rx_rd + {{RSP_AW{1'b0}}, 1'b1};
                        if (rx_rd + {{RSP_AW{1'b0}}, 1'b1} == rx_words) begin    // that was its last: the store is free
                            rx_there <= 1'b0;
                            rx_n     <= {(RSP_AW + 3){1'b0}};
                            rx_rd    <= {(RSP_AW + 1){1'b0}};
                        end
                    end else begin
                        s_axil_rresp <= SLVERR;
                    end
                end else if (ra == A_NAME) begin
                    s_axil_rdata <= NAME;
                end else if (ra == A_STATUS) begin
                    s_axil_rdata <= status;
                end
            end
        end
    end

    wire unused = &{1'b0, w_off[1:0], w_off[11:10], q_at[QUEUE_AW], w_ext[QUEUE_AW+8:QUEUE_AW+1], REQ_W};
endmodule
