// ro_bank_ecp5.v -- eight ring oscillators for the ECP5 fabric.
// Same interface and stage counts as fpga/common/ro_bank.v, with LUT4
// primitives in place of EFX_LUT4 so synthesis keeps every stage.
//
// en gates bit_o instead of the ring: nextpnr-ecp5 mis-times a clocked
// enable entering a combinational loop. The rings free-run; when en is
// low bit_o is 0, the same value the stopped Efinix rings produce.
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
            ro_ring #(.STAGES(3 + 2 * g)) u_ring (.en(1'b1), .o(ring[g]));
        end
    endgenerate
    always @(posedge clk) begin
        sample <= ring;
        bit_o  <= en ? (^sample) : 1'b0;
    end
endmodule

module ro_ring #(
    parameter STAGES = 3
) (
    input  wire en,
    output wire o
);
    (* keep = "true" *) wire [STAGES-1:0] w;
    // A=enable, B=feedback: NAND. INIT 0x7777 matches the Efinix LUT mask.
    (* keep = "true" *) LUT4 #(.INIT(16'h7777)) u_gate (
        .A(en), .B(w[STAGES-1]), .C(1'b0), .D(1'b0), .Z(w[0]));
    genvar i;
    generate
        for (i = 1; i < STAGES; i = i + 1) begin : g_inv
            // A=previous stage: inverter.
            (* keep = "true" *) LUT4 #(.INIT(16'h5555)) u_inv (
                .A(w[i-1]), .B(1'b0), .C(1'b0), .D(1'b0), .Z(w[i]));
        end
    endgenerate
    assign o = w[STAGES-1];
endmodule
