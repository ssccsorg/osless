// Behavioral LUT4 for Verilator lint and simulation.
module LUT4 #(
    parameter [15:0] INIT = 16'h0000
) (
    input  wire A, B, C, D,
    output wire Z
);
    assign Z = INIT[{D, C, B, A}];
endmodule

// ECP5 user configuration clock primitive: user logic drives the flash clock
// pin with USRMCLKI while USRMCLKTS is low.
module USRMCLK (
    input wire USRMCLKI,
    input wire USRMCLKTS
);
    wire unused = &{1'b0, USRMCLKI, USRMCLKTS};
endmodule
