// sha_core.v -- one SHA-256 compression engine behind two streams: a
// request frame in, a response frame out. One core of a pool
// (sha_pool.v).
//
// Streams are AXI-Stream, 32 bits, the last beat of a frame marked
// (TLAST).
//
//   request    header | 16 words of a block [| 16 words of the next block ...]
//   response   header | 8 words of state (or the first 4)
//
// The header is the client's, and comes back as it went in. Two of its
// bits are read here:
//
//   [31]  the first block starts from the client's state (written into
//         every core beforehand through `ctx_we`: for this design, the
//         state after the block every hash of a key begins with);
//         otherwise from SHA-256's own starting value
//   [30]  the response carries the first four words of the state only
//
// A frame of several blocks is one message hashed in order: each block
// starts from the state the one before it left. The response is the
// state after the last.
//
// WHAT IS IN FLIP-FLOPS AND WHAT IS NOT. The eight working words of the
// compression are registers, because every round reads most of them.
// So are three words of the message schedule, which a round's sum needs
// in the same clock. Everything else is in block RAM:
//
//   the block      as it comes off the stream (two blocks' room: the next
//                  one is taken while this one is hashed, so the stream
//                  is not held for the rounds). Hashing starts with the
//                  header and reads the words as they arrive; a word
//                  that is not there yet is waited for.
//   the schedule   the sixteen words behind the round (twice, to read two
//                  of them a clock)
//   the state      between the blocks of a message, and until the
//                  response has gone: its two halves side by side
//   the client's   state, its two halves side by side
//   the header     until its response goes (four requests' room: one
//                  being hashed, one waiting, and the one before whose
//                  response may not have begun)
//
// Loading the state is four clocks, a pair of words a clock, through
// the working words' own shift (the first word of each half goes in
// last). The addition that ends a compression needs no clocks of its
// own: the eight results are the two words each of the last four rounds
// makes, so two adders add the state to them as they appear and write
// the sums back. A block is 69 clocks when the next is waiting.
//
// A response is read out of the memory a word a beat. Until it has gone
// the state it is read from must stand: a later block that gets to its
// own last four rounds first waits there.
//
// `bad` goes up, and stays up, if a frame ends anywhere but with the last
// word of a block: a client that frames wrongly has broken the
// turn-taking around this core, and whoever uses the pool must not trust
// anything after it.
module sha_core (
    input  wire         clk,
    input  wire         rst,
    // the client's state: word `ctx_at` of its eight, written when no request is in the pool
    input  wire         ctx_we,
    input  wire [2:0]   ctx_at,
    input  wire [31:0]  ctx_data,
    input  wire         s_tvalid,
    output wire         s_tready,
    input  wire [31:0]  s_tdata,
    input  wire         s_tlast,
    output wire         m_tvalid,
    input  wire         m_tready,
    output wire [31:0]  m_tdata,
    output wire         m_tlast,
    output reg          bad
);
    // SHA-256's own starting value, a half at a time: words 0..3 and 4..7.
    function [31:0] iv_a;
        input [1:0] i;
        case (i)
            2'd0: iv_a = 32'h6a09e667;
            2'd1: iv_a = 32'hbb67ae85;
            2'd2: iv_a = 32'h3c6ef372;
            default: iv_a = 32'ha54ff53a;
        endcase
    endfunction
    function [31:0] iv_e;
        input [1:0] i;
        case (i)
            2'd0: iv_e = 32'h510e527f;
            2'd1: iv_e = 32'h9b05688c;
            2'd2: iv_e = 32'h1f83d9ab;
            default: iv_e = 32'h5be0cd19;
        endcase
    endfunction

    // Round constants (FIPS 180-4, 4.2.2).
    function [31:0] kconst;
        input [5:0] i;
        begin
            case (i)
            6'd0 : kconst = 32'h428a2f98; 6'd1 : kconst = 32'h71374491; 6'd2 : kconst = 32'hb5c0fbcf; 6'd3 : kconst = 32'he9b5dba5;
            6'd4 : kconst = 32'h3956c25b; 6'd5 : kconst = 32'h59f111f1; 6'd6 : kconst = 32'h923f82a4; 6'd7 : kconst = 32'hab1c5ed5;
            6'd8 : kconst = 32'hd807aa98; 6'd9 : kconst = 32'h12835b01; 6'd10: kconst = 32'h243185be; 6'd11: kconst = 32'h550c7dc3;
            6'd12: kconst = 32'h72be5d74; 6'd13: kconst = 32'h80deb1fe; 6'd14: kconst = 32'h9bdc06a7; 6'd15: kconst = 32'hc19bf174;
            6'd16: kconst = 32'he49b69c1; 6'd17: kconst = 32'hefbe4786; 6'd18: kconst = 32'h0fc19dc6; 6'd19: kconst = 32'h240ca1cc;
            6'd20: kconst = 32'h2de92c6f; 6'd21: kconst = 32'h4a7484aa; 6'd22: kconst = 32'h5cb0a9dc; 6'd23: kconst = 32'h76f988da;
            6'd24: kconst = 32'h983e5152; 6'd25: kconst = 32'ha831c66d; 6'd26: kconst = 32'hb00327c8; 6'd27: kconst = 32'hbf597fc7;
            6'd28: kconst = 32'hc6e00bf3; 6'd29: kconst = 32'hd5a79147; 6'd30: kconst = 32'h06ca6351; 6'd31: kconst = 32'h14292967;
            6'd32: kconst = 32'h27b70a85; 6'd33: kconst = 32'h2e1b2138; 6'd34: kconst = 32'h4d2c6dfc; 6'd35: kconst = 32'h53380d13;
            6'd36: kconst = 32'h650a7354; 6'd37: kconst = 32'h766a0abb; 6'd38: kconst = 32'h81c2c92e; 6'd39: kconst = 32'h92722c85;
            6'd40: kconst = 32'ha2bfe8a1; 6'd41: kconst = 32'ha81a664b; 6'd42: kconst = 32'hc24b8b70; 6'd43: kconst = 32'hc76c51a3;
            6'd44: kconst = 32'hd192e819; 6'd45: kconst = 32'hd6990624; 6'd46: kconst = 32'hf40e3585; 6'd47: kconst = 32'h106aa070;
            6'd48: kconst = 32'h19a4c116; 6'd49: kconst = 32'h1e376c08; 6'd50: kconst = 32'h2748774c; 6'd51: kconst = 32'h34b0bcb5;
            6'd52: kconst = 32'h391c0cb3; 6'd53: kconst = 32'h4ed8aa4a; 6'd54: kconst = 32'h5b9cca4f; 6'd55: kconst = 32'h682e6ff3;
            6'd56: kconst = 32'h748f82ee; 6'd57: kconst = 32'h78a5636f; 6'd58: kconst = 32'h84c87814; 6'd59: kconst = 32'h8cc70208;
            6'd60: kconst = 32'h90befffa; 6'd61: kconst = 32'ha4506ceb; 6'd62: kconst = 32'hbef9a3f7; 6'd63: kconst = 32'hc67178f2;
            endcase
        end
    endfunction

    // ---- taking requests in ----------------------------------------------------------
    // A block goes into one of two banks of the block memory; a bank is
    // `full` from its sixteenth word until its block has been hashed.
    // With each full bank: whether its block is its frame's first and its
    // last, the two header bits, and where the frame's header is kept.
    reg          ih;                    // the next beat is a header
    reg          ib;                    // the bank being filled
    reg [3:0]    iw;                    //   and the word of it
    reg          ifirst;                // the block being filled is its frame's first
    reg [1:0]    islot;                 // where the header of the frame coming in is kept
    reg          ictx, ishort;          //   and its two bits
    reg [1:0]    full, bfirst, blast, bctx, bshort;
    reg [1:0]    bslot [0:1];
    reg [3:0]    hbusy;                 // a header is kept there, its response not yet begun

    assign s_tready = ih ? (!full[ib] && !hbusy[islot]) : !full[ib];
    wire         s_beat  = s_tvalid && s_tready;
    wire         h_take  = s_beat && ih;
    wire         w_take  = s_beat && !ih;

    // ---- hashing ---------------------------------------------------------------------
    localparam [1:0] C_IDLE = 2'd0, C_LOAD = 2'd1, C_RUN = 2'd2, C_FIN = 2'd3;
    localparam [1:0] FROM_IV = 2'd0, FROM_CTX = 2'd1, FROM_H = 2'd2;
    reg [1:0]    cs;
    reg          cb;                    // the bank being hashed
    reg [2:0]    lc;                    // loading: the clock of it
    reg [5:0]    t;                     // the round being done
    reg [31:0]   a, b, c, d, e, f, g, h;
    reg [31:0]   wt;                    // the schedule's word for round t
    reg [31:0]   wp;                    //   the one before it
    reg [31:0]   q16;                   //   and the one sixteen before the next
    // What the state's memories were asked for a clock ago, and so what
    // their answer is now: a pair to load, or a pair to add the results to.
    reg          ld_v, sm_v;
    reg [1:0]    f_src, f_idx;

    // A response is being sent, or waits to be.
    reg          rsp;
    reg          rshort;
    reg [1:0]    rslot;
    reg [3:0]    rn;                    // the beat on offer: 0 the header, then the words
    reg          rv;                    //   and it is there

    function [1:0] source;              // where a block's starting state is
        input first_block;
        input from_ctx;
        source = !first_block ? FROM_H : from_ctx ? FROM_CTX : FROM_IV;
    endfunction

    // A bank can be begun on as soon as its frame's header is in. How many
    // of its words are in, and (until all are) what the header said.
    wire         nb       = !cb;
    wire [1:0]   coming   = {ib, !ib} & {2{!ih}};                    // the bank being filled, if one is
    wire [1:0]   there    = full | coming;
    wire         starting = (cs == C_IDLE && there[cb]) || (cs == C_FIN && there[nb]);
    wire         sb       = (cs == C_FIN) ? nb : cb;                 // the bank that is starting
    wire [4:0]   have     = full[cb] ? 5'd16 : coming[cb] ? {1'b0, iw} : 5'd0;
    wire         sfirst   = full[sb] ? bfirst[sb] : ifirst;
    wire         sctx     = full[sb] ? bctx[sb] : ictx;
    wire         cfirst   = full[cb] ? bfirst[cb] : ifirst;
    wire         cctx     = full[cb] ? bctx[cb] : ictx;
    // The block's words are read two ahead of the round that uses them: a
    // clock that would read one not yet written waits. The last four rounds
    // add to the state; a response still to go is read from it, so they
    // wait for it.
    wire         starve   = (t <= 6'd13) && (have <= {1'b0, t[3:0]} + 5'd2);
    wire         hold     = (t == 6'd60) && rsp;
    wire         step     = (cs == C_RUN) && !hold && !starve;
    wire         closing  = step && (t >= 6'd60);
    wire         l_adv    = (cs == C_LOAD) && !(lc == 3'd3 && have == 5'd0) && !(lc == 3'd4 && have <= 5'd1);
    wire         loading  = l_adv && (lc < 3'd4);
    wire [1:0]   want_src = starting ? source(sfirst, sctx) : source(cfirst, cctx);
    wire [1:0]   want_idx = starting ? 2'd3 : (cs == C_LOAD) ? (2'd3 - lc[1:0]) : ~t[1:0];

    // ---- one round ---------------------------------------------------------
    wire [31:0] big1 = {e[5:0], e[31:6]} ^ {e[10:0], e[31:11]} ^ {e[24:0], e[31:25]};
    wire [31:0] ch   = (e & f) ^ (~e & g);
    wire [31:0] big0 = {a[1:0], a[31:2]} ^ {a[12:0], a[31:13]} ^ {a[21:0], a[31:22]};
    wire [31:0] maj  = (a & b) ^ (a & c) ^ (b & c);
    wire [31:0] t1   = h + big1 + ch + kconst(t) + wt;
    wire [31:0] t2   = big0 + maj;

    // ---- the message schedule: the word for round t+1 ------------------------------
    wire [31:0] buf_q, q7, q15;
    wire [31:0] sml0 = {q15[6:0], q15[31:7]} ^ {q15[17:0], q15[31:18]} ^ {3'b000, q15[31:3]};
    wire [31:0] sml1 = {wp[16:0], wp[31:17]} ^ {wp[18:0], wp[31:19]} ^ {10'b0, wp[31:10]};
    wire [31:0] wnext = sml1 + q7 + sml0 + q16;

    // ---- memories --------------------------------------------------------------------
    // The block: read two words ahead of the round that uses them; in a
    // clock that waits, the word in hand is read again.
    wire [3:0]  ahead = (cs == C_LOAD) ? {3'd0, lc[2]} : step ? (t[3:0] + 4'd2) : (t[3:0] + 4'd1);
    node_ram #(.AW(5), .DW(32)) u_block (
        .clk(clk), .we(w_take), .waddr({ib, iw}), .wdata(s_tdata), .raddr({cb, ahead}), .q(buf_q));
    // The schedule: each round's word written as it is used, and read again
    // six rounds later and fourteen (asked for a round ahead; in a clock
    // that waits, what is in hand is read again).
    node_ram #(.AW(4), .DW(32)) u_w7 (
        .clk(clk), .we(step), .waddr(t[3:0]), .wdata(wt), .raddr(t[3:0] - (step ? 4'd5 : 4'd6)), .q(q7));
    node_ram #(.AW(4), .DW(32)) u_w15 (
        .clk(clk), .we(step), .waddr(t[3:0]), .wdata(wt), .raddr(t[3:0] - (step ? 4'd13 : 4'd14)), .q(q15));
    // The client's state.
    wire [31:0] ca_q, ce_q, ha_q, he_q;
    node_ram #(.AW(2), .DW(32)) u_ca (
        .clk(clk), .we(ctx_we && !ctx_at[2]), .waddr(ctx_at[1:0]), .wdata(ctx_data), .raddr(want_idx), .q(ca_q));
    node_ram #(.AW(2), .DW(32)) u_ce (
        .clk(clk), .we(ctx_we && ctx_at[2]), .waddr(ctx_at[1:0]), .wdata(ctx_data), .raddr(want_idx), .q(ce_q));
    // The state between blocks and until the response has gone.
    wire [31:0] st_a = (f_src == FROM_IV) ? iv_a(f_idx) : (f_src == FROM_CTX) ? ca_q : ha_q;
    wire [31:0] st_e = (f_src == FROM_IV) ? iv_e(f_idx) : (f_src == FROM_CTX) ? ce_q : he_q;
    wire [31:0] sum_a = st_a + a;
    wire [31:0] sum_e = st_e + e;
    // The response's beat to read: the one on offer, or the next when that one is being taken.
    wire        r_take  = rsp && rv && m_tready;
    wire [1:0]  r_at    = r_take ? (rn[1:0] + 2'd1) : rn[1:0];
    wire [1:0]  r_word  = r_at - 2'd1;                               // the word of its half
    node_ram #(.AW(2), .DW(32)) u_ha (
        .clk(clk), .we(sm_v), .waddr(f_idx), .wdata(sum_a),
        .raddr(rsp ? r_word : want_idx), .q(ha_q));
    node_ram #(.AW(2), .DW(32)) u_he (
        .clk(clk), .we(sm_v), .waddr(f_idx), .wdata(sum_e),
        .raddr(rsp ? r_word : want_idx), .q(he_q));
    // The headers, each until its response begins.
    wire [31:0] hdr_q;
    node_ram #(.AW(2), .DW(32)) u_hdr (
        .clk(clk), .we(h_take), .waddr(islot), .wdata(s_tdata), .raddr(rslot), .q(hdr_q));

    assign m_tvalid = rsp && rv;
    assign m_tdata  = (rn == 4'd0) ? hdr_q : (rn >= 4'd5) ? he_q : ha_q;
    assign m_tlast  = (rn == (rshort ? 4'd4 : 4'd8));

    // Datapath: no reset, every register is loaded before it is used.
    always @(posedge clk) begin
        if (ld_v) begin                                  // a pair of the starting state shifted in
            a <= st_a;
            b <= a;
            c <= b;
            d <= c;
            e <= st_e;
            f <= e;
            g <= f;
            h <= g;
        end else if (step) begin
            a <= t1 + t2;
            b <= a;
            c <= b;
            d <= c;
            e <= d + t1;
            f <= e;
            g <= f;
            h <= g;
        end
        if (step) begin
            wp  <= wt;
            q16 <= q15;
            wt  <= (t < 6'd15) ? buf_q : wnext;
        end else if (ld_v && f_idx == 2'd0) begin
            wt  <= buf_q;                                // with the last pair, the block's first word
        end
    end

    always @(posedge clk) begin
        ld_v  <= starting || loading;
        sm_v  <= closing;
        f_src <= want_src;
        f_idx <= want_idx;
        if (rst) begin
            ih    <= 1'b1;
            ib    <= 1'b0;
            islot <= 2'd0;
            full  <= 2'b00;
            hbusy <= 4'b0000;
            cs    <= C_IDLE;
            cb    <= 1'b0;
            t     <= 6'd0;
            ld_v  <= 1'b0;
            sm_v  <= 1'b0;
            rsp   <= 1'b0;
            rv    <= 1'b0;
            bad   <= 1'b0;
        end else begin
            // A request coming in: its header kept, its blocks into the banks in turn.
            if (h_take) begin
                hbusy[islot] <= 1'b1;
                ictx   <= s_tdata[31];
                ishort <= s_tdata[30];
                ifirst <= 1'b1;
                iw     <= 4'd0;
                if (s_tlast) bad <= 1'b1;                // a header and nothing after it
                else         ih  <= 1'b0;
            end
            if (w_take) begin
                iw <= iw + 4'd1;
                if (iw == 4'd15) begin
                    full[ib]   <= 1'b1;
                    bfirst[ib] <= ifirst;
                    blast[ib]  <= s_tlast;
                    bctx[ib]   <= ictx;
                    bshort[ib] <= ishort;
                    bslot[ib]  <= islot;
                    ib         <= !ib;
                    ifirst     <= 1'b0;
                    if (s_tlast) begin
                        ih    <= 1'b1;
                        islot <= islot + 2'd1;
                    end
                end else if (s_tlast) begin
                    bad <= 1'b1;                         // a frame that ends inside a block
                end
            end

            // A block: its state loaded, sixty-four rounds, and on to the next if it is there.
            case (cs)
                C_IDLE: if (starting) begin
                    lc <= 3'd1;
                    cs <= C_LOAD;
                end
                C_LOAD: if (l_adv) begin
                    lc <= lc + 3'd1;
                    if (lc == 3'd4) begin
                        t  <= 6'd0;
                        cs <= C_RUN;
                    end
                end
                C_RUN: if (step) begin
                    t <= t + 6'd1;
                    if (t == 6'd63) cs <= C_FIN;
                end
                default: begin                           // C_FIN: the last sum is being written
                    full[cb] <= 1'b0;
                    cb       <= nb;
                    t        <= 6'd0;
                    if (blast[cb]) begin                 // the frame is hashed: its response
                        rsp    <= 1'b1;
                        rn     <= 4'd0;
                        rv     <= 1'b0;
                        rshort <= bshort[cb];
                        rslot  <= bslot[cb];
                    end
                    lc <= 3'd1;
                    cs <= starting ? C_LOAD : C_IDLE;
                end
            endcase

            // A response going out, a word a beat.
            if (rsp) begin
                rv <= 1'b1;
                if (r_take) begin
                    rn <= rn + 4'd1;
                    if (rn == 4'd0) hbusy[rslot] <= 1'b0;
                    if (m_tlast) begin
                        rsp <= 1'b0;
                        rv  <= 1'b0;
                    end
                end
            end
        end
    end
endmodule
