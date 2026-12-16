// hash_engine.v -- hashing as a service, for several clients.
//
//   clients' requests -> SHARE -> MESSAGE FORMER -> POOL of cores -> (a register) -> answers back to each client
//
// A client asks with a frame on its request stream and is answered with
// a frame on its response stream; it need not wait for an answer before
// asking again. The frames:
//
//   request    header | six words of address | four words a value ...     (formed into blocks here)
//          or  header | sixteen words a block ...                         (header bit 29: as it is)
//   response   header | eight words of state, or the first four
//              (with every beat: `rs_head`, it is the header; else
//              `rs_idx`, which word it is)
//
// Header bits read on the way: [31] start from the key's start state (else
// SHA-256's own); [30] four words of answer; [29] the request is blocks
// already; [28:26] the client's number, by which its answer finds its
// way back; [25] the value is the key's secret seed, which the message
// former has (so the request is a header and an address, no more). Bits
// [24:8] are the client's own note, and come back as they went. Bits
// [7:0] are the engine's: it numbers every request as it
// takes it, and the answers must come back with those numbers in order.
//
// Requests are taken a frame at a time from whoever has one. The pool
// answers in the order it was asked, whoever asked; that is checked
// here, once, for every client (`bad`, and it stays: nothing after an
// answer out of turn can be trusted).
//
// The key's start state (the state SHA-256 is in after the block every
// hash of a key begins with) is written into every core, and the key's
// seed into the message former (`ctx_we`, `seed_we`), by the one client
// that has them, each time it loads the engine: when a key is made,
// when its tree is prepared, and for each stateless signature. Nothing
// else may be asked meanwhile; that is the control's order of the work,
// and is not checked here. Neither is ever cleared, by a reset or
// otherwise: the seed stays in the message former's memory, and a
// secret's block in the memory of the core that hashed it, until they
// are overwritten.
//
// What `bad` does and does not do: it is a flag that stays. Nothing is
// stopped by it. Whoever uses the engine reports its operation as failed
// if the flag is up at the end, and every operation after it, until reset.
//
// A CLIENT MUST NOT HOLD AN ANSWER BACK while it waits for the engine
// to take a request of its own: the engine cannot take requests for
// ever with its answers not taken. So a client reserves room for every
// answer before it asks, and takes it when it comes; it may make an
// answer wait only for something that does not itself wait for the
// engine.
module hash_engine #(
    parameter CORES   = 2,
    parameter CLIENTS = 5
) (
    input  wire                  clk,
    input  wire                  rst,
    input  wire                  ctx_we,
    input  wire                  seed_we,
    input  wire [2:0]            ctx_at,
    input  wire [31:0]           ctx_data,
    input  wire [CLIENTS-1:0]    rq_tvalid,
    output wire [CLIENTS-1:0]    rq_tready,
    input  wire [32*CLIENTS-1:0] rq_tdata,
    input  wire [CLIENTS-1:0]    rq_tlast,
    output wire [CLIENTS-1:0]    rs_tvalid,
    input  wire [CLIENTS-1:0]    rs_tready,
    output wire [31:0]           rs_tdata,       // the same for every client
    output wire                  rs_tlast,
    output wire                  rs_head,
    output reg  [2:0]            rs_idx,
    output wire                  bad
);
    wire        a_tvalid, a_tready, a_tlast, f_tvalid, f_tready, f_tlast, c_tvalid, c_tready, c_tlast, p_tvalid, p_tready;
    wire [31:0] a_tdata, f_tdata, c_tdata;

    axis_frame_mux #(.W(32), .N(CLIENTS)) u_share (
        .clk(clk), .rst(rst), .s_tvalid(rq_tvalid), .s_tready(rq_tready), .s_tdata(rq_tdata), .s_tlast(rq_tlast),
        .m_tvalid(a_tvalid), .m_tready(a_tready), .m_tdata(a_tdata), .m_tlast(a_tlast));

    // Every request is numbered as it is taken: the number goes in its header.
    reg         a_mid;
    reg [7:0]   sent, back;
    reg         turn_bad;
    wire        pool_bad;
    wire [31:0] a_word = a_mid ? a_tdata : {a_tdata[31:8], sent};

    msg_former u_former (
        .clk(clk), .rst(rst), .seed_we(seed_we), .seed_at(ctx_at[1:0]), .seed_data(ctx_data),
        .s_tvalid(a_tvalid), .s_tready(a_tready), .s_tdata(a_word), .s_tlast(a_tlast),
        .m_tvalid(f_tvalid), .m_tready(f_tready), .m_tdata(f_tdata), .m_tlast(f_tlast));

    sha_pool #(.N(CORES)) u_pool (
        .clk(clk), .rst(rst), .ctx_we(ctx_we), .ctx_at(ctx_at), .ctx_data(ctx_data),
        .s_tvalid(f_tvalid), .s_tready(f_tready), .s_tdata(f_tdata), .s_tlast(f_tlast),
        .m_tvalid(c_tvalid), .m_tready(c_tready), .m_tdata(c_tdata), .m_tlast(c_tlast), .bad(pool_bad));
    assign bad = pool_bad || turn_bad;

    // (An answer comes out of a core's memory and through the collector: it
    // is registered here before anyone looks at whose it is.)
    axis_skid #(.W(33)) u_reg (
        .clk(clk), .rst(rst), .s_tvalid(c_tvalid), .s_tready(c_tready), .s_tdata({c_tlast, c_tdata}),
        .m_tvalid(p_tvalid), .m_tready(p_tready), .m_tdata({rs_tlast, rs_tdata}));

    // An answer goes to the client its header names: read at the first
    // beat, kept to the last. (A header that named no client would be
    // offered to nobody and never taken: the engine would stop there, and
    // the operation with it. Nothing times out.)
    reg         mid;
    reg [2:0]   kept;
    wire [2:0]  who = mid ? kept : rs_tdata[28:26];
    genvar g;
    generate
        for (g = 0; g < CLIENTS; g = g + 1) begin : g_back
            assign rs_tvalid[g] = p_tvalid && ({29'd0, who} == g);
        end
    endgenerate
    assign p_tready = rs_tready[who];
    assign rs_head  = !mid;
    always @(posedge clk) begin
        if (rst) begin
            mid      <= 1'b0;
            a_mid    <= 1'b0;
            sent     <= 8'd0;
            back     <= 8'd0;
            turn_bad <= 1'b0;
        end else begin
            if (a_tvalid && a_tready) begin
                a_mid <= !a_tlast;
                if (!a_mid) sent <= sent + 8'd1;
            end
            if (p_tvalid && p_tready) begin
                mid    <= !rs_tlast;
                kept   <= who;
                rs_idx <= mid ? (rs_idx + 3'd1) : 3'd0;
                if (!mid) begin                          // an answer's header: is it the next one owed?
                    back <= back + 8'd1;
                    if (rs_tdata[7:0] != back) turn_bad <= 1'b1;
                end
            end
        end
    end
endmodule
