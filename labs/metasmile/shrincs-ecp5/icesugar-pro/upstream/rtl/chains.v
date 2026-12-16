// chains.v -- hash chains, side by side: one-time keys, and the leaves of
// the few-time trees.
//
// A CHAIN starts from a secret (a hash of the key's seed and of an
// address; the hash engine has the seed, and is asked by address) and is
// hashed forward:
//
//   secret -> v1 -> v2 -> ... -> its top
//
// Two things in the scheme are rows of chains.
//
// A ONE-TIME KEY signs exactly 16 bytes, read as 32 digits of four bits.
// It is 32 chains of fifteen steps, one a digit. The tops of all the
// chains hashed together are the key's public half: a "leaf". To sign,
// give for each chain the value it has after as many steps as its digit
// says. Whoever checks hashes each value the rest of the way, hashes the
// tops, and must arrive at the leaf. A value can be stepped forward by
// anyone and backward by no one, so a forger could only raise digits;
// two things stop that. On the stateful path the 16 bytes are chosen (by
// grinding, in msg_hash.v) so that their digits add up to exactly 240.
// On the stateless path three more chains sign 480 less the digits'
// sum, so there are 35.
//
// A FEW-TIME LEAF is a chain of one step: a secret, and the hash of that
// secret, which is the leaf. A few-time tree has 2**FORS_HEIGHT of them,
// and the signature gives the secret of the one the digest picks. They
// are made a row of 32 at a time, each top going out as a leaf.
//
// The few-time key's public value is the hash of its ten trees' roots;
// that is one more hash of "values kept here, side by side", like a
// one-time key's tops, and it is what the first one-time key above signs.
//
// So, three things to do, one at a time (a one-clock pulse when `idle`):
//
//   go_key    one one-time key: its leaf out; and, with `sign`, the chain
//             values that sign the 16 bytes last put in
//   go_tree   every leaf of few-time tree `ft`, in order, out; and the
//             secret of leaf `pick` as it goes by
//   go_pk     the hash of the ten roots that have been put in: it becomes
//             the 16 bytes to sign
//
// Where the work is, is the control's to say, and is read here while the
// work goes on (the numbers stay as they are until `idle` again):
//
//   sl        a one-time key of the stateless path (35 chains), or 0
//   apos      the first nine bytes of every address: for a stateful key
//             its height and index; else the layer and the tree's number
//   w1        a stateless one-time key's number in its tree
//   depth     the stateful tree's depth (it is in a stateful secret's address)
//   kyw, ft, pick   for the few-time trees: the one-time key they hang
//             under, which of the ten, and the leaf picked in it
//
// A node comes in, four words on a stream: with `keep`, the root of the
// few-time tree just made, to be kept for `go_pk`; otherwise 16 bytes to
// sign. Leaves go out on a stream; the values a signature has, on
// another, each with its slot there (the chain's number; 0 for a
// few-time secret).
//
// HOW. The chains of a row do not depend on one another, so they are
// made side by side: a request for every chain's secret, one after
// another without waiting, then for every chain's next step as the value
// it steps comes back, round by round. Requests and answers both go in
// that order, so "its value is here" is a comparison of two counters. The
// values sit in one memory, four words each, a chain's at its number.
//
// Header, beyond the engine's bits: [24] a hash of many values (the
// tops, the roots), [23:20] the round, [19:14] the chain. Answers come in
// the order asked, so the header owed with each is known: any other is
// `bad`, and stays so.
module chains #(
    parameter FORS_HEIGHT = 13,
    parameter [2:0] ID    = 3'd1
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         go_key,
    input  wire         go_tree,
    input  wire         go_pk,
    input  wire         sl,
    input  wire         sign,
    input  wire         keep,
    input  wire [71:0]  apos,
    input  wire [31:0]  w1,
    input  wire [7:0]   depth,
    input  wire [31:0]  kyw,
    input  wire [3:0]   ft,
    input  wire [12:0]  pick,
    output wire         idle,
    output reg          bad,
    // a node in: 16 bytes to sign, or a root to keep
    input  wire         m_tvalid,
    output wire         m_tready,
    input  wire [31:0]  m_tdata,
    // leaves out
    output wire         o_tvalid,
    input  wire         o_tready,
    output wire [31:0]  o_tdata,
    output wire         o_tlast,
    // the values a signature has, out
    output wire         v_tvalid,
    input  wire         v_tready,
    output wire [31:0]  v_tdata,
    output wire         v_tlast,
    output wire [5:0]   v_slot,
    // the hash engine
    output wire         rq_tvalid,
    input  wire         rq_tready,
    output wire [31:0]  rq_tdata,
    output wire         rq_tlast,
    input  wire         rs_tvalid,
    output wire         rs_tready,
    input  wire [31:0]  rs_tdata,
    input  wire         rs_tlast,
    input  wire         rs_head,
    input  wire [2:0]   rs_idx
);
    // Scheme parameters: the address types.
    localparam [7:0] T_CHAIN = 8'd16, T_LEAF = 8'd17, T_PRF = 8'd21;
    localparam [7:0] T_SLCHAIN = 8'd0, T_SLLEAF = 8'd1, T_SLPRF = 8'd5;
    localparam [7:0] T_FTREE = 8'd3, T_FROOTS = 8'd4, T_FPRF = 8'd6;
    // A row of few-time leaves: 32, or the whole tree if it has fewer.
    localparam integer ROW_H   = (FORS_HEIGHT < 5) ? FORS_HEIGHT : 5;
    localparam integer I_ROW   = 1 << ROW_H;
    localparam [5:0]   ROW     = I_ROW[5:0];
    localparam integer I_TREE  = 1 << FORS_HEIGHT;
    localparam [13:0]  LEAVES  = I_TREE[13:0];
    localparam [7:0]   ROOTS   = 8'hc0;        // where the ten roots are kept

    reg          run;
    reg          few;                   // the work in hand is a few-time tree
    reg          pk;                    //   or the roots' hash (else: a one-time key)
    reg [12:0]   base;                  // a few-time tree: the first leaf of the row in hand
    wire [5:0]   last_chain = few ? (ROW - 6'd1) : sl ? 6'd34 : 6'd31;
    wire [3:0]   last_round = few ? 4'd1 : 4'd15;
    assign idle = !run;

    // ---- the 16 bytes to sign: their digits ------------------------------------------
    // Kept as they came, four words: from outside, or the roots' hash made
    // here. A chain's digit is four bits of one of them; the last three
    // chains of a stateless key have the digits of 480 less the others' sum.
    reg [1:0]    mi;
    reg [31:0]   mw;
    reg          mv;
    reg [8:0]    msum;
    function [8:0] sum8;
        input [31:0] x;
        sum8 = (({5'd0, x[31:28]} + {5'd0, x[27:24]}) + ({5'd0, x[23:20]} + {5'd0, x[19:16]}))
             + (({5'd0, x[15:12]} + {5'd0, x[11:8]}) + ({5'd0, x[7:4]} + {5'd0, x[3:0]}));
    endfunction
    wire         rs_word;               // (below) a word of an answer, taken
    reg          s_done;                // (below) every chain's every answer is in
    assign m_tready = keep ? !run : 1'b1;
    wire         root_w  = m_tvalid && m_tready && keep;
    wire         own_w   = rs_word && pk;                      // the roots' hash arriving
    wire         sign_w  = (m_tvalid && !keep) || own_w;
    wire [31:0]  sign_d  = own_w ? rs_tdata : m_tdata;
    wire [8:0]   csum = 9'd480 - msum;
    wire [31:0]  dq;
    reg [5:0]    si;                    // (below) the chain whose value is arriving
    node_ram #(.AW(2), .DW(32)) u_msg (
        .clk(clk), .we(sign_w), .waddr(mi), .wdata(sign_d), .raddr(si[4:3]), .q(dq));
    reg [3:0]    dnib;
    always @* begin
        case (si[2:0])
            3'd0:    dnib = dq[31:28];
            3'd1:    dnib = dq[27:24];
            3'd2:    dnib = dq[23:20];
            3'd3:    dnib = dq[19:16];
            3'd4:    dnib = dq[15:12];
            3'd5:    dnib = dq[11:8];
            3'd6:    dnib = dq[7:4];
            default: dnib = dq[3:0];
        endcase
    end
    wire [3:0]   digit = !si[5] ? dnib : (si[1:0] == 2'd0) ? {3'd0, csum[8]} : (si[1:0] == 2'd1) ? csum[7:4] : csum[3:0];

    // ---- requests ----------------------------------------------------------------
    // The next is chain `qi` of round `qr` (round 0 is the secret): in order
    // within a round, rounds in order. It can go when the value it steps is
    // here. After the last of a one-time key's: the hash of its tops.
    reg [5:0]    qi;
    reg [3:0]    qr;
    reg          q_done;                // every chain's every request has gone
    reg          fin_sent;              //   and the hash of many
    reg [5:0]    fi;                    // the request being sent
    reg [3:0]    fr;
    reg          ffin;
    reg [3:0]    sr;                    // the round whose answers are arriving
    wire         s_busy, s_sent, o_busy, o_done;
    wire [7:0]   s_at;
    wire [1:0]   o_at;
    wire         here      = (qr == 4'd0) || (sr == qr) || (sr + 4'd1 == qr && si > qi);
    wire         ask_chain = run && !s_busy && !q_done && here;
    wire         ask_fin   = run && !few && !s_busy && q_done && s_done && !fin_sent;

    // The address: nine bytes of position, a type, and three words. For a
    // one-time key: its number (a stateless one's), which chain, how many
    // steps it has had. For a few-time leaf: the one-time key the trees
    // hang under, and the leaf's number across all ten trees.
    wire         secret = !ffin && (fr == 4'd0);
    wire [16:0]  at = ({13'd0, ft} << FORS_HEIGHT) | {4'd0, base | {7'd0, fi}};
    wire [7:0]   ty = few    ? (secret ? T_FPRF : T_FTREE) :
                      pk     ? T_FROOTS :
                      ffin   ? (sl ? T_SLLEAF  : T_LEAF) :
                      secret ? (sl ? T_SLPRF   : T_PRF)  :
                               (sl ? T_SLCHAIN : T_CHAIN);
    wire [31:0]  a1 = (few || pk) ? kyw : sl ? w1 : secret ? {8'd0, depth, 16'd0} : 32'd0;
    wire [31:0]  a2 = (few || pk || ffin) ? 32'd0 : {26'd0, fi};
    wire [31:0]  a3 = few ? {15'd0, at} : (pk || ffin || secret) ? 32'd0 : {28'd0, fr - 4'd1};
    wire [31:0]  header = {3'b110, ID, secret, ffin, fr, fi, 14'd0};
    wire [7:0]   nwords = !ffin ? (secret ? 8'd0 : 8'd4) : pk ? 8'd40 : {last_chain + 6'd1, 2'b00};
    wire [31:0]  vq;
    req_sender u_send (
        .clk(clk), .rst(rst), .start(ask_chain || ask_fin), .header(header), .address({apos, ty, a1, a2, a3}),
        .nwords(nwords), .busy(s_busy), .done(s_sent), .v_at(s_at), .v_q(vq),
        .m_tvalid(rq_tvalid), .m_tready(rq_tready), .m_tdata(rq_tdata), .m_tlast(rq_tlast));

    // ---- answers ---------------------------------------------------------------------
    // Chain `si` of round `sr`, and after the last of them the hash of
    // many. A value a signature has is given out as it is kept: the answer
    // waits, word by word, until it is taken.
    wire [1:0]   sj = rs_idx[1:0];
    wire [23:0]  owed    = {3'b110, ID, !s_done && (sr == 4'd0), s_done, s_done ? 10'd0 : {sr, si}, 6'd0};
    // (A one-time key's chain's digit is read from the memory when the
    // chain's turn comes and registered: so there is a clock's pause after
    // each of its answers, in which that is done, before the next is looked at.)
    reg [3:0]    digit_r;
    reg          pause;
    wire         tapping = !rs_head && !s_done &&
                           (few ? ((sr == 4'd0) && ((base | {7'd0, si}) == pick)) : (sign && (sr == digit_r)));
    assign rs_tready = !pause && (!tapping || v_tready);
    assign v_tvalid  = rs_tvalid && tapping;
    assign v_tdata   = rs_tdata;
    assign v_tlast   = (sj == 2'd3);
    assign v_slot    = few ? 6'd0 : si;
    wire         rs_beat = rs_tvalid && rs_tready;
    assign rs_word = rs_beat && !rs_head;
    wire         rs_end  = rs_beat && rs_tlast;

    // ---- the values; the roots kept; leaves out ------------------------------------------
    // A one-time key's leaf (the answer to the hash of its tops, kept in
    // place 0), or a row's tops one after another.
    reg          outp;
    reg [5:0]    oi;
    reg          o_go;
    reg [1:0]    tw;
    reg [3:0]    rc;                    // the roots put in so far
    words_out u_out (
        .clk(clk), .rst(rst), .start(o_go), .busy(o_busy), .done(o_done),
        .v_at(o_at), .v_q(vq), .m_tvalid(o_tvalid), .m_tready(o_tready), .m_tdata(o_tdata), .m_tlast(o_tlast));
    node_ram #(.AW(8), .DW(32)) u_val (
        .clk(clk), .we((rs_word && !pk) || root_w),
        .waddr(root_w ? (ROOTS + {2'd0, rc, tw}) : {s_done ? 6'd0 : si, sj}),
        .wdata(root_w ? m_tdata : rs_tdata),
        .raddr(o_busy ? {oi, o_at} : !ffin ? {fi, s_at[1:0]} : pk ? (ROOTS + s_at) : s_at), .q(vq));

    wire unused = &{1'b0, s_sent, rs_idx[2]};

    always @(posedge clk) begin
        o_go <= 1'b0;
        // The 16 bytes to sign, as they come in; their sum a clock behind.
        mv <= sign_w;
        if (mv) msum <= msum + sum8(mw);
        if (sign_w) begin
            mi <= mi + 2'd1;
            mw <= sign_d;
            if (mi == 2'd0) msum <= 9'd0;
        end
        if (root_w) begin
            tw <= tw + 2'd1;
            if (tw == 2'd3) rc <= rc + 4'd1;
        end
        digit_r <= digit;
        pause   <= rs_end && !few && !pk;

        if (rst) begin
            run     <= 1'b0;
            bad     <= 1'b0;
            outp    <= 1'b0;
            mi      <= 2'd0;
            mv      <= 1'b0;
            tw      <= 2'd0;
            rc      <= 4'd0;
        end else begin
            if (ask_chain || ask_fin) begin
                ffin   <= ask_fin;
                fi     <= ask_fin ? 6'd0 : qi;
                fr     <= ask_fin ? 4'd0 : qr;
            end
            if (ask_fin) fin_sent <= 1'b1;
            if (ask_chain) begin
                qi <= (qi == last_chain) ? 6'd0 : (qi + 6'd1);
                if (qi == last_chain) begin
                    qr <= qr + 4'd1;
                    if (qr == last_round) q_done <= 1'b1;
                end
            end

            if (rs_beat && (rs_head ? (rs_tdata[31:8] != owed || rs_tlast) : (rs_tlast != (sj == 2'd3)))) bad <= 1'b1;
            if (rs_end) begin
                if (!s_done) begin                       // a chain's value is in
                    si <= (si == last_chain) ? 6'd0 : (si + 6'd1);
                    if (si == last_chain) begin
                        sr <= sr + 4'd1;
                        if (sr == last_round) begin
                            s_done <= 1'b1;
                            if (few) begin               // a row's last leaf: out with the row
                                outp <= 1'b1;
                                oi   <= 6'd0;
                                o_go <= 1'b1;
                            end
                        end
                    end
                end else if (pk) begin                   // the roots' hash is in (it went where what is signed goes)
                    run <= 1'b0;
                    rc  <= 4'd0;
                end else begin                           // the tops' hash is in: it is the leaf, and goes out
                    outp <= 1'b1;
                    oi   <= 6'd0;
                    o_go <= 1'b1;
                end
            end

            if (outp && o_done) begin
                if (!few) begin                          // the leaf has gone
                    outp <= 1'b0;
                    run  <= 1'b0;
                end else if (oi != last_chain) begin     // the row's next leaf
                    oi   <= oi + 6'd1;
                    o_go <= 1'b1;
                end else begin
                    outp <= 1'b0;
                    if ({1'b0, base} + {8'd0, ROW} == LEAVES) begin
                        run <= 1'b0;                     // that was the tree
                    end else begin                       // the next row
                        base   <= base + {7'd0, ROW};
                        qi     <= 6'd0;
                        qr     <= 4'd0;
                        q_done <= 1'b0;
                        si     <= 6'd0;
                        sr     <= 4'd0;
                        s_done <= 1'b0;
                    end
                end
            end

            if ((go_key || go_tree || go_pk) && !run) begin
                run      <= 1'b1;
                few      <= go_tree;
                pk       <= go_pk;
                base     <= 13'd0;
                qi       <= 6'd0;
                qr       <= 4'd0;
                q_done   <= go_pk;                       // (the roots' hash has no chains before it)
                fin_sent <= 1'b0;
                si       <= 6'd0;
                sr       <= 4'd0;
                s_done   <= go_pk;
            end
        end
    end
endmodule
