// signer.v -- the SHRINCS signing circuit: the boxes and the routes
// between them. Nothing is computed in this file.
//
//   KEY            the one thing that touches the key memory: gives
//                  the hash engine the key's start state and seed; takes
//                  a computed root, to check it or to keep it   key_port.v
//   MESSAGE HASH   from the message to what is signed: the
//                  randomizer, the digest, the grinding         msg_hash.v
//   CHAINS         hash chains side by side: a one-time key (its
//                  leaf, and with it the signature of 16 bytes); the
//                  leaves of a few-time tree; the ten roots' hash chains.v
//   TREE           leaves folded to a root; the nodes beside one leaf's
//                  path                                         tree.v
//   SPINE          the stateful tree: built and kept; a leaf's path
//                  folded to the root                           spine.v
//   SIGNATURE      the signature's bytes, each at its place     signature.v
//   HASH ENGINE    SHA-256 for all of them                      hash_engine.v
//   CONTROL        the order of the work, and where it is       control.v
//
// Three kinds of stream run between the boxes (rtl/README.md counts five
// kinds of wire: these, the key memory's words, and the control's
// numbers):
//
//   nodes      16 bytes as four words on a stream: a leaf, a root, the
//              16 bytes to be signed. Where each goes is a route the
//              control sets (below, "the routes").
//   pieces     of the signature: from every box that has one, to SIGNATURE.
//   hashing    every box that hashes has a request stream to the HASH
//              ENGINE and an answer stream back.
//
// The key and the message are outside, in the key memory (key_mem.v),
// which only the key's box reads and writes; the message's hashes do it
// through that box. (Two bytes of the key are kept beside that memory
// and come in as plain wires: the stateful tree's shape and depth.)
//
// Besides the wiring there is one flip-flop here: `fault`, which goes up
// if the hash engine or a box sees an answer that was not the one owed
// (every box that holds its answers' headers against what it sent: all
// but the tree, which files an answer where its header says), and stays
// up until reset. The control reports every operation that
// ends with it up as failed.
//
// Four operations, each a one-clock pulse while `idle`, answered by
// `done` with `status` (control.v has the order of each):
//
//   keygen    make a key: the two roots are computed from the seed that
//             has been shifted into the key memory, and put there
//   prepare   compute the key's stateful tree and keep it (it is not
//             stored: this is done again after every power-up); then
//             `ready` to sign, until the next key byte
//   start     a stateful signature, number `counter`
//   start_sl  a stateless signature
//
// THE COUNTER IS THE CALLER'S. This signs with whatever counter it is
// given. Whoever drives it must have advanced the counter in persistent
// storage before letting the signature out, and must never give the
// same counter twice for different messages.
//
// The signature is read out through `rd_addr` / `rd_data` (data the
// clock after the address), `sig_len` bytes of it. `elapsed` is how many
// clocks the last operation took.
module signer #(
    parameter XMSS_HEIGHT = 9,         // of the stateless path's trees of one-time keys: the draft's 9
    parameter FORS_HEIGHT = 13,        // and of its few-time trees: the draft's 13 (tests use less of both)
    parameter CORES       = 1          // SHA-256 cores in the hash engine
) (
    input  wire        clk,
    input  wire        rst,
    // the key memory
    input  wire        k_valid,        // a byte of a key is coming in: what was prepared is no longer its tree
    input  wire [7:0]  shape,
    input  wire [7:0]  depth,
    output wire [5:0]  km_raddr,
    input  wire [31:0] kq,
    output wire        km_we,
    output wire [5:0]  km_waddr,
    output wire [31:0] km_wdata,
    input  wire        keygen,
    input  wire        prepare,
    input  wire        start,
    input  wire        start_sl,
    input  wire [15:0] counter,
    output wire        idle,
    output wire        ready,
    output wire        done,
    output wire [1:0]  status,
    output wire [12:0] sig_len,
    output wire [31:0] elapsed,
    input  wire [12:0] rd_addr,
    output wire [7:0]  rd_data
);
    // ---- control: commands out, "idle" back ---------------------------------------------
    wire         c_load, c_check, c_put, c_sfmsg, c_grind, c_slmsg, which, lidx;
    wire [7:0]   ld;
    wire         key_idle, key_same, msg_idle, msg_failed, c_bits, tb_valid, tb_bit;
    wire [7:0]   bit_at;
    wire [5:0]   bit_n;
    wire         ch_key, ch_sl, ch_sign, ch_tree, ch_pk, ch_keep, ch_idle;
    wire [71:0]  apos;
    wire [31:0]  ch_w1, kyw;
    wire [3:0]   ft;
    wire [12:0]  pick, tree_pick;
    wire         tree_go, tree_fors, tree_prove, tree_idle;
    wire         sp_build, sp_path, sp_idle;
    wire         sig_clear, sig_sec, sig_quiet;
    wire [1:0]   sig_kind;
    wire [12:0]  sig_length;
    wire         root_to_key, leaf_to_spine;
    wire         key_bad, msg_bad, ch_bad, tree_bad, sp_bad, eng_bad;
    reg          fault;                 // the hash engine answered something it was not asked: nothing after can be trusted
    always @(posedge clk) begin
        if (rst) fault <= 1'b0;
        else if (key_bad || msg_bad || ch_bad || tree_bad || sp_bad || eng_bad) fault <= 1'b1;
    end

    control #(.XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT)) u_control (
        .clk(clk), .rst(rst), .keygen(keygen), .prepare(prepare), .start(start), .start_sl(start_sl),
        .counter(counter), .k_valid(k_valid), .shape(shape), .depth(depth),
        .idle(idle), .ready(ready), .done(done), .status(status), .sig_len(sig_len), .elapsed(elapsed),
        .c_load(c_load), .c_check(c_check), .c_put(c_put), .which(which), .key_idle(key_idle), .key_same(key_same),
        .c_sfmsg(c_sfmsg), .c_grind(c_grind), .c_slmsg(c_slmsg), .ld(ld), .lidx(lidx),
        .msg_idle(msg_idle), .msg_failed(msg_failed),
        .c_bits(c_bits), .bit_at(bit_at), .bit_n(bit_n), .tb_valid(tb_valid), .tb_bit(tb_bit),
        .ch_key(ch_key), .ch_sl(ch_sl), .ch_sign(ch_sign), .apos(apos), .ch_w1(ch_w1), .ch_idle(ch_idle),
        .ch_tree(ch_tree), .ch_pk(ch_pk), .ch_keep(ch_keep), .ft(ft), .pick(pick), .kyw(kyw),
        .tree_go(tree_go), .tree_fors(tree_fors), .tree_pick(tree_pick), .tree_prove(tree_prove), .tree_idle(tree_idle),
        .sp_build(sp_build), .sp_path(sp_path), .sp_idle(sp_idle),
        .sig_clear(sig_clear), .sig_sec(sig_sec), .sig_kind(sig_kind), .sig_quiet(sig_quiet), .sig_length(sig_length),
        .leaf_to_spine(leaf_to_spine), .root_to_key(root_to_key), .fault(fault));

    // ---- the hash engine and its five clients ----------------------------------------
    //   0 message hash, 1 chains, 2 tree, 3 spine, 4 key
    wire [4:0]   rq_tvalid, rq_tready, rq_tlast, rs_tvalid, rs_tready;
    wire [159:0] rq_tdata;
    wire [31:0]  rs_tdata, ctx_data;
    wire         rs_tlast, rs_head, ctx_we, seed_we;
    wire [2:0]   rs_idx;
    wire [2:0]   ctx_at;
    hash_engine #(.CORES(CORES), .CLIENTS(5)) u_engine (
        .clk(clk), .rst(rst), .ctx_we(ctx_we), .seed_we(seed_we), .ctx_at(ctx_at), .ctx_data(ctx_data),
        .rq_tvalid(rq_tvalid), .rq_tready(rq_tready), .rq_tdata(rq_tdata), .rq_tlast(rq_tlast),
        .rs_tvalid(rs_tvalid), .rs_tready(rs_tready), .rs_tdata(rs_tdata), .rs_tlast(rs_tlast), .rs_head(rs_head), .rs_idx(rs_idx), .bad(eng_bad));

    // ---- nodes: every box's node streams ---------------------------------------------
    wire         kr_v, kr_r;            wire [31:0] kr_d;     // key: a root in, to be checked or kept
    wire         mn_v, mn_r, mn_l;      wire [31:0] mn_d;     // message hash: the 16 bytes to sign
    wire         cm_v, cm_r;            wire [31:0] cm_d;     // chains: a node in (16 bytes to sign, or a root to keep)
    wire         cl_v, cl_r, cl_l;      wire [31:0] cl_d;     // chains: leaves out
    wire         tl_v, tl_r;                                  // tree: leaves in
    wire         tr_v, tr_r, tr_l;      wire [31:0] tr_d;     // tree: the root out
    wire         sl_v, sl_r;                                  // spine: leaves in
    wire         sr_v, sr_r, sr_l;      wire [31:0] sr_d;     // spine: the root out

    // ---- the routes ---------------------------------------------------------------------
    // Where a stream can go to one of two places, the control says which
    // (`leaf_to_spine`, `root_to_key`). Where two streams come to one
    // place, the one that has something is taken: the control's order of
    // the work sees to it that they never both have.
    //
    // Into the chains: what the grinding found, to be signed; or a tree's
    // root, to be kept (a few-time tree's) or signed (a layer's).
    wire         tr_cm = tr_v && !root_to_key;
    assign cm_v = mn_v || tr_cm;
    assign cm_d = tr_cm ? tr_d : mn_d;
    assign mn_r = cm_r;
    // The chains' leaves: into the tree they are leaves of, or the spine.
    assign sl_v = cl_v && leaf_to_spine;
    assign tl_v = cl_v && !leaf_to_spine;
    assign cl_r = leaf_to_spine ? sl_r : tl_r;
    // The tree's root: to the chains, or to the key. The spine's root: to the key.
    assign tr_r = root_to_key ? kr_r : cm_r;
    assign sr_r = kr_r;
    assign kr_v = (tr_v && root_to_key) || sr_v;
    assign kr_d = sr_v ? sr_d : tr_d;
    wire unused_last = &{1'b0, mn_l, cl_l, tr_l, sr_l};

    // ---- pieces of the signature: four boxes have them ---------------------------------
    //   0 message hash (in order), 1 chains (a chain's value, or a few-time secret),
    //   2 tree (a path's node, by level), 3 spine (a path's node, in order)
    wire [3:0]   p_tvalid, p_tready, p_tlast;
    wire [127:0] p_tdata;
    wire [2:0]   f_n;
    wire [5:0]   v_slot;
    wire [3:0]   p_level;
    wire [7:0]   p_slot;

    // The key memory is the key box's; the message's hashes read and write it through that box.
    wire [5:0]   m_raddr, m_waddr;
    wire [31:0]  m_wdata;
    wire         m_we;
    key_port #(.ID(3'd4)) u_key (
        .clk(clk), .rst(rst), .km_raddr(km_raddr), .kq(kq), .km_we(km_we), .km_waddr(km_waddr), .km_wdata(km_wdata),
        .c_load(c_load), .c_check(c_check), .c_put(c_put), .which(which),
        .idle(key_idle), .same(key_same), .bad(key_bad),
        .r_tvalid(kr_v), .r_tready(kr_r), .r_tdata(kr_d),
        .m_busy(!msg_idle), .m_raddr(m_raddr), .m_we(m_we), .m_waddr(m_waddr), .m_wdata(m_wdata),
        .ctx_we(ctx_we), .seed_we(seed_we), .ctx_at(ctx_at), .ctx_data(ctx_data),
        .rq_tvalid(rq_tvalid[4]), .rq_tready(rq_tready[4]), .rq_tdata(rq_tdata[159:128]), .rq_tlast(rq_tlast[4]),
        .rs_tvalid(rs_tvalid[4]), .rs_tready(rs_tready[4]), .rs_tdata(rs_tdata), .rs_tlast(rs_tlast), .rs_head(rs_head), .rs_idx(rs_idx));

    msg_hash #(.ID(3'd0)) u_msg (
        .clk(clk), .rst(rst), .km_raddr(m_raddr), .kq(kq), .km_we(m_we), .km_waddr(m_waddr), .km_wdata(m_wdata),
        .c_sfmsg(c_sfmsg), .c_grind(c_grind), .c_slmsg(c_slmsg), .ld(ld), .lidx(lidx),
        .idle(msg_idle), .failed(msg_failed), .bad(msg_bad),
        .c_bits(c_bits), .bit_at(bit_at), .bit_n(bit_n), .tb_valid(tb_valid), .tb_bit(tb_bit),
        .n_tvalid(mn_v), .n_tready(mn_r), .n_tdata(mn_d), .n_tlast(mn_l),
        .i_tvalid(p_tvalid[0]), .i_tready(p_tready[0]), .i_tdata(p_tdata[31:0]), .i_n(f_n),
        .rq_tvalid(rq_tvalid[0]), .rq_tready(rq_tready[0]), .rq_tdata(rq_tdata[31:0]), .rq_tlast(rq_tlast[0]),
        .rs_tvalid(rs_tvalid[0]), .rs_tready(rs_tready[0]), .rs_tdata(rs_tdata), .rs_tlast(rs_tlast), .rs_head(rs_head), .rs_idx(rs_idx));
    assign p_tlast[0] = 1'b1;

    chains #(.FORS_HEIGHT(FORS_HEIGHT), .ID(3'd1)) u_chains (
        .clk(clk), .rst(rst), .go_key(ch_key), .go_tree(ch_tree), .go_pk(ch_pk), .sl(ch_sl), .sign(ch_sign), .keep(ch_keep),
        .apos(apos), .w1(ch_w1), .depth(depth), .kyw(kyw), .ft(ft), .pick(pick),
        .idle(ch_idle), .bad(ch_bad),
        .m_tvalid(cm_v), .m_tready(cm_r), .m_tdata(cm_d),
        .o_tvalid(cl_v), .o_tready(cl_r), .o_tdata(cl_d), .o_tlast(cl_l),
        .v_tvalid(p_tvalid[1]), .v_tready(p_tready[1]), .v_tdata(p_tdata[63:32]), .v_tlast(p_tlast[1]), .v_slot(v_slot),
        .rq_tvalid(rq_tvalid[1]), .rq_tready(rq_tready[1]), .rq_tdata(rq_tdata[63:32]), .rq_tlast(rq_tlast[1]),
        .rs_tvalid(rs_tvalid[1]), .rs_tready(rs_tready[1]), .rs_tdata(rs_tdata), .rs_tlast(rs_tlast), .rs_head(rs_head), .rs_idx(rs_idx));

    tree #(.XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT), .ID(3'd2)) u_tree (
        .clk(clk), .rst(rst), .go(tree_go), .fors(tree_fors), .apos(apos), .kyw(kyw), .ft(ft), .pick(tree_pick),
        .prove(tree_prove), .idle(tree_idle), .bad(tree_bad),
        .l_tvalid(tl_v), .l_tready(tl_r), .l_tdata(cl_d),
        .r_tvalid(tr_v), .r_tready(tr_r), .r_tdata(tr_d), .r_tlast(tr_l),
        .p_tvalid(p_tvalid[2]), .p_tready(p_tready[2]), .p_tdata(p_tdata[95:64]), .p_tlast(p_tlast[2]), .p_level(p_level),
        .rq_tvalid(rq_tvalid[2]), .rq_tready(rq_tready[2]), .rq_tdata(rq_tdata[95:64]), .rq_tlast(rq_tlast[2]),
        .rs_tvalid(rs_tvalid[2]), .rs_tready(rs_tready[2]), .rs_tdata(rs_tdata), .rs_tlast(rs_tlast), .rs_head(rs_head), .rs_idx(rs_idx));

    spine #(.ID(3'd3)) u_spine (
        .clk(clk), .rst(rst), .go_build(sp_build), .go_path(sp_path), .depth(depth), .ld(ld), .lidx(lidx),
        .idle(sp_idle), .bad(sp_bad),
        .l_tvalid(sl_v), .l_tready(sl_r), .l_tdata(cl_d),
        .r_tvalid(sr_v), .r_tready(sr_r), .r_tdata(sr_d), .r_tlast(sr_l),
        .p_tvalid(p_tvalid[3]), .p_tready(p_tready[3]), .p_tdata(p_tdata[127:96]), .p_tlast(p_tlast[3]), .p_slot(p_slot),
        .rq_tvalid(rq_tvalid[3]), .rq_tready(rq_tready[3]), .rq_tdata(rq_tdata[127:96]), .rq_tlast(rq_tlast[3]),
        .rs_tvalid(rs_tvalid[3]), .rs_tready(rs_tready[3]), .rs_tdata(rs_tdata), .rs_tlast(rs_tlast), .rs_head(rs_head), .rs_idx(rs_idx));

    signature #(.XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT), .N(4)) u_signature (
        .clk(clk), .rst(rst), .clear(sig_clear), .sec(sig_sec), .sec_kind(sig_kind), .quiet(sig_quiet), .length(sig_length),
        .p_tvalid(p_tvalid), .p_tready(p_tready), .p_tdata(p_tdata), .p_tlast(p_tlast),
        .p_n({3'd4, 3'd4, 3'd4, f_n}),
        .p_kind({2'd2, 2'd2, 2'd1, 2'd0}),
        .p_slot({p_slot, 4'd0, p_level, 2'd0, v_slot, 8'd0}),
        .rd_addr(rd_addr), .rd_data(rd_data));
endmodule
