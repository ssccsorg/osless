// 16384 x 16 dual-clock framebuffer: camera writes on PCLK, LCD reads on 25 MHz.
`default_nettype none
module framebuf (
    input  wire        wclk,
    input  wire        we,
    input  wire [13:0] waddr,
    input  wire [15:0] wdata,
    input  wire        rclk,
    input  wire [13:0] raddr,
    output reg  [15:0] rdata
);
    reg [15:0] mem [0:16383];

    always @(posedge wclk) begin
        if (we) mem[waddr] <= wdata;
    end

    always @(posedge rclk) begin
        rdata <= mem[raddr];
    end
endmodule
`default_nettype wire
