// signer_ctl.v -- what the device does, one thing at a time: a request
// signed, and around that the store read at power-up, a key's tree
// prepared, a key wiped.
//
// This is where the one rule is. A request is signed with the next
// one-time leaf if there is one and its counter is certain; otherwise,
// or if its flag asks for it, with a stateless signature, which spends
// nothing; if that is not allowed (the page's FALLBACK), it is refused.
// To sign with a leaf the store first advances the counter in the
// non-volatile memory and reads it back; only with the counter that
// gives is the signer started (`sg_start`), and there is no other path
// to it. A counter is asked for only when the signer can use it: asking
// spends it. A signature is reported made only if the signer says so:
// it has then led to the key's root.
//
// Every request that comes in whole (`rq_done`) gets exactly one
// response (`rs_go`, with its result byte and the counter it used), and
// nothing else is begun until that response has gone (`rs_done`).
//
// Making a key is not here (key_maker.v): this waits while one is made
// (`mk_go` to `km_done`) and then does what it does after any change of
// what the store holds: reads it again if it must, and prepares the
// key's tree.
module signer_ctl (
    input  wire        clk,
    input  wire        rst,
    // a request, and its response
    input  wire        rq_done,
    input  wire        rq_stateless,
    input  wire [7:0]  rq_key,
    output wire        rs_go,
    output reg  [7:0]  rs_result,
    output wire        rs_signed,
    output reg  [31:0] rs_counter,
    input  wire        rs_done,
    // the page
    input  wire        fallback,
    input  wire        wipe_go,
    // a key being made
    input  wire        mk_go,
    input  wire        km_done,
    input  wire        km_reload,
    output wire        rq_begun,        // a request to sign is being acted on (it closes the seed window)
    output wire        tree_bad,        // the tree of the key just made could not be prepared
    // the store
    output reg         cmd_load,
    output reg         cmd_reserve,
    output reg         cmd_wipe,
    input  wire        cmd_provision,
    input  wire        st_done,
    input  wire        st_ok,
    input  wire        st_bad,
    input  wire        st_loaded,
    input  wire [1:0]  st_state,
    input  wire [31:0] st_counter,
    // the signer
    output reg         sg_start,
    output reg         sg_start_sl,
    output reg         sg_prepare,
    input  wire        sg_ready,
    input  wire        sg_done,
    input  wire [1:0]  sg_status,
    input  wire [31:0] sg_elapsed,
    // what it says of itself
    output wire        idle,
    output wire [31:0] next_leaf,
    output reg  [31:0] prep_clk,
    output reg  [31:0] sign_clk,
    output reg  [31:0] total_clk
);
`include "signer_results.vh"

    localparam [3:0] A_BOOT = 4'd0, A_IDLE = 4'd1, A_REQ = 4'd2, A_STORE = 4'd3, A_PREP = 4'd4,
                     A_SIGN = 4'd5, A_RSP = 4'd6, A_SEND = 4'd7, A_KEY = 4'd8, A_WIPE = 4'd9;
    localparam [1:0] W_BOOT = 2'd0, W_SIGN = 2'd1, W_MAKE = 2'd2;

    // The result byte of a signature, and of each refusal.
    localparam [7:0] R_SIGNED    = 8'd1 << RES_SIGNED,
                     R_STATELESS = (8'd1 << RES_SIGNED) | (8'd1 << RES_STATELESS),
                     R_NO_KEY    = (8'd1 << RES_REFUSED) | (8'd1 << RES_NO_KEY),
                     R_MEMORY    = (8'd1 << RES_REFUSED) | (8'd1 << RES_MEMORY),
                     R_KEY_BAD   = (8'd1 << RES_REFUSED) | (8'd1 << RES_KEY_BAD),
                     R_CHECK     = (8'd1 << RES_REFUSED) | (8'd1 << RES_CHECK),
                     R_NO_LEAF   = (8'd1 << RES_REFUSED) | (8'd1 << RES_NO_LEAF);

    reg [3:0]    a;
    reg [1:0]    what;                  // what the store and the signer are being used for
    reg          resv;                  // a counter was asked for, for this request
    reg          tried;                 //   and its tree's preparing was tried
    reg          sl_run;                //   the signer was started for a stateless signature
    reg [31:0]   tclk;
    // The next unused leaf: what the store read; or, when the last thing it
    // did was to hand a counter out, the one after that.
    reg          asked_resv, gave;
    assign next_leaf = st_counter + {31'd0, gave};

    assign idle      = (a == A_IDLE);
    assign rs_go     = (a == A_RSP);
    assign rs_signed = rs_result[RES_SIGNED];
    assign rq_begun  = (a == A_REQ);
    assign tree_bad  = (a == A_PREP) && sg_done && (what == W_MAKE) && (sg_status != 2'd1);

    always @(posedge clk) begin
        cmd_load    <= 1'b0;
        cmd_reserve <= 1'b0;
        cmd_wipe    <= 1'b0;
        sg_start    <= 1'b0;
        sg_start_sl <= 1'b0;
        sg_prepare  <= 1'b0;
        tclk        <= tclk + 32'd1;
        if (rst) begin
            a         <= A_BOOT;
            gave      <= 1'b0;
            prep_clk  <= 32'd0;
            sign_clk  <= 32'd0;
            total_clk <= 32'd0;
        end else begin
            if (cmd_reserve)                                 asked_resv <= 1'b1;
            else if (cmd_load || cmd_provision || cmd_wipe)  asked_resv <= 1'b0;
            if (st_done) gave <= asked_resv && st_ok;

            case (a)
                A_BOOT: begin                            // read what the memory holds
                    cmd_load <= 1'b1;
                    what     <= W_BOOT;
                    a        <= A_STORE;
                end

                A_IDLE: begin
                    if (mk_go) begin                     // (the page asks only when nothing is in hand)
                        a <= A_KEY;
                    end else if (wipe_go) begin
                        cmd_wipe <= 1'b1;
                        a        <= A_WIPE;
                    end else if (rq_done) begin
                        a <= A_REQ;
                    end
                end

                // ---- a request to sign ------------------------------------------------
                A_REQ: begin
                    tclk       <= 32'd0;
                    what       <= W_SIGN;
                    tried      <= 1'b0;
                    rs_counter <= 32'd0;
                    if (rq_key != 8'd0) begin
                        rs_result <= R_NO_KEY;
                        a         <= A_RSP;
                    end else begin
                        // A counter is spent by asking: ask only for a signature that is to
                        // use a leaf, and only if the signer can sign with it.
                        resv <= !rq_stateless && sg_ready && st_loaded;
                        if (!rq_stateless && sg_ready && st_loaded) cmd_reserve <= 1'b1;
                        else                                        cmd_load    <= 1'b1;
                        a <= A_STORE;
                    end
                end

                // The store has been asked something.
                A_STORE: if (st_done) begin
                    if (what == W_SIGN) begin
                        if (resv && st_ok) begin         // a counter is reserved: now, and only now, sign with it
                            sg_start   <= 1'b1;
                            sl_run     <= 1'b0;
                            rs_counter <= st_counter;
                            a          <= A_SIGN;
                        end else if (st_bad) begin
                            rs_result <= R_MEMORY;
                            a         <= A_RSP;
                        end else if (st_state == 2'd0) begin
                            rs_result <= R_NO_KEY;
                            a         <= A_RSP;
                        end else if (rq_stateless || (st_state != 2'd3 && fallback)) begin
                            // Stateless: asked for; or a key with no leaf left, or none
                            // whose counter is certain. It needs the key and nothing else.
                            sg_start_sl <= 1'b1;
                            sl_run      <= 1'b1;
                            a           <= A_SIGN;
                        end else if (st_state != 2'd3) begin
                            rs_result <= R_NO_LEAF;
                            a         <= A_RSP;
                        end else if (!sg_ready && !tried) begin      // a leaf is there, the tree is not prepared
                            sg_prepare <= 1'b1;
                            tried      <= 1'b1;
                            a          <= A_PREP;
                        end else if (!sg_ready) begin
                            rs_result <= R_KEY_BAD;
                            a         <= A_RSP;
                        end else if (!resv) begin        // the signer can sign: now ask for the counter
                            resv        <= 1'b1;
                            cmd_reserve <= 1'b1;
                        end else begin                   // asked, and none given, by a store that says one is there
                            rs_result <= R_MEMORY;
                            a         <= A_RSP;
                        end
                    end else if (st_state == 2'd3 && !sg_ready) begin    // a key to sign with: prepare its tree
                        sg_prepare <= 1'b1;
                        a          <= A_PREP;
                    end else begin
                        a <= A_IDLE;
                    end
                end
                A_PREP: if (sg_done) begin
                    prep_clk <= sg_elapsed;
                    if (what == W_SIGN) begin            // back to the store, for the counter or for the refusal
                        resv        <= (sg_status == 2'd1);
                        if (sg_status == 2'd1) cmd_reserve <= 1'b1;
                        else                   cmd_load    <= 1'b1;
                        a <= A_STORE;
                    end else begin
                        a <= A_IDLE;
                    end
                end
                A_SIGN: if (sg_done) begin
                    sign_clk <= sg_elapsed;
                    rs_result <= (sg_status != 2'd1) ? R_CHECK : sl_run ? R_STATELESS : R_SIGNED;
                    a <= A_RSP;
                end

                // ---- the response: asked for in one clock, then waited out ----
                A_RSP: begin
                    total_clk <= tclk;
                    a         <= A_SEND;
                end
                A_SEND: if (rs_done) begin
                    a <= A_IDLE;
                end

                // ---- a key being made: when that has ended, what the store holds is
                // looked at as after any other change to it ----
                A_KEY: if (km_done) begin
                    what <= W_MAKE;
                    if (km_reload) begin                 // no key came of it: back to what the memory holds
                        cmd_load <= 1'b1;
                        a        <= A_STORE;
                    end else if (st_state == 2'd3 && !sg_ready) begin
                        sg_prepare <= 1'b1;
                        a          <= A_PREP;
                    end else begin
                        a <= A_IDLE;
                    end
                end

                A_WIPE: if (st_done) begin
                    a <= A_IDLE;
                end
                default: a <= A_IDLE;
            endcase
        end
    end
endmodule
