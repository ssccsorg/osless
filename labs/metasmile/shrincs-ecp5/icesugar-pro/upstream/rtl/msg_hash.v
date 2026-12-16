// msg_hash.v -- the message's hashes: from a message to the 16 bytes a
// one-time key signs, or to the picks of a stateless signature.
//
// Nearly every hash of the scheme is "an address and some values" and is
// made elsewhere. The three that read the message are here:
//
//   the randomizer    an HMAC, keyed with a secret of the key, over the
//                     message: 16 bytes that go into the signature, so
//                     that nobody can choose what the digest will be
//   the digest        a hash over the randomizer, the public key and the
//                     message
//   the grinding      (stateful only) the digest hashed with a counter,
//                     0, 1, 2 ..., until the 16 bytes that come out,
//                     read as 32 digits of four bits, add up to exactly
//                     240. Those 16 bytes are what the one-time key
//                     signs, and the counter goes into the signature.
//
// On the stateless path nothing is ground: the digest's first bytes say
// which leaf of each few-time tree, which tree and which one-time key
// are used. The digest is kept (in the key memory's spare words, like
// this box's other results), and whoever needs some of its bits asks
// here for them (`c_bits`: from which bit, how many) and is given them
// one a clock, first bit first.
//
// The key and the message are in the key memory, and this reads them
// there through the key's box (key_port.v), a word a clock. It also
// keeps what it makes there, in spare words: an inner hash's result, the
// digest, the randomizer and the 16 bytes found by grinding. A table (sf_words.v)
// says for every word of each of these messages which bits are constant
// and which word of the memory goes in.
//
// One command at a time, a one-clock pulse when `idle`:
//
//   c_sfmsg     stateful: randomizer and digest; the signature's first
//               bytes (the leaf's height, the randomizer, the leaf index)
//   c_grind     stateful: grind; the counter into the signature; then the
//               16 bytes to sign out (`failed` if no counter worked)
//   c_slmsg     stateless: randomizer and digest; the signature's mark
//               and the randomizer
//   c_bits      bits `bit_at` .. `bit_at + bit_n - 1` of the stateless
//               digest, on `tb_*`
module msg_hash #(
    parameter [2:0] ID = 3'd0
) (
    input  wire        clk,
    input  wire        rst,
    // the key memory, through the key's box
    output wire [5:0]  km_raddr,
    input  wire [31:0] kq,
    output wire        km_we,
    output wire [5:0]  km_waddr,
    output wire [31:0] km_wdata,
    // commands
    input  wire        c_sfmsg,
    input  wire        c_grind,
    input  wire        c_slmsg,
    input  wire [7:0]  ld,             // the signing leaf's depth
    input  wire        lidx,           //   and its index
    output wire        idle,
    output reg         failed,
    output reg         bad,
    // bits of the stateless digest, when asked for
    input  wire        c_bits,
    input  wire [7:0]  bit_at,
    input  wire [5:0]  bit_n,
    output wire        tb_valid,
    output wire        tb_bit,
    // the 16 bytes to sign out
    output wire        n_tvalid,
    input  wire        n_tready,
    output wire [31:0] n_tdata,
    output wire        n_tlast,
    // pieces of the signature out
    output wire        i_tvalid,
    input  wire        i_tready,
    output wire [31:0] i_tdata,
    output wire [2:0]  i_n,
    // the hash engine
    output wire        rq_tvalid,
    input  wire        rq_tready,
    output wire [31:0] rq_tdata,
    output wire        rq_tlast,
    input  wire        rs_tvalid,
    output wire        rs_tready,
    input  wire [31:0] rs_tdata,
    input  wire        rs_tlast,
    input  wire        rs_head,
    input  wire [2:0]  rs_idx
);
    localparam [8:0] CONSTANT_SUM = 9'd240;
    localparam [7:0] T_GRIND = 8'd22;
    // Where things are in the key memory, in words (key_mem.v has the layout).
    localparam [5:0] KM_DG = 6'd32, KM_RND = 6'd40, KM_POS = 6'd44;

    localparam [3:0] S_IDLE = 4'd0, S_GO = 4'd1, S_SEND = 4'd2, S_WAIT = 4'd3, S_RES = 4'd4,
                     S_ITEM = 4'd5, S_RND = 4'd6, S_NEXT = 4'd7, S_OUT = 4'd8, S_SUM = 4'd10,
                     S_RND2 = 4'd11, S_BW = 4'd12, S_BL = 4'd13, S_BS = 4'd14;
    // A step is one hash, or a piece of the signature. (The hashes' numbers
    // are also in gen_words.py, which must agree.)
    localparam [4:0] T_HI = 5'd1, T_HO = 5'd2, T_DI = 5'd3, T_DO = 5'd4,
                     T_W_LH = 5'd5, T_W_RND = 5'd6, T_W_IDXA = 5'd7, T_W_IDXB = 5'd8,
                     T_GRIND_H = 5'd9, T_W_CNT = 5'd10,
                     T_SHI = 5'd18, T_SHO = 5'd19, T_SDI = 5'd20, T_SDO = 5'd21,
                     T_W_MARK = 5'd22;

    reg [3:0]    state;
    reg [4:0]    step;
    reg          sls;                   // the stateless path's hashes
    reg [15:0]   gcount;                // grinding counter
    reg [8:0]    total;                 // the digits' sum
    reg          sumv;
    reg [31:0]   em;                    // a word of the signature on offer; a word of digits to add
    reg [2:0]    en;
    reg [1:0]    ew;                    // the randomizer's word going out
    reg          o_go;
    assign idle = (state == S_IDLE);

    wire [7:0]   lh  = ~ld;             // the leaf's height: 255 - depth
    wire [6:0]   ldc = (ld > 8'd64) ? 7'd64 : ld[6:0];
    wire [3:0]   isz = ldc[6:3] + {3'd0, |ldc[2:0]};                // bytes the leaf index takes
    wire [71:0]  leafb = {lh, 63'd0, lidx};                          // the signing leaf: height and index

    function [8:0] sum8;
        input [31:0] x;
        sum8 = (({5'd0, x[31:28]} + {5'd0, x[27:24]}) + ({5'd0, x[23:20]} + {5'd0, x[19:16]}))
             + (({5'd0, x[15:12]} + {5'd0, x[11:8]}) + ({5'd0, x[7:4]} + {5'd0, x[3:0]}));
    endfunction

    // ---- a hash: its request, a word a clock ---------------------------------------
    reg [3:0]    blk, wi;
    reg          looking, wv, wlast, hsent;
    reg [5:0]    tma_r;
    reg [31:0]   wsel;
    reg [1:0]    ms_r;
    reg [3:0]    mb_r;
    reg [23:0]   kq_before;
    wire         plain    = (step != T_GRIND_H);                     // from SHA-256's own start
    wire [3:0]   last_blk = (step == T_HI || step == T_SHI) ? 4'd2 : (step == T_GRIND_H) ? 4'd0 : 4'd1;
    wire [31:0]  wtab;
    wire [5:0]   tma;
    wire [1:0]   tms;
    wire [3:0]   tmb;
    sf_words u_words (
        .step(step), .blk(blk), .wi(wi), .leafb(leafb), .a_grind(T_GRIND), .gcount(gcount),
        .ma(tma), .ms(tms), .mb(tmb), .w(wtab));
    // The key memory's part of a word: bytes of the word read for the
    // message word before and of the one read for this one, shifted as the
    // table says, and only the bytes it says.
    reg [31:0] kpart;
    always @* begin
        case (ms_r)
            2'd0:    kpart = kq;
            2'd2:    kpart = {kq_before[15:0], kq[31:16]};
            default: kpart = {kq_before[23:0], kq[31:24]};
        endcase
    end
    wire [31:0]  kbytes  = kpart & {{8{mb_r[3]}}, {8{mb_r[2]}}, {8{mb_r[1]}}, {8{mb_r[0]}}};
    wire [31:0]  header  = {!plain, !plain, 1'b1, ID, 13'd0, step, 8'd0};
    wire         sending = (state == S_SEND);
    wire         w_taken = sending && hsent && wv && rq_tready;
    wire         adv     = !wv || w_taken;
    assign rq_tvalid = sending && (!hsent || wv);
    assign rq_tdata  = hsent ? (wsel ^ kbytes) : header;
    assign rq_tlast  = hsent && wlast;

    // ---- its answer, a word a beat, each to where it is wanted ------------------------
    wire [2:0]   rw = rs_idx;
    assign rs_tready = 1'b1;
    wire         rs_word = rs_tvalid && !rs_head;
    wire         dg_put  = rs_word && (step != T_HO) && (step != T_SHO) && (step != T_GRIND_H);
    wire         rnd_put = rs_word && (step == T_HO || step == T_SHO) && !rw[2];
    wire         grd_put = rs_word && (step == T_GRIND_H);

    // ---- bits of the digest, out of the memory: a word is read and shifted along -----------
    reg [7:0]    boff;                  // the next bit wanted
    reg [5:0]    bn;                    //   and how many more
    reg [4:0]    bpos;                  // the bit of its word that is on top of `em`
    assign tb_valid = (state == S_BS) && (bpos == boff[4:0]);
    assign tb_bit   = em[31];

    // ---- the 16 bytes to sign, out of the memory -------------------------------------------
    wire         o_busy, o_done;
    wire [1:0]   o_at;
    words_out u_out (
        .clk(clk), .rst(rst), .start(o_go), .busy(o_busy), .done(o_done), .v_at(o_at), .v_q(kq),
        .m_tvalid(n_tvalid), .m_tready(n_tready), .m_tdata(n_tdata), .m_tlast(n_tlast));

    assign km_we    = dg_put || rnd_put || grd_put;
    assign km_waddr = dg_put  ? (KM_DG + {3'd0, rw}) :
                      rnd_put ? (KM_RND + {4'd0, rw[1:0]}) : (KM_POS + {4'd0, rw[1:0]});
    assign km_wdata = rs_tdata;
    assign km_raddr = (state == S_SEND) ? (adv ? tma : tma_r) :
                      (state == S_RND || state == S_RND2) ? (KM_RND + {4'd0, ew}) :
                      (state == S_BW || state == S_BL) ? (KM_DG + {3'd0, boff[7:5]}) : (KM_POS + {4'd0, o_at});

    // ---- pieces of the signature ---------------------------------------------------------
    assign i_tvalid = (state == S_ITEM);
    assign i_tdata  = em;
    assign i_n      = en;

    wire unused = &{1'b0, o_busy};

    always @(posedge clk) begin
        o_go <= 1'b0;
        // The word after the one on offer is looked up when that one leaves.
        if (adv) begin
            kq_before <= kq[23:0];
            tma_r     <= tma;
            wv        <= looking;
            if (looking) begin
                wsel  <= wtab;
                ms_r  <= tms;
                mb_r  <= tmb;
                wlast <= (blk == last_blk) && (wi == 4'd15);
                wi    <= wi + 4'd1;
                if (wi == 4'd15) blk <= blk + 4'd1;
                if (blk == last_blk && wi == 4'd15) looking <= 1'b0;
            end
        end
        // The grinding's digits are summed a word at a time, each a clock
        // after it arrived (out of a register).
        sumv <= grd_put;
        if (grd_put) em <= rs_tdata;
        if (sumv) total <= total + sum8(em);
        if (rs_tvalid && rs_head && (rs_tdata[31:8] != header[31:8] || state != S_WAIT)) bad <= 1'b1;

        if (rst) begin
            state    <= S_IDLE;
            looking  <= 1'b0;
            wv       <= 1'b0;
            bad      <= 1'b0;
            failed   <= 1'b0;
        end else begin
            case (state)
                S_IDLE: if (c_bits) begin
                    boff  <= bit_at;
                    bn    <= bit_n;
                    state <= S_BW;
                end else if (c_sfmsg || c_slmsg || c_grind) begin
                    sls    <= c_slmsg;
                    step   <= c_sfmsg ? T_HI : c_slmsg ? T_SHI : T_GRIND_H;
                    gcount <= 16'd0;
                    failed <= 1'b0;
                    state  <= S_GO;
                end

                // Bits of the digest. The word the next bit is in is asked for, and
                // shifted along a bit a clock; the bits wanted are given as they come
                // to the top, and at the word's end the next word is asked for.
                S_BW: state <= S_BL;
                S_BL: begin
                    em    <= kq;
                    bpos  <= 5'd0;
                    state <= S_BS;
                end
                S_BS: begin
                    em   <= {em[30:0], 1'b0};
                    bpos <= bpos + 5'd1;
                    if (tb_valid) begin
                        boff <= boff + 8'd1;
                        bn   <= bn - 6'd1;
                        if (bn == 6'd1)                state <= S_IDLE;
                        else if (boff[4:0] == 5'd31)   state <= S_BW;
                    end
                end

                // One hash: a request to the engine, then its answer.
                S_GO: begin
                    total   <= 9'd0;
                    blk     <= 4'd0;
                    wi      <= 4'd0;
                    looking <= 1'b1;
                    hsent   <= 1'b0;
                    state   <= S_SEND;
                end
                S_SEND: begin
                    if (rq_tready) hsent <= 1'b1;
                    if (w_taken && wlast) state <= S_WAIT;
                end
                S_WAIT: if (rs_tvalid && rs_tlast) state <= S_RES;

                // What the hash was, and what comes next.
                S_RES: begin
                    state <= S_GO;
                    case (step)
                        T_HI:  step <= T_HO;
                        T_HO:  step <= T_DI;
                        T_DI:  step <= T_DO;
                        T_DO: begin                      // the signature begins: the leaf's height
                            em    <= {lh, 24'd0};
                            en    <= 3'd1;
                            step  <= T_W_LH;
                            state <= S_ITEM;
                        end
                        T_SHI: step <= T_SHO;
                        T_SHO: step <= T_SDI;
                        T_SDI: step <= T_SDO;
                        T_SDO: begin                     // a stateless signature begins: its mark
                            em    <= {8'hff, 24'd0};
                            en    <= 3'd1;
                            step  <= T_W_MARK;
                            state <= S_ITEM;
                        end
                        default: state <= S_SUM;         // T_GRIND_H: (a clock for the last word's sum)
                    endcase
                end
                // The digits must add up to the constant: if they do, the counter
                // into the signature; if not, the next counter.
                S_SUM: begin
                    if (total == CONSTANT_SUM) begin
                        em    <= {gcount, 16'd0};
                        en    <= 3'd2;
                        step  <= T_W_CNT;
                        state <= S_ITEM;
                    end else if (gcount == 16'hffff) begin
                        failed <= 1'b1;
                        state  <= S_IDLE;
                    end else begin
                        gcount <= gcount + 16'd1;
                        state  <= S_GO;
                    end
                end

                // A piece of the signature on offer, until it is taken.
                S_ITEM: if (i_tready) state <= S_NEXT;
                S_NEXT: begin
                    case (step)
                        T_W_LH, T_W_MARK: begin          // then the randomizer, four words out of the memory
                            ew    <= 2'd0;
                            step  <= T_W_RND;
                            state <= S_RND;
                        end
                        T_W_RND: begin
                            ew <= ew + 2'd1;
                            if (ew != 2'd3) begin
                                state <= S_RND;
                            end else if (sls) begin
                                state <= S_IDLE;
                            end else begin               // then the leaf index: zero bytes, and the one that can be 1
                                em    <= (isz <= 4'd4) ? ({31'd0, lidx} << {4'd4 - isz, 3'd0}) : 32'd0;
                                en    <= (isz <= 4'd4) ? isz[2:0] : 3'd4;
                                step  <= (isz <= 4'd4) ? T_W_IDXB : T_W_IDXA;
                                state <= S_ITEM;
                            end
                        end
                        T_W_IDXA: begin
                            em    <= {31'd0, lidx} << {4'd8 - isz, 3'd0};
                            en    <= isz[2:0] - 3'd4;
                            step  <= T_W_IDXB;
                            state <= S_ITEM;
                        end
                        T_W_IDXB: state <= S_IDLE;
                        default: begin                   // T_W_CNT: the counter is out; the 16 bytes to sign follow
                            o_go  <= 1'b1;
                            state <= S_OUT;
                        end
                    endcase
                end
                // The memory is asked for the randomizer's word, and answers a clock later.
                S_RND: state <= S_RND2;
                S_RND2: begin
                    em    <= kq;
                    en    <= 3'd4;
                    state <= S_ITEM;
                end

                default: if (o_done) state <= S_IDLE;    // S_OUT
            endcase
        end
    end
endmodule
