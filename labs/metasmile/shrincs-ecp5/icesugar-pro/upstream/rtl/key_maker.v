// key_maker.v -- a key made, which a device does once: the seed taken
// in, the rest of the key's bytes passed to the signer, the two roots
// hashed, the key handed to the store.
//
// Asked for by the page (`mk_go`, only while the device holds no key and
// is doing nothing). The seed is the device's own, 48 bytes gathered
// from its source; in a test build (TEST) a whole seed the host wrote
// to the page beforehand is used instead. The seed's bytes go to the
// signer's key memory, then what follows a seed in a key: 16 bytes of
// nothing, the tree's shape (0) and depth, 16 of nothing. The signer
// makes the two roots that go where the nothing is. Then THE KEY IS
// CHECKED BEFORE IT IS KEPT: the signer is asked for one stateless
// signature with it (of whatever message is in the key memory: it does
// not matter which), and that signature must fold up to the stateless
// root just made. Nothing else stands behind that root: a wrong
// stateful root is found when the key's tree is prepared, but a wrong
// stateless root would only be found at the first stateless signature,
// when the key is long in use. The signature is not sent anywhere. Only
// then is the key given to the store, which writes it to the
// non-volatile memory and reads it back. A key that fails its check is
// not offered to the store: the device still holds no key, and one can
// be made again.
//
// `km_done` ends it, in one clock, with `km_reload` if no key was made
// (the source failed its check, the signer does not make that tree, or
// the key did not pass its own check):
// the key memory then holds something that is not the device's key, and
// the store must be read again. `mk_last` says how it went, and what
// comes after it (the tree prepared, by the controller) can still turn
// a "made" into a "not made" (`tree_bad`).
//
// The seed window (`seed_open`) is opened here and nowhere else: by a
// key that was stored, if the write that asked for it said so. It is
// closed by the page's "seed taken", by the first request to sign
// (`rq_begun`), and by the power going. It is a flag in logic, never
// stored.
module key_maker #(
    parameter TEST = 0
) (
    input  wire        clk,
    input  wire        rst,
    // the page
    input  wire        mk_go,
    input  wire        mk_export,
    input  wire        seed_taken,
    input  wire [7:0]  key_depth,
    input  wire        si_valid,        // a word of a seed from the host (test builds)
    input  wire        si_first,
    input  wire [31:0] si_data,
    output wire [3:0]  si_next,         // words of it taken, in order from the first (12: a whole seed)
    output wire        si_busy,         // the last one is still being passed on
    output reg         seed_open,
    output reg  [1:0]  mk_last,         // the last make-key: 0 none yet, 1 made, 2 not made, 3 the source failed
    output reg  [31:0] gen_clk,         // clocks the signer took over it: the key's hashing, and its check
    // the controller
    input  wire        rq_begun,
    input  wire        tree_bad,        // the tree of the key just made could not be prepared
    output wire        km_done,
    output wire        km_reload,
    // the device's own seed
    output wire        sd_run,
    input  wire        sd_valid,
    input  wire [7:0]  sd_data,
    input  wire        sd_bad,
    // key bytes, to the signer's key memory
    output reg         hk_valid,
    output reg         hk_first,
    output reg  [7:0]  hk_data,
    // the signer
    output reg         sg_keygen,
    output reg         sg_check,        // a stateless signature, to check the key just made
    input  wire        sg_idle,
    input  wire        sg_done,
    input  wire [1:0]  sg_status,
    input  wire [31:0] sg_elapsed,
    // the store
    output reg         cmd_provision,
    input  wire        st_done,
    input  wire        st_ok,
    input  wire        sk_valid,        // it is reading a key into the key memory
    input  wire        hk_next,         // it has taken a byte of the key being stored
    output wire        storing,
    output reg  [6:0]  kx               // the byte of the key it wants next
);
    localparam [2:0] K_IDLE = 3'd0, K_SEED = 3'd1, K_TAIL = 3'd2, K_MAKE = 3'd3, K_STORED = 3'd4, K_CHECK = 3'd5;

    reg [2:0]   k;
    reg [3:0]   seed_n;
    reg [2:0]   si_left;                // bytes of the word in hand still to pass on
    reg [31:0]  si_sh;
    reg         si_one;
    reg [5:0]   sd_n;
    reg [6:0]   mk_i;                   // the byte of the key being passed to the signer
    reg         asked;                  // the check has been asked for

    assign si_next = seed_n;
    assign si_busy = (si_left != 3'd0);
    assign sd_run  = (k == K_SEED);
    assign storing = (k == K_STORED);

    wire stored = (k == K_STORED) && st_done;
    // What the signer says of the operation it has just ended, read in one
    // place: both what is done next and what the controller is told hang on it.
    wire sg_ok  = (sg_status == 2'd1);
    wire failed = (k == K_SEED && sd_bad) || (k == K_MAKE && sg_done && !sg_ok)
               || (k == K_CHECK && asked && sg_done && !sg_ok);
    assign km_done   = stored || failed;
    assign km_reload = failed;

    always @(posedge clk) begin
        if (cmd_provision) kx <= 7'd0;
        else if (hk_next)  kx <= kx + 7'd1;
    end

    always @(posedge clk) begin
        cmd_provision <= 1'b0;
        hk_valid      <= 1'b0;
        sg_keygen     <= 1'b0;
        sg_check      <= 1'b0;
        if (rst) begin
            k         <= K_IDLE;
            seed_open <= 1'b0;
            seed_n    <= 4'd0;
            si_left   <= 3'd0;
            mk_last   <= 2'd0;
            gen_clk   <= 32'd0;
        end else begin
            if (seed_taken || rq_begun) seed_open <= 1'b0;      // (the first request closes the seed window)
            if (tree_bad) mk_last <= 2'd2;
            // Bytes of a key read by the store: whatever seed was here is gone.
            if (sk_valid) seed_n <= 4'd0;

            // A word of a seed from the page: its four bytes to the signer, lowest first.
            // (The page passes on only the first word, or the one after the last.)
            if (si_valid) begin
                si_sh   <= si_data;
                si_left <= 3'd4;
                si_one  <= si_first;
                seed_n  <= si_first ? 4'd1 : (seed_n + 4'd1);
            end else if (si_left != 3'd0) begin
                hk_valid <= 1'b1;
                hk_first <= si_one && (si_left == 3'd4);
                hk_data  <= si_sh[7:0];
                si_sh    <= {8'd0, si_sh[31:8]};
                si_left  <= si_left - 3'd1;
            end

            case (k)
                K_IDLE: if (mk_go) begin                 // (the page asks only when nothing is in hand)
                    mk_i <= 7'd48;
                    sd_n <= 6'd0;
                    // A test build's host may have written a seed; otherwise it is the device's own.
                    k    <= (TEST != 0 && seed_n == 4'd12) ? K_TAIL : K_SEED;
                end
                // The device's own seed: its bytes go to the signer as they come.
                K_SEED: begin
                    if (sd_bad) begin                    // the source did not behave: no key is made of it
                        mk_last <= 2'd3;
                        k       <= K_IDLE;
                    end else if (sd_valid) begin
                        hk_valid <= 1'b1;
                        hk_first <= (sd_n == 6'd0);
                        hk_data  <= sd_data;
                        sd_n     <= sd_n + 6'd1;
                        if (sd_n == 6'd47) k <= K_TAIL;
                    end
                end
                // The seed is in the signer. What follows it in a key: 16 bytes of
                // nothing, the tree's shape (0) and depth, 16 of nothing. Then the
                // signer makes the two roots that go where the nothing is.
                K_TAIL: begin
                    hk_valid <= 1'b1;
                    hk_first <= 1'b0;
                    hk_data  <= (mk_i == 7'd65) ? key_depth : 8'd0;
                    mk_i     <= mk_i + 7'd1;
                    if (mk_i == 7'd81) begin
                        k <= K_MAKE;
                    end
                end
                K_MAKE: begin
                    if (!hk_valid && sg_idle && !sg_done && mk_i == 7'd82) begin
                        sg_keygen <= 1'b1;               // (the last byte has gone in)
                        mk_i      <= 7'd0;
                    end
                    if (sg_done) begin
                        gen_clk <= sg_elapsed;
                        seed_n  <= 4'd0;
                        if (sg_ok) begin                 // the roots are in: now the check
                            asked <= 1'b0;
                            k     <= K_CHECK;
                        end else begin                   // a tree the signer does not make
                            mk_last <= 2'd2;
                            k       <= K_IDLE;
                        end
                    end
                end
                // One stateless signature with the key just made. If it folds up to the
                // key's stateless root the key goes to the store; if not, there is no key.
                K_CHECK: begin
                    if (!asked && sg_idle && !sg_done) begin
                        sg_check <= 1'b1;
                        asked    <= 1'b1;
                    end
                    if (asked && sg_done) begin
                        gen_clk <= gen_clk + sg_elapsed;
                        if (sg_ok) begin
                            cmd_provision <= 1'b1;
                            k             <= K_STORED;
                        end else begin
                            mk_last <= 2'd2;
                            k       <= K_IDLE;
                        end
                    end
                end
                K_STORED: if (st_done) begin
                    mk_last   <= st_ok ? 2'd1 : 2'd2;
                    seed_open <= st_ok && mk_export;
                    k         <= K_IDLE;
                end
                default: k <= K_IDLE;
            endcase
        end
    end
endmodule
