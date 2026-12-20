// Simulation model for the ECP5 EHXPLLL primitive used by pll24.v.
// Lint and simulation only; synthesis uses the real ECP5 primitive.
module EHXPLLL #(
    parameter PLLRST_ENA = "DISABLED",
    parameter INTFB_WAKE = "DISABLED",
    parameter STDBY_ENABLE = "DISABLED",
    parameter DPHASE_SOURCE = "DISABLED",
    parameter OUTDIVIDER_MUXA = "DIVA",
    parameter OUTDIVIDER_MUXB = "DIVB",
    parameter OUTDIVIDER_MUXC = "DIVC",
    parameter OUTDIVIDER_MUXD = "DIVD",
    parameter CLKI_DIV = 1,
    parameter CLKOP_ENABLE = "ENABLED",
    parameter CLKOP_DIV = 24,
    parameter CLKOP_CPHASE = 9,
    parameter CLKOP_FPHASE = 0,
    parameter CLKOS_ENABLE = "ENABLED",
    parameter CLKOS_DIV = 25,
    parameter CLKOS_CPHASE = 0,
    parameter CLKOS_FPHASE = 0,
    parameter FEEDBK_PATH = "CLKOP",
    parameter CLKFB_DIV = 1
)(
    input  wire RST,
    input  wire STDBY,
    input  wire CLKI,
    output wire CLKOP,
    output wire CLKOS,
    output wire CLKOS2,
    output wire CLKOS3,
    input  wire CLKFB,
    output wire CLKINTFB,
    input  wire PHASESEL0,
    input  wire PHASESEL1,
    input  wire PHASEDIR,
    input  wire PHASESTEP,
    input  wire PHASELOADREG,
    input  wire PLLWAKESYNC,
    input  wire ENCLKOP,
    output wire LOCK,
    output wire ENCLKOS,
    output wire ENCLKOS2,
    output wire ENCLKOS3,
    output wire INTLOCK,
    output wire REFCLK
);
    assign CLKOP = CLKI;
    assign CLKOS = CLKI;
    assign CLKOS2 = 1'b0;
    assign CLKOS3 = 1'b0;
    assign CLKINTFB = CLKFB;
    assign LOCK = ~RST;
    assign ENCLKOS = 1'b1;
    assign ENCLKOS2 = 1'b1;
    assign ENCLKOS3 = 1'b1;
    assign INTLOCK = ~RST;
    assign REFCLK = CLKI;
endmodule
