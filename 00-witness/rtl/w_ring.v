`default_nettype none
// Record store with a write port and two read ports. The eviction port is read
// continuously at the write address so the commitment base sees the record it
// is about to replace; the dump port serves the host independently.
module w_ring #(
    parameter integer DEPTH = 1024,
    parameter integer W     = 80,
    parameter integer AW    = 10
) (
    input  wire            clk,
    input  wire            we,
    input  wire [AW-1:0]   waddr,
    input  wire [W-1:0]    wdata,
    input  wire [AW-1:0]   raddr_a,
    output reg  [W-1:0]    rdata_a,
    input  wire [AW-1:0]   raddr_b,
    output reg  [W-1:0]    rdata_b
);
    (* ram_style = "block" *) reg [W-1:0] ma [0:DEPTH-1];
    (* ram_style = "block" *) reg [W-1:0] mb [0:DEPTH-1];

    always @(posedge clk) begin
        if (we) begin
            ma[waddr] <= wdata;
            mb[waddr] <= wdata;
        end
        rdata_a <= ma[raddr_a];
        rdata_b <= mb[raddr_b];
    end
endmodule
`default_nettype wire
