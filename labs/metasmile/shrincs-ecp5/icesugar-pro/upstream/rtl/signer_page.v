// signer_page.v -- the signer's register page, an AXI4-Lite slave.
//
// What is in it and where: host/regmap.py, which writes signer_regs.vh
// and docs/regmap.md. Nothing in the page is needed to sign; signing is
// the record path's (signer_app.v). The page says what the device holds,
// carries two settings, and is where a key is made.
//
// One access at a time in each direction; every response is registered.
// A write to a word that is read-only or not there, or with some of its
// bytes disabled, is answered with an error (SLVERR), and so is anything
// asked for that cannot be done now: making a key while there is one,
// reading the public key while the device works. A read of a word that
// is not there gives 0.
//
// The public key, the tree and the seed are not kept here: they are read
// from the signer's key memory, a word at a time (`kr_at` is the number
// of the word's first byte in the key, `kr_word` the word a clock later,
// first byte on top), which can only be done while the device is idle.
// On the bus a word of bytes has its first byte lowest.
module signer_page #(
    parameter CLK_HZ      = 100000000,
    parameter CORES       = 1,
    parameter XMSS_HEIGHT = 9,
    parameter FORS_HEIGHT = 13,
    parameter TEST        = 0           // 1: the seed-in window and the wipe exist
) (
    input  wire        clk,
    input  wire        rst,
    // the bus
    input  wire [7:0]  s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output wire        s_axil_awready,
    input  wire [31:0] s_axil_wdata,
    input  wire [3:0]  s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output wire        s_axil_wready,
    output reg  [1:0]  s_axil_bresp,
    output reg         s_axil_bvalid,
    input  wire        s_axil_bready,
    input  wire [7:0]  s_axil_araddr,
    input  wire        s_axil_arvalid,
    output wire        s_axil_arready,
    output reg  [31:0] s_axil_rdata,
    output reg  [1:0]  s_axil_rresp,
    output reg         s_axil_rvalid,
    input  wire        s_axil_rready,
    // what the device says of itself
    input  wire        idle,            // it is doing nothing: things can be asked of it
    input  wire        have_key,        // the store holds a key
    input  wire [1:0]  key_state,
    input  wire        prepared,
    input  wire        mem_bad,
    input  wire        seed_open,
    input  wire [1:0]  mk_last,
    input  wire [31:0] counter,
    input  wire [31:0] clk_key,
    input  wire [31:0] clk_tree,
    input  wire [31:0] clk_sign,
    input  wire [31:0] clk_total,
    // the key memory
    output wire [6:0]  kr_at,
    input  wire [31:0] kr_word,
    // settings, and what is asked for by a write (one-clock pulses)
    output reg         fallback,
    output reg  [7:0]  key_depth,
    output reg         mk_go,
    output reg         mk_export,
    output reg         seed_taken,
    output reg         wipe_go,
    output reg         si_valid,        // a word of a seed from the host
    output reg         si_first,        //   the first of the twelve
    input  wire [3:0]  si_next,         //   how many have been taken in order (0: none; 12: all)
    output reg  [31:0] si_data,
    input  wire        si_busy,         //   the one before is still being taken
    // the seed source's bit, for a test build to show
    output reg         src_watch,       // keep its oscillators running
    input  wire [31:0] src_last         // its 32 newest samples
);
`include "signer_regs.vh"
    localparam [1:0] OKAY = 2'b00, SLVERR = 2'b10;

    wire [31:0] clock_hz = CLK_HZ;
    wire [31:0] cores_w  = CORES;
    wire [31:0] xh_w     = XMSS_HEIGHT;
    wire [31:0] fh_w     = FORS_HEIGHT;
    wire        test     = (TEST != 0);

    // ---- writes ---------------------------------------------------------------------------
    wire [7:0] wa       = s_axil_awaddr;
    wire       w_seedin = test && (wa >= R_SEED_IN) && (wa < R_SEED_IN + 8'd48);
    // A word of a seed is passed on a byte a clock: the next waits for it,
    // and so does a make-key, which is for the whole seed.
    wire       wr_fire  = s_axil_awvalid && s_axil_wvalid && (!s_axil_bvalid || s_axil_bready)
                          && !((w_seedin || wa == R_MAKE_KEY) && si_busy);
    assign s_axil_awready = wr_fire;
    assign s_axil_wready  = wr_fire;

    wire whole = (s_axil_wstrb == 4'hf) && (wa[1:0] == 2'd0);
    // A seed's words are taken in order: the first at any time, another only
    // if it is the one after the last taken.
    wire [7:0] si_o   = wa - R_SEED_IN;
    wire       si_ord = (si_o[5:2] == 4'd0) || (si_o[5:2] == si_next);
    // A key is made from the device's own seed, or (a test build) from a whole
    // one the host wrote; with a host's seed begun and not whole, from neither.
    wire mk_ok = (s_axil_wdata[31:8] == MAKE_KEY_MAGIC) && idle && !have_key && (key_depth != 8'd0)
                 && (si_next == 4'd0 || si_next == 4'd12);

    always @(posedge clk) begin
        mk_go      <= 1'b0;
        seed_taken <= 1'b0;
        wipe_go    <= 1'b0;
        si_valid   <= 1'b0;
        if (rst) begin
            s_axil_bvalid <= 1'b0;
            fallback      <= 1'b1;
            key_depth     <= 8'd255;
            src_watch     <= 1'b0;
        end else begin
            if (s_axil_bvalid && s_axil_bready) s_axil_bvalid <= 1'b0;
            if (wr_fire) begin
                s_axil_bvalid <= 1'b1;
                s_axil_bresp  <= SLVERR;
                if (!whole) begin
                    // nothing
                end else if (wa == R_FALLBACK) begin
                    fallback     <= s_axil_wdata[0];
                    s_axil_bresp <= OKAY;
                end else if (wa == R_KEY_DEPTH) begin
                    key_depth    <= s_axil_wdata[7:0];
                    s_axil_bresp <= OKAY;
                end else if (wa == R_MAKE_KEY) begin
                    if (mk_ok) begin
                        mk_go        <= 1'b1;
                        mk_export    <= s_axil_wdata[0];
                        s_axil_bresp <= OKAY;
                    end
                end else if (wa == R_SEED_TAKEN) begin
                    seed_taken   <= 1'b1;
                    s_axil_bresp <= OKAY;
                end else if (w_seedin) begin
                    if (idle && !have_key && si_ord) begin
                        si_valid     <= 1'b1;
                        si_first     <= (wa == R_SEED_IN);
                        si_data      <= s_axil_wdata;
                        s_axil_bresp <= OKAY;
                    end
                end else if (test && wa == R_WIPE) begin
                    if (s_axil_wdata == WIPE_MAGIC && idle) begin
                        wipe_go      <= 1'b1;
                        s_axil_bresp <= OKAY;
                    end
                end else if (test && wa == R_SOURCE_RUN) begin
                    src_watch    <= s_axil_wdata[0];
                    s_axil_bresp <= OKAY;
                end
            end
        end
    end

    // ---- reads --------------------------------------------------------------------------
    // Three clocks each: the address is taken; the key memory (if it is one
    // of its words) is asked; its answer is there and is passed on.
    reg [1:0]  rd_ph;                   // 0 nothing in hand, 1 the memory is being asked, 2 it has answered
    reg [7:0]  ra;
    reg        was_idle;
    wire       rd_fire = s_axil_arvalid && (rd_ph == 2'd0) && (!s_axil_rvalid || s_axil_rready);
    assign s_axil_arready = rd_fire;

    wire        r_pub  = (ra >= R_PUBKEY) && (ra < R_PUBKEY + 8'd48);
    wire        r_seed = (ra >= R_SEED) && (ra < R_SEED + 8'd48);
    wire        r_tree = (ra == R_TREE);
    wire [7:0]  pub_o  = ra - R_PUBKEY;                  // 0, 4, .. 44: byte of the public key
    wire [7:0]  seed_o = ra - R_SEED;
    // In the key: the seed is its first 48 bytes; pk_seed and the stateless
    // root are bytes 32 to 63, shape and depth 64 and 65, the stateful root from 66.
    assign kr_at = r_seed ? seed_o[6:0] :
                   r_tree ? 7'd64 :
                   (pub_o < 8'd32) ? (7'd32 + pub_o[6:0]) : (7'd34 + pub_o[6:0]);
    wire [31:0] kbus   = {kr_word[7:0], kr_word[15:8], kr_word[23:16], kr_word[31:24]};
    // Whether the word asked for is the key memory's, and there to be read.
    wire        keyed  = (r_pub && key_state != 2'd0) || (r_tree && key_state != 2'd0) || (r_seed && seed_open);

    reg [31:0] plain;
    always @* begin
        case (ra)
            R_APP_ID:       plain = APP_ID_VAL;
            R_APP_VER:      plain = APP_VER_VAL;
            R_STATE:        plain = {22'd0, mk_last, 1'b0, test, seed_open, mem_bad, prepared, key_state, !idle};
            R_COUNTER:      plain = counter;
            R_CLOCKS_KEY:   plain = clk_key;
            R_CLOCKS_TREE:  plain = clk_tree;
            R_CLOCKS_SIGN:  plain = clk_sign;
            R_CLOCKS_TOTAL: plain = clk_total;
            R_PARAMS:       plain = {12'd0, fh_w[3:0], 4'd0, xh_w[3:0], 4'd0, cores_w[3:0]};
            R_CLOCK_HZ:     plain = clock_hz;
            R_FALLBACK:     plain = {31'd0, fallback};
            R_KEY_DEPTH:    plain = {24'd0, key_depth};
            R_SOURCE_RAW:   plain = test ? src_last : 32'd0;
            default:        plain = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        was_idle <= idle;
        if (rst) begin
            s_axil_rvalid <= 1'b0;
            rd_ph         <= 2'd0;
        end else begin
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
                s_axil_rdata  <= plain;
                if (ra[1:0] != 2'd0) begin
                    s_axil_rdata <= 32'd0;
                end else if (keyed) begin
                    // The memory was asked the clock before; it answered only if
                    // the device was idle then, and is idle still.
                    s_axil_rdata <= r_tree ? {16'd0, kbus[15:0]} : kbus;
                    if (!idle || !was_idle) begin
                        s_axil_rdata <= 32'd0;
                        s_axil_rresp <= SLVERR;
                    end
                end
            end
        end
    end
    wire unused = &{1'b0, cores_w[31:4], xh_w[31:4], fh_w[31:4], pub_o[7], seed_o[7], si_o[7:6], si_o[1:0]};
endmodule
