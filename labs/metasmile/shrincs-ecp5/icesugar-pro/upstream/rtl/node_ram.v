// node_ram.v -- a memory of whole tree nodes: one write port, one
// registered read port. Written so that it maps to block RAM: one write
// statement, one read statement, all address and data selection outside.
// Contents are never assumed at power-up; a node is written before it is
// read.
module node_ram #(
    parameter AW = 8,
    parameter DW = 128
) (
    input  wire          clk,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [DW-1:0] wdata,
    input  wire [AW-1:0] raddr,
    output reg  [DW-1:0] q
);
    // (Asked for by name as well: left to itself the tool makes a memory of a
    // few words out of flip-flops, which is what a memory is here to avoid.)
    (* syn_ramstyle = "block_ram" *) reg [DW-1:0] mem [0:(1 << AW) - 1];

    always @(posedge clk) begin
        q <= mem[raddr];
        if (we) mem[waddr] <= wdata;
    end
endmodule
