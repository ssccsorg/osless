`default_nettype none
// Clock liveness probe: a square wave of one bit time at BAUD.
// A host at BAUD reads a repeating byte while the clock runs and a constant
// line when it does not, so the answer needs no LED and no meter.
module w_clock_probe #(
    parameter integer CLK_HZ = 25_000_000,
    parameter integer BAUD   = 115_200
) (
    input  wire clk,
    output wire uart_txd
);
    localparam integer DIV = (CLK_HZ + (BAUD / 2)) / BAUD;
    localparam integer CW  = $clog2(DIV);
    localparam [31:0]  LAST = DIV - 1;

    reg [CW-1:0] cnt;
    reg          half;

    always @(posedge clk) begin
        if (cnt == LAST[CW-1:0]) begin
            cnt  <= {CW{1'b0}};
            half <= ~half;
        end else begin
            cnt <= cnt + 1'b1;
        end
    end

    assign uart_txd = half;
endmodule
`default_nettype wire
