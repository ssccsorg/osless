// seed_source.v -- bytes for a seed, out of a bit that changes by itself.
//
// The bit comes from outside (`osc_bit`): on an FPGA a few ring
// oscillators, each sampled by the clock, the samples XORed
// (fpga/common/ro_bank.v); in simulation a stand-in. While `run` is
// high the oscillators are enabled and, after one window's warm-up,
// every WINDOW samples (2**FOLD_LOG2) are folded into one bit by XOR,
// and every eight such bits come out as a byte.
//
// One check, so that a source that has stopped does not make a key
// everybody can make: in every window the bit must have changed at
// least MIN_FLIPS times. If it has not, `bad` goes up and stays up
// until `run` goes down, and no further byte comes out.
//
// THIS IS NOT A QUALIFIED SOURCE OF RANDOMNESS. There is no estimate of
// how much entropy a byte carries and nothing conditions the bytes: they
// are what the oscillators gave, folded. It is here so that a device can
// make its own key and the rest can be worked on; what a real device
// uses is a decision still to be made. `last` (the 32 newest samples)
// is for a test build to show, so that the bit can be looked at.
module seed_source #(
    parameter FOLD_LOG2 = 10,           // samples folded into a bit: 2**FOLD_LOG2 (at least 2**4)
    parameter MIN_FLIPS = 8             // changes of the bit a window must show (below 2**FOLD_LOG2)
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        run,             // gather bytes (a level)
    output wire        osc_en,          // the oscillators run
    input  wire        osc_bit,         // their bit, already sampled by `clk` once
    output reg         valid,           // a byte, for one clock
    output reg  [7:0]  data,
    output reg         bad,             // the bit did not change as it must
    input  wire        watch,           // keep the oscillators running for `last`, whether or not bytes are gathered
    output reg  [31:0] last             // the 32 newest samples, the newest lowest
);
    localparam integer I_MIN = MIN_FLIPS;
    localparam [FOLD_LOG2-1:0] MIN = I_MIN[FOLD_LOG2-1:0];

    assign osc_en = run || watch;

    reg                 s0, s, s_d;     // the bit, settled; and the one before
    reg [FOLD_LOG2-1:0] n;              // sample of the window
    reg [FOLD_LOG2-1:0] flips;          // changes seen in the window (it stops counting at its top)
    reg                 fold;
    reg                 warm;           // the first window has gone by
    reg [2:0]           bits;
    reg [6:0]           sh;
    wire                flip    = (s != s_d);
    wire [FOLD_LOG2-1:0] flips1 = flips + {{(FOLD_LOG2 - 1){1'b0}}, flip && !(&flips)};
    wire                last_n  = &n;

    always @(posedge clk) begin
        s0    <= osc_bit;
        s     <= s0;
        s_d   <= s;
        valid <= 1'b0;
        if (osc_en) last <= {last[30:0], s};
        if (rst || !run) begin
            n     <= {FOLD_LOG2{1'b0}};
            flips <= {FOLD_LOG2{1'b0}};
            fold  <= 1'b0;
            warm  <= 1'b0;
            bits  <= 3'd0;
            bad   <= 1'b0;
        end else begin
            n     <= n + {{(FOLD_LOG2 - 1){1'b0}}, 1'b1};
            flips <= flips1;
            fold  <= fold ^ s;
            if (last_n) begin
                flips <= {FOLD_LOG2{1'b0}};
                fold  <= 1'b0;
                warm  <= 1'b1;
                if (warm && !bad) begin
                    if (flips1 < MIN) begin
                        bad <= 1'b1;
                    end else begin
                        sh   <= {sh[5:0], fold ^ s};
                        bits <= bits + 3'd1;
                        if (bits == 3'd7) begin
                            valid <= 1'b1;
                            data  <= {sh, fold ^ s};
                        end
                    end
                end
            end
        end
    end
endmodule
