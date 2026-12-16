// nv_ram.v -- a stand-in for non-volatile memory: 256 bytes of block RAM
// behind the store's memory port. It forgets everything when the FPGA is
// reconfigured, and whatever it holds at power-up is not relied on: the
// store reads it as "no key" unless a key record checks out.
module nv_ram (
    input  wire        clk,
    input  wire        rst,
    input  wire        nv_req,
    input  wire        nv_we,
    input  wire [16:0] nv_addr,
    input  wire [7:0]  nv_wdata,
    output reg         nv_ack,
    output wire [7:0]  nv_rdata,
    output reg         nv_fail
);
    reg  busy;
    wire in_mem = (nv_addr[16:8] == 9'd0);
    wire take   = nv_req && !nv_ack && !busy;

    byte_ram #(.AW(8)) u_mem (
        .clk(clk), .we(take && nv_we && in_mem), .waddr(nv_addr[7:0]), .wdata(nv_wdata),
        .raddr(nv_addr[7:0]), .q(nv_rdata));

    always @(posedge clk) begin
        nv_ack <= 1'b0;
        if (rst) begin
            busy <= 1'b0;
        end else if (take) begin
            busy    <= 1'b1;                     // the memory answers a clock after the address
            nv_ack  <= 1'b1;
            nv_fail <= !in_mem;
        end else begin
            busy <= 1'b0;
        end
    end
endmodule
