// control.v -- the order of the work. No data passes through here: it
// tells each box when to begin, sets the routes nodes take between the
// boxes, and waits.
//
// It also holds the one copy of WHERE the work is: which layer, which
// tree, which one-time key, which leaf (`apos`, `kyw`, `ch_w1`, `ft`,
// `pick`, ...). The boxes read those numbers as they work and keep no
// copies (the spine alone takes the signing leaf's depth when it is
// started), so a number here changes only when every box that reads it
// is idle: a box is started in one state and waited for in the next,
// and only then is the place moved on.
//
// The four operations, as rows of commands (each waits for the box it
// names to be idle again):
//
//   make a key   key: its state and seed into the hash engine
//                the top tree of one-time keys: tree; every leaf from
//                chains; its root -> key, to be the stateless root
//                the stateful tree: spine builds; every leaf from
//                chains, bottom first; its root -> key, the stateful root
//
//   prepare      key: its state and seed into the hash engine
//                the stateful tree as above; its root -> key, to be checked
//
//   sign         message: randomizer, digest; grinding -> 16 bytes -> chains
//   (stateful)   chains signs them with this signature's leaf; the leaf
//                -> spine, which gives the path and folds it; the root
//                -> key, to be checked
//
//   sign         key: its state and seed into the hash engine
//   (stateless)  message: randomizer, digest (which picks everything below)
//                ten times: tree; chains makes every few-time leaf;
//                the root -> chains, which keeps it
//                chains: the ten roots' hash, which is what it signs next
//                five times: tree; chains makes every one-time key's
//                leaf, the picked key signing; root -> chains, to be
//                signed at the next layer; the last root -> key, to be checked
//
// status, with `done`: 1 done; 2 nothing on the stateful path (the
// counter is past the last leaf, or the key has no stateful tree); 3 a
// tree shape this does not do; 0 failed (the root arrived at is not the
// key's, or `start` without `ready`, or no grinding counter worked, or
// the hash engine answered something it was not asked).
module control #(
    parameter XMSS_HEIGHT = 9,
    parameter FORS_HEIGHT = 13
) (
    input  wire        clk,
    input  wire        rst,
    // the four operations, and what they are on
    input  wire        keygen,
    input  wire        prepare,
    input  wire        start,
    input  wire        start_sl,
    input  wire [15:0] counter,
    input  wire        k_valid,
    input  wire [7:0]  shape,
    input  wire [7:0]  depth,
    output wire        idle,
    output wire        ready,
    output reg         done,
    output reg  [1:0]  status,
    output reg  [12:0] sig_len,
    output reg  [31:0] elapsed,
    // the key
    output wire        c_load,
    output wire        c_check,
    output wire        c_put,
    output wire        which,
    input  wire        key_idle,
    input  wire        key_same,
    // the message's hashes
    output wire        c_sfmsg,
    output wire        c_grind,
    output wire        c_slmsg,
    output reg  [7:0]  ld,
    output reg         lidx,
    input  wire        msg_idle,
    input  wire        msg_failed,
    output wire        c_bits,
    output wire [7:0]  bit_at,
    output wire [5:0]  bit_n,
    input  wire        tb_valid,
    input  wire        tb_bit,
    // chains: a one-time key, a few-time tree's leaves, the ten roots' hash
    output wire        ch_key,
    output wire        ch_sl,
    output wire        ch_sign,
    output wire [71:0] apos,
    output wire [31:0] ch_w1,
    input  wire        ch_idle,
    output wire        ch_tree,
    output wire        ch_pk,
    output wire        ch_keep,
    output reg  [3:0]  ft,
    output wire [12:0] pick,
    output wire [31:0] kyw,
    // tree
    output wire        tree_go,
    output wire        tree_fors,
    output wire [12:0] tree_pick,
    output wire        tree_prove,
    input  wire        tree_idle,
    // spine
    output wire        sp_build,
    output wire        sp_path,
    input  wire        sp_idle,
    // signature
    output wire        sig_clear,
    output wire        sig_sec,
    output wire [1:0]  sig_kind,
    input  wire        sig_quiet,
    input  wire [12:0] sig_length,
    // routes
    output wire        leaf_to_spine,  // the chains' leaf: to the spine (else the tree)
    output reg         root_to_key,    // the tree's root: to the key (else to the chains: to keep, or to sign)
    input  wire        fault
);
    localparam [1:0] ST_FAILED = 2'd0, ST_DONE = 2'd1, ST_USED_UP = 2'd2, ST_SHAPE = 2'd3;
    localparam [7:0] TOP_LAYER = 8'd4;
    localparam [2:0] LAST_LAYER = 3'd4;
    localparam [3:0] LAST_FORS = 4'd9;
    // The digest's leading bits pick a leaf in each few-time tree; the bytes
    // after them a tree, taken modulo the number of trees at the bottom
    // layer; the bytes after those a one-time key in it. The message's
    // hashes keep the digest: the bits are asked for there when wanted.
    localparam integer PB   = 10 * FORS_HEIGHT;
    localparam integer TB   = 4 * XMSS_HEIGHT;
    localparam integer I_T  = 8 * ((PB + 7) / 8);                 // the bit the tree's bytes begin at,
    localparam integer N_T  = 8 * ((TB + 7) / 8);                 //   how many bits they are,
    localparam integer N_K  = 8 * ((XMSS_HEIGHT + 7) / 8);        //   and the key's bytes after them
    localparam integer I_K  = I_T + N_T;
    localparam [8:0]   XMASK = (9'd1 << XMSS_HEIGHT) - 9'd1;
    localparam integer I_LEAVES = (1 << XMSS_HEIGHT) - 1;
    localparam [12:0]  LAST_LEAF = I_LEAVES[12:0];

    localparam [5:0] C_IDLE = 6'd0, C_LOAD = 6'd5, C_LOADW = 6'd6,
                     C_SFMSG = 6'd7, C_SFMSGW = 6'd8, C_GRIND = 6'd9, C_GRINDW = 6'd10, C_SFLEAF = 6'd11,
                     C_SLMSG = 6'd12, C_SLMSGW = 6'd13, C_FT = 6'd14, C_FTW = 6'd15, C_PK = 6'd16, C_PKW = 6'd17,
                     C_TREE = 6'd18, C_LEAF = 6'd19, C_TREEW = 6'd20,
                     C_BUILD = 6'd21, C_BLEAF = 6'd22, C_ROOT = 6'd23, C_ROOTW = 6'd24, C_END = 6'd25,
                     C_PUT = 6'd26, C_PUTW = 6'd27, C_LEAFW = 6'd28, C_BLEAFW = 6'd29, C_SFLEAFW = 6'd30,
                     C_BT = 6'd31, C_BTW = 6'd32, C_BK = 6'd33, C_BKW = 6'd34, C_BP = 6'd35, C_BPW = 6'd36;

    reg [5:0]    state;
    reg          prepared;              // `prepare` arrived at the key's root
    reg          dirty;                 //   but key bytes have come in since it started
    reg          prep;                  // the stateful tree is being built (`prepare` or `keygen`)
    reg          gen;                   // this is `keygen`: the roots arrived at are the key's
    reg          sls;                   // this is a stateless signature
    reg          bal;                   // a balanced tree is in hand (else the stateful one)
    reg          rsl;                   // the root in hand is the stateless one
    reg [2:0]    layer;
    reg [TB-1:0] tree;                  // the tree's number in its layer
    reg [8:0]    keypair;               // the one-time key that signs at this layer
    reg [12:0]   pick_r;                // the leaf picked in the few-time tree in hand
    reg [7:0]    poff;                  //   and the bit of the digest the next tree's pick begins at
    reg [12:0]   li;                    // the leaf being made in a balanced tree
    reg [7:0]    k;                     // the stateful tree: the depth of the leaf being made
    reg          bottom;                //   and whether it is the bottom one
    reg [31:0]   clocks;

    assign idle  = (state == C_IDLE);
    assign ready = prepared && !dirty;

    // ---- what the boxes are told ---------------------------------------------------------
    wire [7:0]   lh = ~ld;
    // A leaf's position, the first nine bytes of its addresses: on the
    // stateful path its height and index; on the stateless path the layer
    // and the tree's number.
    wire [7:0]   ch   = prep ? ~k : lh;
    wire         cidx = prep ? !bottom : lidx;
    assign apos   = bal ? {5'd0, layer, {(64 - TB){1'b0}}, tree} : {ch, 63'd0, cidx};
    assign kyw    = {23'd0, keypair};
    assign ch_w1 = {19'd0, li};
    assign pick   = pick_r;
    assign c_bits = (state == C_BT || state == C_BK || state == C_BP) && msg_idle;
    assign bit_at = (state == C_BT) ? I_T[7:0] : (state == C_BK) ? I_K[7:0] : poff;
    assign bit_n  = (state == C_BT) ? N_T[5:0] : (state == C_BK) ? N_K[5:0] : FORS_HEIGHT[5:0];

    assign c_load    = (state == C_LOAD) && key_idle;
    assign c_check   = (state == C_ROOT) && key_idle;
    assign c_put     = (state == C_PUT) && key_idle;
    assign c_sfmsg   = (state == C_SFMSG) && msg_idle;
    assign c_grind   = (state == C_GRIND) && msg_idle;
    assign c_slmsg   = (state == C_SLMSG) && msg_idle;
    assign which     = rsl;

    wire         leaf_now = (state == C_LEAF || state == C_BLEAF || state == C_SFLEAF) && ch_idle;
    assign ch_key    = leaf_now;
    assign ch_sl    = bal;
    assign ch_sign  = sls ? (li[8:0] == keypair) : !prep;          // the picked key of a layer; a stateful signature's
    assign leaf_to_spine = !bal;

    wire         trees_idle = tree_idle && ch_idle && sig_quiet;
    assign ch_tree  = (state == C_FT) && trees_idle;
    assign ch_pk    = (state == C_PK) && ch_idle;
    wire         few = (state == C_FT) || (state == C_FTW);         // a few-time tree is in hand
    assign ch_keep  = few;                                          //   and its root is to be kept
    assign tree_go   = (ch_tree) || ((state == C_TREE) && trees_idle);
    assign tree_fors = few;
    assign tree_pick = few ? pick : {4'd0, keypair};
    assign tree_prove = sls;

    assign sp_build  = (state == C_BUILD) && sp_idle;
    assign sp_path   = (state == C_SFLEAF) && ch_idle;

    assign sig_clear = (state == C_IDLE);
    assign sig_sec   = ch_tree || ((state == C_TREE) && trees_idle && sls)
                    || ((state == C_GRINDW) && msg_idle && sig_quiet && !msg_failed);
    assign sig_kind  = (state == C_FT) ? 2'd1 : (state == C_TREE) ? 2'd2 : 2'd0;

    always @(posedge clk) begin
        done <= 1'b0;
        if (state != C_IDLE) clocks <= clocks + 32'd1;
        // Bits of the stateless digest, first bit first: whichever number was
        // asked for takes them in at its low end (and so keeps the last of them).
        if (tb_valid) begin
            case (state)
                C_BTW:   tree    <= {tree[TB-2:0], tb_bit};
                C_BKW:   keypair <= {keypair[7:0], tb_bit};
                default: pick_r  <= {pick_r[11:0], tb_bit};
            endcase
        end
        if (rst) begin
            state    <= C_IDLE;
            prepared <= 1'b0;
        end else begin
            case (state)
                C_IDLE: if (keygen || prepare || start || start_sl) begin
                    clocks <= 32'd1;
                    prep   <= keygen || prepare;
                    gen    <= keygen;
                    sls    <= start_sl;
                    bal    <= keygen || start_sl;        // a key's stateless tree comes first
                    layer  <= keygen ? TOP_LAYER[2:0] : 3'd0;
                    tree   <= {TB{1'b0}};
                    ft     <= 4'd0;
                    li     <= 13'd0;
                    k      <= depth;
                    bottom <= 1'b1;
                    lidx   <= (counter[7:0] != depth);
                    ld     <= (counter[7:0] == depth) ? depth : (counter[7:0] + 8'd1);
                    if (prepare) begin
                        prepared <= 1'b0;
                        dirty    <= 1'b0;
                    end
                    state  <= C_END;                     // unless there is work to do
                    if (start_sl) begin                  // needs the key and nothing else
                        state <= C_LOAD;
                    end else if (shape != 8'd0) begin
                        status <= ST_SHAPE;
                    end else if (depth == 8'd0 || (start && counter > {8'd0, depth})) begin
                        status <= ST_USED_UP;
                    end else if (start && !ready) begin
                        status <= ST_FAILED;
                    end else begin                       // (a stateful signature: the engine has had
                        state <= start ? C_SFMSG : C_LOAD;   //  this key's start state and seed since `prepare`)
                    end
                end

                // The key's start state and seed into the hash engine: every hash after starts from them.
                C_LOAD:  if (key_idle) state <= C_LOADW;
                C_LOADW: if (key_idle) state <= sls ? C_SLMSG : gen ? C_TREE : C_BUILD;

                // ---- a stateful signature ----
                C_SFMSG:  if (msg_idle) state <= C_SFMSGW;
                C_SFMSGW: if (msg_idle) state <= C_GRIND;
                // What the grinding finds is what the one-time key signs.
                C_GRIND:  if (msg_idle) state <= C_GRINDW;
                C_GRINDW: if (msg_idle && sig_quiet) begin   // (the signature's section for the values begins here)
                    if (msg_failed) begin
                        status <= ST_FAILED;
                        state  <= C_END;
                    end else begin
                        state <= C_SFLEAF;
                    end
                end
                // The one-time key signs, and the spine takes its leaf, gives the
                // path and folds it.
                C_SFLEAF:  if (ch_idle) state <= C_SFLEAFW;
                C_SFLEAFW: if (ch_idle) begin
                    rsl   <= 1'b0;
                    state <= C_ROOT;
                end

                // ---- a stateless signature ----
                C_SLMSG:  if (msg_idle) state <= C_SLMSGW;
                C_SLMSGW: if (msg_idle) state <= C_BT;
                // The digest is in. What it picks: a tree at the bottom layer,
                C_BT:  if (msg_idle) state <= C_BTW;
                C_BTW: if (msg_idle) state <= C_BK;
                // a one-time key in that tree,
                C_BK:  if (msg_idle) state <= C_BKW;
                C_BKW: if (msg_idle) begin
                    keypair <= keypair & XMASK;
                    root_to_key <= 1'b0;
                    poff    <= 8'd0;
                    state   <= C_BP;
                end
                // and, for each few-time tree in turn, a leaf.
                C_BP: if (msg_idle) begin
                    pick_r <= 13'd0;
                    state  <= C_BPW;
                end
                C_BPW: if (msg_idle) state <= C_FT;
                // A few-time tree: its leaves from the chains, its root back to them.
                C_FT:  if (trees_idle) state <= C_FTW;
                C_FTW: if (trees_idle) begin
                    ft    <= ft + 4'd1;
                    poff  <= poff + FORS_HEIGHT[7:0];
                    state <= (ft == LAST_FORS) ? C_PK : C_BP;
                end
                // The ten roots' hash: the first layer's one-time key signs it.
                C_PK:  if (ch_idle) state <= C_PKW;
                C_PKW: if (ch_idle) state <= C_TREE;

                // ---- a tree of one-time keys: a layer of a stateless signature, or a key's top tree ----
                C_TREE: if (trees_idle) begin
                    li    <= 13'd0;
                    root_to_key <= gen || (layer == LAST_LAYER);
                    rsl   <= 1'b1;
                    state <= C_LEAF;
                end
                C_LEAF:  if (ch_idle) state <= C_LEAFW;
                C_LEAFW: if (ch_idle) begin
                    if (li == LAST_LEAF) begin
                        state <= gen ? C_PUT : (layer == LAST_LAYER) ? C_ROOT : C_TREEW;
                    end else begin
                        li    <= li + 13'd1;
                        state <= C_LEAF;
                    end
                end
                // Its root is what the next layer's one-time key signs.
                C_TREEW: if (trees_idle) begin
                    layer   <= layer + 3'd1;
                    keypair <= tree[8:0] & XMASK;
                    tree    <= tree >> XMSS_HEIGHT;
                    state   <= C_TREE;
                end

                // ---- the stateful tree: every leaf, bottom first, then depth D up to 1 ----
                C_BUILD: if (sp_idle) begin
                    bal   <= 1'b0;
                    rsl   <= 1'b0;
                    state <= C_BLEAF;
                end
                C_BLEAF:  if (ch_idle) state <= C_BLEAFW;
                C_BLEAFW: if (ch_idle) begin
                    if (!bottom && k == 8'd1) begin
                        state <= gen ? C_PUT : C_ROOT;
                    end else begin
                        bottom <= 1'b0;
                        if (!bottom) k <= k - 8'd1;
                        state  <= C_BLEAF;
                    end
                end

                // ---- a root arrived at ----
                // A key's: into the key. (After the stateless one, the stateful tree.)
                C_PUT:  if (key_idle) state <= C_PUTW;
                C_PUTW: if (key_idle && ch_idle && tree_idle && sp_idle) begin
                    if (rsl) begin
                        state <= C_BUILD;
                    end else begin
                        status <= ST_DONE;
                        state  <= C_END;
                    end
                end
                // Otherwise: against the key's.
                C_ROOT:  if (key_idle) state <= C_ROOTW;
                C_ROOTW: if (key_idle) begin
                    status <= key_same ? ST_DONE : ST_FAILED;
                    state  <= C_END;
                end

                default: if (sig_quiet) begin            // C_END
                    if (fault) status <= ST_FAILED;
                    if (prep) prepared <= (status == ST_DONE) && !gen && !fault;
                    sig_len <= sig_length;
                    elapsed <= clocks;
                    done    <= 1'b1;
                    state   <= C_IDLE;
                end
            endcase
        end
        if (k_valid) dirty <= 1'b1;                      // a new key: what was prepared is not its tree
    end
endmodule
