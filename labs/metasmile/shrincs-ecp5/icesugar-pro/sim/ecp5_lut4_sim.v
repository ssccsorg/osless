// Behavioral LUT4 for Verilator lint and simulation.
module LUT4 #(
    parameter [15:0] INIT = 16'h0000
) (
    input  wire A, B, C, D,
    output wire Z
);
    assign Z = INIT[{D, C, B, A}];
endmodule
