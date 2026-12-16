// spine.v -- the stateful tree: built once and kept; then, for a
// signature, the nodes beside one leaf's path, and the fold up to the
// root.
//
// The stateful tree is not balanced. It is a spine with one one-time key
// hanging off at every depth:
//
//             root
//            /    \
//        spine 1   leaf 1         signature 0 signs with leaf 1
//        /    \
//    spine 2   leaf 2             signature 1 with leaf 2
//      ...
//    /       \
//  bottom    leaf D               signatures D - 1 and D: leaf D, and the bottom one
//
// The node above two nodes is their hash, a "join", as in any tree; the
// spine node at depth k - 1 is the join of the spine node and the leaf at
// depth k. So the first signatures' leaves are near the root, and what
// proves them is short: the leaf at depth k needs the spine node beside
// it and the k - 1 leaves above. That is why a key's first signature is
// 548 bytes and its last 4,619.
//
// Every one of these nodes depends on the key alone. So they are all
// computed once (`go_build`: the leaves come in from the one-time-key
// box, bottom first, then depth D up to depth 1) and kept in a memory
// here; the root of that is the key's stateful root. A signature
// (`go_path`) then only reads: the signing leaf comes in, the nodes
// beside its path go out one by one (each with its place in the row),
// each is joined into the fold, and the root arrived at goes out to be
// held against the key's.
//
//   depth   the tree's depth D
//   ld      the signing leaf's depth, and
//   lidx    its index: 1, or 0 for the bottom leaf
//
// One join is out at a time here.
module spine #(
    parameter [2:0] ID = 3'd3
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         go_build,
    input  wire         go_path,
    input  wire [7:0]   depth,
    input  wire [7:0]   ld,
    input  wire         lidx,
    output wire         idle,
    output reg          bad,
    // leaves in
    input  wire         l_tvalid,
    output wire         l_tready,
    input  wire [31:0]  l_tdata,
    // the root out
    output wire         r_tvalid,
    input  wire         r_tready,
    output wire [31:0]  r_tdata,
    output wire         r_tlast,
    // the nodes beside the path out
    output wire         p_tvalid,
    input  wire         p_tready,
    output wire [31:0]  p_tdata,
    output wire         p_tlast,
    output wire [7:0]   p_slot,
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
    localparam [7:0] T_TREE = 8'd18;
    localparam [2:0] S_IDLE = 3'd0, S_LEAF = 3'd1, S_EMIT = 3'd2, S_JOIN = 3'd3, S_WAIT = 3'd4, S_ROOT = 3'd5;

    reg [2:0]    st;
    reg          build;                 // the tree is being built (else: a path)
    reg          bottom;                // build: the leaf coming is the bottom one
    reg          first;                 // path: the spine node beside the leaf is still to come
    reg [7:0]    k;                     // the depth being worked at
    reg [7:0]    lf_d;                  // path: the signing leaf's depth
    reg [7:0]    pj;                    // path: nodes given out so far
    reg [1:0]    lw;
    reg          s_go, o_go;
    assign idle = (st == S_IDLE);

    // The memory: the leaf at each depth in its lower half, the spine node
    // at each depth in its upper. Depth 0 has no leaf: that place holds the
    // fold of a path as it goes. Spine 0 is the root.
    wire [8:0]   FOLD  = 9'd0;
    wire [8:0]   left  = build ? {1'b1, k} : first ? {1'b1, lf_d} : FOLD;
    wire [8:0]   right = (build || !first) ? {1'b0, k} : FOLD;
    wire [8:0]   shown = (st == S_ROOT) ? (build ? {1'b1, 8'd0} : FOLD) : first ? {1'b1, lf_d} : {1'b0, k};
    wire [7:0]   hk    = (build || !first) ? k : lf_d;                   // the depth of the two being joined
    wire [7:0]   ph    = 8'd0 - hk;                                       // their parent's height: 255 - (hk - 1)

    wire         s_busy, s_done, o_busy, o_done, o_tvalid, o_tlast;
    wire [7:0]   s_at;
    wire [1:0]   o_at;
    wire [31:0]  mq;
    req_sender u_send (
        .clk(clk), .rst(rst), .start(s_go), .header({3'b110, ID, 26'd0}),
        .address({ph, 64'd0, T_TREE, 96'd0}), .nwords(8'd8),
        .busy(s_busy), .done(s_done), .v_at(s_at), .v_q(mq),
        .m_tvalid(rq_tvalid), .m_tready(rq_tready), .m_tdata(rq_tdata), .m_tlast(rq_tlast));
    words_out u_out (
        .clk(clk), .rst(rst), .start(o_go), .busy(o_busy), .done(o_done), .v_at(o_at), .v_q(mq),
        .m_tvalid(o_tvalid), .m_tready((st == S_ROOT) ? r_tready : p_tready), .m_tdata(r_tdata), .m_tlast(o_tlast));
    assign r_tvalid = o_tvalid && (st == S_ROOT);
    assign r_tlast  = o_tlast;
    assign p_tvalid = o_tvalid && (st == S_EMIT);
    assign p_tdata  = r_tdata;
    assign p_tlast  = o_tlast;
    assign p_slot   = pj;

    // A leaf coming in goes to its place; an answer, to the place of the
    // node it is: the spine node above, or the fold.
    wire [1:0]   aw = rs_idx[1:0];
    assign rs_tready = 1'b1;
    assign l_tready  = (st == S_LEAF) && !rs_tvalid;
    wire         l_take = l_tvalid && l_tready;
    wire         a_word = rs_tvalid && !rs_head;
    wire [8:0]   l_at   = !build ? FOLD : bottom ? {1'b1, k} : {1'b0, k};
    wire [8:0]   a_at   = build ? {1'b1, k - 8'd1} : FOLD;
    // (The signing leaf is the first thing folded whichever side it is on:
    // when the spine node beside it is its left-hand neighbour, the leaf is
    // read from the fold's place as the right-hand one.)
    node_ram #(.AW(11), .DW(32)) u_tree (
        .clk(clk), .we(l_take || a_word),
        .waddr(a_word ? {a_at, aw} : {l_at, lw}), .wdata(a_word ? rs_tdata : l_tdata),
        .raddr(s_busy ? {s_at[2] ? right : left, s_at[1:0]} : {shown, o_at}), .q(mq));

    wire unused = &{1'b0, o_busy, s_at[7:3], rs_idx[2]};

    always @(posedge clk) begin
        s_go <= 1'b0;
        o_go <= 1'b0;
        if (rst) begin
            st      <= S_IDLE;
            bad     <= 1'b0;
        end else begin
            if (rs_tvalid && rs_head && (rs_tdata[31:26] != {3'b110, ID} || st != S_WAIT)) bad <= 1'b1;
            if (l_take) lw <= lw + 2'd1;

            case (st)
                S_IDLE: if (go_build || go_path) begin
                    build  <= go_build;
                    bottom <= 1'b1;
                    first  <= lidx;
                    lf_d   <= ld;
                    k      <= go_build ? depth : lidx ? (ld - 8'd1) : depth;
                    pj     <= 8'd0;
                    lw     <= 2'd0;
                    st     <= S_LEAF;
                end
                // A leaf in. Building: the bottom one is the spine's lowest node,
                // and the next is joined with it. A path: the signing leaf, to be
                // folded with its neighbours.
                S_LEAF: if (l_take && lw == 2'd3) begin
                    if (build) begin
                        bottom <= 1'b0;
                        if (!bottom) begin
                            s_go   <= 1'b1;
                            st     <= S_JOIN;
                        end
                    end else if (!first && k == 8'd0) begin
                        o_go <= 1'b1;
                        st   <= S_ROOT;
                    end else begin
                        o_go <= 1'b1;
                        st   <= S_EMIT;
                    end
                end
                // A path's next node out, and then joined in.
                S_EMIT: if (o_done) begin
                    pj     <= pj + 8'd1;
                    s_go   <= 1'b1;
                    st     <= S_JOIN;
                end
                S_JOIN: if (s_done) st <= S_WAIT;
                // The join's answer has been written to its place.
                S_WAIT: if (rs_tvalid && rs_tlast) begin
                    if (build) begin
                        if (k == 8'd1) begin             // that was the root
                            o_go <= 1'b1;
                            st   <= S_ROOT;
                        end else begin                   // the spine node one level up; the next leaf
                            k  <= k - 8'd1;
                            st <= S_LEAF;
                        end
                    end else begin
                        first <= 1'b0;
                        if (!first) k <= k - 8'd1;
                        if ((first ? k : (k - 8'd1)) == 8'd0) begin   // at the root
                            o_go <= 1'b1;
                            st   <= S_ROOT;
                        end else begin
                            o_go <= 1'b1;
                            st   <= S_EMIT;
                        end
                    end
                end
                default: if (o_done) st <= S_IDLE;       // S_ROOT
            endcase
        end
    end
endmodule
