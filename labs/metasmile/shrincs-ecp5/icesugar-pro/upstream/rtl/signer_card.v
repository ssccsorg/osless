// signer_card.v -- the signer as a card's image: a UART, a register
// bridge behind it (regio), and on the register plane the card's common
// page, the signer's page and the record window, through which the
// application's request and response records go.
//
//   0x0000  the card's common page     card_page.v
//   0x0100  the signer's page          signer_page.v (docs/regmap.md)
//   0x1000  the record window          rec_window.v
//
// Anything else is answered with a decode error. The addresses are the
// Blitz card's plan: its common page first, an application's registers
// after it, records at 0x1000.
//
// The application (signer_app.v) knows nothing of the UART: over another
// transport its two streams would be carried some other way and this
// file would be another.
module signer_card #(
    parameter CLK_HZ       = 100000000,
    parameter BAUD         = 115200,
    parameter XMSS_HEIGHT  = 9,
    parameter FORS_HEIGHT  = 13,
    parameter CORES        = 1,
    parameter TEST         = 0,
    parameter [63:0] BUILD_HASH = 64'd0,
    parameter DIRTY        = 0,
    parameter [7:0] SUBSTRATE = 8'd0,
    parameter FRAM_BYTES   = 0,
    parameter RSP_AW       = 11         // the window keeps a response of up to 2**RSP_AW words: 8 KB
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        uart_rxd,
    output wire        uart_txd,
    output wire [1:0]  state_o,
    output wire        busy_o,
    output wire        nv_req,
    output wire        nv_we,
    output wire [16:0] nv_addr,
    output wire [7:0]  nv_wdata,
    input  wire        nv_ack,
    input  wire [7:0]  nv_rdata,
    input  wire        nv_fail,
    output wire        nv_bad,          // the store says its memory failed: for whoever shows it
    output wire        osc_en,          // the oscillators the seed is made from: outside, the FPGA's own
    input  wire        osc_bit
);
    localparam integer QUEUE_AW  = 7;                    // the request queue: 128 words, twelve requests
    localparam integer REQ_WORDS = 10;
    localparam integer IN_QUEUE  = (1 << QUEUE_AW) / REQ_WORDS;
    wire rst_n = !rst;

    // ---- the bridge -------------------------------------------------------------------
    wire [31:0] b_awaddr, b_wdata, b_araddr, b_rdata;
    wire [3:0]  b_wstrb;
    wire [1:0]  b_bresp, b_rresp;
    wire        b_awvalid, b_awready, b_wvalid, b_wready, b_bvalid, b_bready;
    wire        b_arvalid, b_arready, b_rvalid, b_rready;
    wire [7:0]  b_awlen, b_arlen;
    wire [2:0]  b_awsize, b_arsize;
    wire [1:0]  b_awburst, b_arburst;
    wire        b_wlast;

    // A frame carries at most 128 words: what the host library sends and asks for. The
    // bridge's two frame buffers are then a block RAM each (they were four each at 512).
    regio_bridge #(.CLK_FREQ(CLK_HZ), .BAUD_RATE(BAUD), .MAX_WORDS(16'd128), .BUF_BYTES(576)) u_bridge (
        .clk(clk), .rst_n(rst_n), .uart_rx(uart_rxd), .uart_tx(uart_txd),
        .m_axi_araddr(b_araddr), .m_axi_arlen(b_arlen), .m_axi_arsize(b_arsize), .m_axi_arburst(b_arburst),
        .m_axi_arvalid(b_arvalid), .m_axi_arready(b_arready),
        .m_axi_rdata(b_rdata), .m_axi_rresp(b_rresp), .m_axi_rlast(1'b1), .m_axi_rvalid(b_rvalid),
        .m_axi_rready(b_rready),
        .m_axi_awaddr(b_awaddr), .m_axi_awlen(b_awlen), .m_axi_awsize(b_awsize), .m_axi_awburst(b_awburst),
        .m_axi_awvalid(b_awvalid), .m_axi_awready(b_awready),
        .m_axi_wdata(b_wdata), .m_axi_wstrb(b_wstrb), .m_axi_wlast(b_wlast), .m_axi_wvalid(b_wvalid),
        .m_axi_wready(b_wready),
        .m_axi_bresp(b_bresp), .m_axi_bvalid(b_bvalid), .m_axi_bready(b_bready));

    // The plane is 64 KB. An address above it is sent to where nothing is.
    wire [15:0] aw16 = (b_awaddr[31:16] != 16'd0) ? 16'hfffc : b_awaddr[15:0];
    wire [15:0] ar16 = (b_araddr[31:16] != 16'd0) ? 16'hfffc : b_araddr[15:0];

    // ---- the plane: three pages ----------------------------------------------------
    wire [15:0] p_awaddr, p_araddr;
    wire [31:0] p_wdata;
    wire [3:0]  p_wstrb;
    wire [2:0]  p_awvalid, p_awready, p_wvalid, p_wready, p_bvalid, p_arvalid, p_arready, p_rvalid;
    wire [5:0]  p_bresp, p_rresp;
    wire [95:0] p_rdata;
    wire        p_bready, p_rready;

    axil_decoder #(.N(3), .AW(16), .LO({16'h1000, 16'h0100, 16'h0000}), .HI({16'h1fff, 16'h01ff, 16'h00ff})) u_plane (
        .clk(clk), .rst_n(rst_n),
        .s_axi_awaddr(aw16), .s_axi_awvalid(b_awvalid), .s_axi_awready(b_awready),
        .s_axi_wdata(b_wdata), .s_axi_wstrb(b_wstrb), .s_axi_wvalid(b_wvalid), .s_axi_wready(b_wready),
        .s_axi_bresp(b_bresp), .s_axi_bvalid(b_bvalid), .s_axi_bready(b_bready),
        .s_axi_araddr(ar16), .s_axi_arvalid(b_arvalid), .s_axi_arready(b_arready),
        .s_axi_rdata(b_rdata), .s_axi_rresp(b_rresp), .s_axi_rvalid(b_rvalid), .s_axi_rready(b_rready),
        .m_awaddr(p_awaddr), .m_awvalid(p_awvalid), .m_awready(p_awready),
        .m_wdata(p_wdata), .m_wstrb(p_wstrb), .m_wvalid(p_wvalid), .m_wready(p_wready),
        .m_bresp(p_bresp), .m_bvalid(p_bvalid), .m_bready(p_bready),
        .m_araddr(p_araddr), .m_arvalid(p_arvalid), .m_arready(p_arready),
        .m_rdata(p_rdata), .m_rresp(p_rresp), .m_rvalid(p_rvalid), .m_rready(p_rready));

    card_page #(.BUILD_HASH(BUILD_HASH), .DIRTY(DIRTY), .SUBSTRATE(SUBSTRATE), .FRAM_BYTES(FRAM_BYTES),
                .MAX_INFLIGHT(IN_QUEUE)) u_card (
        .clk(clk), .rst(rst),
        .s_axil_awaddr(p_awaddr[7:0]), .s_axil_awvalid(p_awvalid[0]), .s_axil_awready(p_awready[0]),
        .s_axil_wdata(p_wdata), .s_axil_wstrb(p_wstrb), .s_axil_wvalid(p_wvalid[0]), .s_axil_wready(p_wready[0]),
        .s_axil_bresp(p_bresp[1:0]), .s_axil_bvalid(p_bvalid[0]), .s_axil_bready(p_bready),
        .s_axil_araddr(p_araddr[7:0]), .s_axil_arvalid(p_arvalid[0]), .s_axil_arready(p_arready[0]),
        .s_axil_rdata(p_rdata[31:0]), .s_axil_rresp(p_rresp[1:0]), .s_axil_rvalid(p_rvalid[0]),
        .s_axil_rready(p_rready), .fram_fault(nv_bad));

    // ---- the application, and its records through the window -----------------
    wire       rq_tvalid, rq_tready, rq_tlast, rs_tvalid, rs_tready, rs_tlast;
    wire [7:0] rq_tdata, rs_tdata;

    signer_app #(.CLK_HZ(CLK_HZ), .XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT), .CORES(CORES),
                 .TEST(TEST)) u_app (
        .clk(clk), .rst(rst),
        .s_axil_awaddr(p_awaddr[7:0]), .s_axil_awvalid(p_awvalid[1]), .s_axil_awready(p_awready[1]),
        .s_axil_wdata(p_wdata), .s_axil_wstrb(p_wstrb), .s_axil_wvalid(p_wvalid[1]), .s_axil_wready(p_wready[1]),
        .s_axil_bresp(p_bresp[3:2]), .s_axil_bvalid(p_bvalid[1]), .s_axil_bready(p_bready),
        .s_axil_araddr(p_araddr[7:0]), .s_axil_arvalid(p_arvalid[1]), .s_axil_arready(p_arready[1]),
        .s_axil_rdata(p_rdata[63:32]), .s_axil_rresp(p_rresp[3:2]), .s_axil_rvalid(p_rvalid[1]),
        .s_axil_rready(p_rready),
        .s_axis_tvalid(rq_tvalid), .s_axis_tready(rq_tready), .s_axis_tdata(rq_tdata), .s_axis_tlast(rq_tlast),
        .m_axis_tvalid(rs_tvalid), .m_axis_tready(rs_tready), .m_axis_tdata(rs_tdata), .m_axis_tlast(rs_tlast),
        .state_o(state_o), .busy_o(busy_o), .mem_bad_o(nv_bad), .osc_en(osc_en), .osc_bit(osc_bit),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_ack(nv_ack),
        .nv_rdata(nv_rdata), .nv_fail(nv_fail));

    rec_window #(.REQ_WORDS(REQ_WORDS), .QUEUE_AW(QUEUE_AW), .RSP_AW(RSP_AW)) u_window (
        .clk(clk), .rst(rst),
        .s_axil_awaddr(p_awaddr[11:0]), .s_axil_awvalid(p_awvalid[2]), .s_axil_awready(p_awready[2]),
        .s_axil_wdata(p_wdata), .s_axil_wstrb(p_wstrb), .s_axil_wvalid(p_wvalid[2]), .s_axil_wready(p_wready[2]),
        .s_axil_bresp(p_bresp[5:4]), .s_axil_bvalid(p_bvalid[2]), .s_axil_bready(p_bready),
        .s_axil_araddr(p_araddr[11:0]), .s_axil_arvalid(p_arvalid[2]), .s_axil_arready(p_arready[2]),
        .s_axil_rdata(p_rdata[95:64]), .s_axil_rresp(p_rresp[5:4]), .s_axil_rvalid(p_rvalid[2]),
        .s_axil_rready(p_rready),
        .m_axis_tvalid(rq_tvalid), .m_axis_tready(rq_tready), .m_axis_tdata(rq_tdata), .m_axis_tlast(rq_tlast),
        .s_axis_tvalid(rs_tvalid), .s_axis_tready(rs_tready), .s_axis_tdata(rs_tdata), .s_axis_tlast(rs_tlast));

    wire unused = &{1'b0, b_awlen, b_arlen, b_awsize, b_arsize, b_awburst, b_arburst, b_wlast,
                    p_awaddr[15:12], p_araddr[15:12]};
endmodule
