// tree.v -- folds the leaves of a balanced tree into its root, and gives
// out the nodes beside one leaf's path.
//
// A tree turns many 16-byte leaves into one 16-byte root: two
// neighbouring nodes hashed together (with an address that says where
// they sit) are their parent, a "join", and so on up. To prove that one
// leaf belongs to the root it is enough to show, at every level, the
// node beside that leaf's path: whoever has the leaf and those nodes can
// fold them and must arrive at the root.
//
//   go       one clock, when `idle`: a new tree, described by the
//            numbers below, which stay as they are until `idle` again
//   fors     1 a few-time tree (2**FORS_HEIGHT leaves), 0 a tree of
//            one-time keys (2**XMSS_HEIGHT)
//   apos, kyw, ft   what its joins' addresses are made of: the layer and
//            the tree's number; for a few-time tree the one-time key it
//            belongs to and which of the ten it is
//   pick, prove     the leaf whose path's neighbours are wanted, if any
//
// Leaves come in on a stream, in order, four words each. The neighbours
// go out on another as they are found, each with its level; the root on
// a third, at the end; then `idle`.
//
// HOW. Nothing here waits for a join. A node arrives: a leaf from
// outside (level 0), or a join's answer from the hash engine, whose
// header says which level it is and its number there. It is put in its
// level's left place if its number is even, its right if odd. A level
// with both places full is a pair: it is sent to the engine to be
// joined, as soon as the place its answer will need is free, and the
// level is empty again. So at most two nodes a level are held, and the
// joins of different levels are in the engine together.
//
// A node is the neighbour of the path at its level if its number is the
// path's number there with the last bit turned: one rule, at every
// level. Such a node is copied out, with its level, as it arrives.
//
// An answer always has its place: it was reserved when the join was
// sent. (It waits only while a copy is being taken: of itself, or of a
// leaf, whose copy is not broken into.)
//
// Header of a join, beyond the engine's bits: [24:21] the level of the
// node asked for, [20:8] its number there.
module tree #(
    parameter XMSS_HEIGHT = 9,
    parameter FORS_HEIGHT = 13,
    parameter [2:0] ID    = 3'd2
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         go,
    input  wire         fors,
    input  wire [71:0]  apos,
    input  wire [31:0]  kyw,
    input  wire [3:0]   ft,
    input  wire [12:0]  pick,
    input  wire         prove,
    output wire         idle,
    output wire         bad,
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
    output wire [3:0]   p_level,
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
    localparam [7:0] T_SLTREE = 8'd2, T_FTREE = 8'd3;

    reg          run;
    wire [3:0]   top = fors ? FORS_HEIGHT[3:0] : XMSS_HEIGHT[3:0];      // the height: a node of that level is the root
    assign idle = !run;

    // Per level: a node is in the left place, in the right; a place is
    // spoken for (a node is in it, or on its way); the left node's number
    // has its second bit set (which place the pair's parent will need).
    reg [14:0]   have_l, have_r, busy_l, busy_r, second;

    // ---- nodes arriving ------------------------------------------------------------
    // The memory: per level and side, the node's four words, and in a
    // fifth its number.
    reg [3:0]    a_lvl;                 // the answer arriving: its level,
    reg [12:0]   a_idx;                 //   its number,
    wire [1:0]   a_w = rs_idx[1:0];     //   and the word of it
    wire [3:0]   h_lvl = rs_tdata[24:21];
    wire [12:0]  h_idx = rs_tdata[20:8];

    reg [12:0]   lcnt;                  // the number of the next leaf
    reg          l_in;                  // a leaf is coming in
    reg [1:0]    l_w;
    wire         l_side  = lcnt[0];
    wire         l_room  = run && !(l_side ? busy_r[0] : busy_l[0]);
    wire         l_start = l_tvalid && !l_in && l_room && !rs_tvalid;       // (its number is written first)
    // A neighbour of the path goes out as it comes in, word for word: an
    // answer's four words, or a leaf's. The two share the way out, so one
    // copy is finished before the other begins: answers come first, but
    // a leaf whose copy has begun (`l_mid`) is finished, and an answer
    // waits for it. (A copy of an answer cannot be broken into: an
    // answer's words come without a gap.)
    wire         a_tap   = !rs_head && beside(a_lvl, a_idx);
    wire         l_tap   = beside(4'd0, lcnt);
    wire         l_mid   = l_in && l_tap && (l_w != 2'd0);
    wire         a_now   = rs_tvalid && !l_mid;                             // an answer's beat is being dealt with
    wire         l_here  = l_tvalid && l_in && !a_now;
    assign rs_tready = !l_mid && (!a_tap || p_tready);
    assign l_tready  = l_in && !a_now && (!l_tap || p_tready);
    assign p_tvalid  = (a_now && a_tap) || (l_here && l_tap);
    assign p_tdata   = a_now ? rs_tdata : l_tdata;
    assign p_tlast   = a_now ? (a_w == 2'd3) : (l_w == 2'd3);
    assign p_level   = a_now ? a_lvl : 4'd0;
    wire         rs_beat = rs_tvalid && rs_tready;
    wire         l_take  = l_tvalid && l_tready;

    wire         m_we    = rs_beat || l_start || l_take;
    wire [7:0]   m_wa    = a_now   ? (rs_head ? {h_lvl, h_idx[0], 3'd4} : {a_lvl, a_idx[0], 1'b0, a_w}) :
                           l_start ? {4'd0, l_side, 3'd4} : {4'd0, l_side, 1'b0, l_w};
    wire [31:0]  m_wd    = a_now   ? (rs_head ? {19'd0, h_idx} : rs_tdata) :
                           l_start ? {19'd0, lcnt} : l_tdata;
    // Is a node the neighbour of the path at its level?
    function beside;
        input [3:0]  lvl;
        input [12:0] idx;
        beside = prove && (lvl < top) && (idx == ((pick >> lvl) ^ 13'd1));
    endfunction

    // ---- pairs going to be joined, and nodes going out ------------------------------
    // The highest level that has a pair and whose parent's place is free.
    reg          found;
    reg [3:0]    lv;
    integer      i;
    always @* begin
        found = 1'b0;
        lv    = 4'd0;
        for (i = 0; i < 14; i = i + 1)
            if (have_l[i] && have_r[i] && !(second[i] ? busy_r[i+1] : busy_l[i+1])) begin
                found = 1'b1;
                lv    = i[3:0];
            end
    end

    localparam [1:0] S_SCAN = 2'd0, S_IDX = 2'd1, S_JOIN = 2'd2, S_ROOT = 2'd3;
    reg [1:0]    st;
    reg [3:0]    jl;                    // the level being joined
    reg [12:0]   jp;                    // the parent's number
    wire [31:0]  mq;
    wire         root_here = have_l[top];

    wire [3:0]   up     = jl + 4'd1;
    // The parent's number in its address: for a few-time tree, across all ten.
    wire [16:0]  across = ({13'd0, ft} << (FORS_HEIGHT[3:0] - up)) | {4'd0, jp};
    wire [175:0] adr    = fors ? {apos, T_FTREE, kyw, 28'd0, up, 15'd0, across}
                               : {apos, T_SLTREE, 32'd0, 28'd0, up, 19'd0, jp};
    wire [31:0]  header = {3'b110, ID, 1'b0, up, jp, 8'd0};
    assign bad = 1'b0;                  // (nothing is owed here that the engine does not check)
    wire         s_busy, s_done, o_busy, o_done;
    wire [7:0]   s_at;
    wire [1:0]   o_at;
    req_sender u_send (
        .clk(clk), .rst(rst), .start(st == S_IDX), .header(header), .address(adr), .nwords(8'd8),
        .busy(s_busy), .done(s_done), .v_at(s_at), .v_q(mq),
        .m_tvalid(rq_tvalid), .m_tready(rq_tready), .m_tdata(rq_tdata), .m_tlast(rq_tlast));
    words_out u_out (
        .clk(clk), .rst(rst), .start((st == S_SCAN) && run && root_here), .busy(o_busy), .done(o_done),
        .v_at(o_at), .v_q(mq), .m_tvalid(r_tvalid), .m_tready(r_tready), .m_tdata(r_tdata), .m_tlast(r_tlast));

    wire [7:0]   m_ra = (st == S_SCAN) ? {lv, 4'b0100} :                             // the left node's number
                        s_busy ? {jl, s_at[2], 1'b0, s_at[1:0]} : {top, 2'b00, o_at};
    node_ram #(.AW(8), .DW(32)) u_nodes (
        .clk(clk), .we(m_we), .waddr(m_wa), .wdata(m_wd), .raddr(m_ra), .q(mq));

    wire unused = &{1'b0, s_busy, o_busy, rs_tdata[31:25], rs_tdata[7:0], s_at[7:3], rs_tlast, rs_idx[2]};

    always @(posedge clk) begin
        if (rst) begin
            run     <= 1'b0;
            l_in    <= 1'b0;
            st      <= S_SCAN;
        end else begin
            // An answer: its header says what it is; its four words are the node.
            if (rs_beat) begin
                if (rs_head) begin
                    a_lvl  <= h_lvl;
                    a_idx  <= h_idx;
                end else if (a_w == 2'd3) begin
                    if (a_idx[0]) have_r[a_lvl] <= 1'b1;
                    else begin
                        have_l[a_lvl] <= 1'b1;
                        second[a_lvl] <= a_idx[1];
                    end
                end
            end
            // A leaf: its number, then its four words.
            if (l_start) begin
                l_in <= 1'b1;
                l_w  <= 2'd0;
                if (l_side) busy_r[0] <= 1'b1;
                else        busy_l[0] <= 1'b1;
            end
            if (l_take) begin
                l_w <= l_w + 2'd1;
                if (l_w == 2'd3) begin
                    l_in <= 1'b0;
                    lcnt <= lcnt + 13'd1;
                    if (l_side) have_r[0] <= 1'b1;
                    else begin
                        have_l[0] <= 1'b1;
                        second[0] <= lcnt[1];
                    end
                end
            end

            case (st)
                S_SCAN: if (run) begin
                    if (root_here) begin                 // the root: out, and that is the tree
                        st <= S_ROOT;
                    end else if (found) begin            // a pair: its parent's place is spoken for, and it is sent
                        jl <= lv;
                        st <= S_IDX;
                    end
                end
                S_IDX: begin                             // (the memory has answered with the left node's number)
                    jp     <= {1'b0, mq[12:1]};
                    if (mq[1]) busy_r[up] <= 1'b1;
                    else       busy_l[up] <= 1'b1;
                    st     <= S_JOIN;
                end
                S_JOIN: if (s_done) begin
                    have_l[jl] <= 1'b0;
                    have_r[jl] <= 1'b0;
                    busy_l[jl] <= 1'b0;
                    busy_r[jl] <= 1'b0;
                    st         <= S_SCAN;
                end
                default: if (o_done) begin               // S_ROOT
                    run <= 1'b0;
                    st  <= S_SCAN;
                end
            endcase

            if (go && !run) begin
                run    <= 1'b1;
                lcnt   <= 13'd0;
                have_l <= 15'd0;
                have_r <= 15'd0;
                busy_l <= 15'd0;
                busy_r <= 15'd0;
            end
        end
    end
endmodule
