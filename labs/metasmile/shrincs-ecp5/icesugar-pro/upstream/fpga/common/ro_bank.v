// ro_bank.v -- a few ring oscillators and a flop on each: the bit that
// changes by itself, for rtl/seed_source.v. For an Efinix FPGA only: a
// loop of inverters has no meaning in a simulator, and the tests use a
// stand-in.
//
// Each ring is an odd number of inverters closed on itself through a
// gate that stops it (`en` low: the ring rests). Every ring has a
// different length (3, 5, 7 ... inverters), so that no two run at one
// frequency. Each ring's output is sampled by the clock in a flop of its
// own, and the samples are XORed and registered: `bit_o` changes when
// any ring's sample does.
//
// The loops are meant, and so is every inverter. Written as plain logic,
// synthesis folds a ring into one look-up table that feeds itself, and
// merges rings that are alike into one, whose XOR is then nothing at
// all; so each stage is a look-up table placed by name, and no two rings
// are alike. The tools report the loops (EFX-0654), and timing analysis
// leaves them out.
module ro_bank #(
    parameter RINGS = 8
) (
    input  wire clk,
    input  wire en,
    output reg  bit_o
);
    wire [RINGS-1:0] ring;
    reg  [RINGS-1:0] sample;
    genvar g;
    generate
        for (g = 0; g < RINGS; g = g + 1) begin : g_ring
            ro_ring #(.STAGES(3 + 2 * g)) u_ring (.en(en), .o(ring[g]));
        end
    endgenerate
    always @(posedge clk) begin
        sample <= ring;
        bit_o  <= ^sample;
    end
endmodule

module ro_ring #(
    parameter STAGES = 3                // an odd number
) (
    input  wire en,
    output wire o
);
    (* syn_keep = "true" *) wire [STAGES-1:0] w;
    // NAND with the enable closes the ring; every other stage inverts.
    EFX_LUT4 #(.LUTMASK(16'h7777)) u_gate (.I0(en), .I1(w[STAGES-1]), .I2(1'b0), .I3(1'b0), .O(w[0]));
    genvar i;
    generate
        for (i = 1; i < STAGES; i = i + 1) begin : g_inv
            EFX_LUT4 #(.LUTMASK(16'h5555)) u_inv (.I0(w[i-1]), .I1(1'b0), .I2(1'b0), .I3(1'b0), .O(w[i]));
        end
    endgenerate
    assign o = w[STAGES-1];
endmodule
