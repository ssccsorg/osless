// regio (UART <-> AXI4-Lite register bridge), brought in as source from the Blitz card's project
// (its rtl/regio/, 2026-12-07). Project code here: changes are made in this copy.
// regio_bridge.v — UART → RegIO → AXI4-Lite bridge.
//
// Wires the three layers:
//   Physical:  uart_rx, uart_tx
//   Transport: regio_rtu_rx, regio_rtu_tx (RTU framing + CRC-16)
//   Protocol:  regio_protocol (32-bit-native register I/O)
//
// External interfaces: UART RX/TX pins, AXI4-Lite master port to the
// register file (or any AXI4-Lite slave) under test.

module regio_bridge #(
    parameter CLK_FREQ  = 50_000_000,
    parameter BAUD_RATE = 9600,
    parameter BASE_ADDR = 32'h0000_0000,
    parameter MAX_WORDS = 16'd4096,
    parameter BUF_BYTES = 17408     // each of the two frame buffers: at least 11 + 4 * MAX_WORDS
) (
    input  wire        clk,
    input  wire        rst_n,

    // UART pins
    input  wire        uart_rx,
    output wire        uart_tx,

    // AXI4-Lite Master
    output wire [31:0] m_axi_araddr,
    output wire [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output wire        m_axi_arvalid,
    input  wire        m_axi_arready,

    input  wire [31:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast,
    input  wire        m_axi_rvalid,
    output wire        m_axi_rready,

    output wire [31:0] m_axi_awaddr,
    output wire [7:0]  m_axi_awlen,
    output wire [2:0]  m_axi_awsize,
    output wire [1:0]  m_axi_awburst,
    output wire        m_axi_awvalid,
    input  wire        m_axi_awready,

    output wire [31:0] m_axi_wdata,
    output wire [3:0]  m_axi_wstrb,
    output wire        m_axi_wlast,
    output wire        m_axi_wvalid,
    input  wire        m_axi_wready,

    input  wire [1:0]  m_axi_bresp,
    input  wire        m_axi_bvalid,
    output wire        m_axi_bready
);

    // ---- Physical layer ----
    wire       rx_valid;
    wire [7:0] rx_byte;

    regio_uart_rx #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE)
    ) u_uart_rx (
        .clk      (clk),
        .rst_n    (rst_n),
        .rx       (uart_rx),
        .rx_valid (rx_valid),
        .rx_byte  (rx_byte)
    );

    wire       tx_valid;
    wire [7:0] tx_byte;
    wire       tx_ready;

    regio_uart_tx #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE)
    ) u_uart_tx (
        .clk      (clk),
        .rst_n    (rst_n),
        .tx_valid (tx_valid),
        .tx_byte  (tx_byte),
        .tx       (uart_tx),
        .tx_ready (tx_ready)
    );

    // ---- Transport layer ----
    wire        pkt_valid;
    wire [15:0] pkt_len;
    wire [15:0] pkt_rd_addr;
    wire [7:0]  pkt_rd_data;

    regio_rtu_rx #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (BAUD_RATE),
        .BUF_BYTES (BUF_BYTES)
    ) u_transport_rx (
        .clk         (clk),
        .rst_n       (rst_n),
        .rx_valid    (rx_valid),
        .rx_byte     (rx_byte),
        .pkt_valid   (pkt_valid),
        .pkt_len     (pkt_len),
        .pkt_rd_addr (pkt_rd_addr),
        .pkt_rd_data (pkt_rd_data)
    );

    wire        wr_en;
    wire [15:0] wr_addr;
    wire [7:0]  wr_data;
    wire        tx_start;
    wire [15:0] tx_len;
    wire        tx_busy;

    regio_rtu_tx #(
        .BUF_BYTES (BUF_BYTES)
    ) u_transport_tx (
        .clk           (clk),
        .rst_n         (rst_n),
        .wr_en         (wr_en),
        .wr_addr       (wr_addr),
        .wr_data       (wr_data),
        .tx_start      (tx_start),
        .tx_len        (tx_len),
        .tx_busy       (tx_busy),
        .uart_tx_valid (tx_valid),
        .uart_tx_byte  (tx_byte),
        .uart_tx_ready (tx_ready)
    );

    // ---- Protocol layer ----
    regio_protocol #(
        .BASE_ADDR (BASE_ADDR),
        .MAX_WORDS (MAX_WORDS)
    ) u_protocol (
        .clk           (clk),
        .rst_n         (rst_n),

        .pkt_valid     (pkt_valid),
        .pkt_len       (pkt_len),
        .pkt_rd_addr   (pkt_rd_addr),
        .pkt_rd_data   (pkt_rd_data),

        .tx_wr_en      (wr_en),
        .tx_wr_addr    (wr_addr),
        .tx_wr_data    (wr_data),
        .tx_start      (tx_start),
        .tx_len        (tx_len),
        .tx_busy       (tx_busy),

        .m_axi_araddr  (m_axi_araddr),
        .m_axi_arlen   (m_axi_arlen),
        .m_axi_arsize  (m_axi_arsize),
        .m_axi_arburst (m_axi_arburst),
        .m_axi_arvalid (m_axi_arvalid),
        .m_axi_arready (m_axi_arready),
        .m_axi_rdata   (m_axi_rdata),
        .m_axi_rresp   (m_axi_rresp),
        .m_axi_rlast   (m_axi_rlast),
        .m_axi_rvalid  (m_axi_rvalid),
        .m_axi_rready  (m_axi_rready),
        .m_axi_awaddr  (m_axi_awaddr),
        .m_axi_awlen   (m_axi_awlen),
        .m_axi_awsize  (m_axi_awsize),
        .m_axi_awburst (m_axi_awburst),
        .m_axi_awvalid (m_axi_awvalid),
        .m_axi_awready (m_axi_awready),
        .m_axi_wdata   (m_axi_wdata),
        .m_axi_wstrb   (m_axi_wstrb),
        .m_axi_wlast   (m_axi_wlast),
        .m_axi_wvalid  (m_axi_wvalid),
        .m_axi_wready  (m_axi_wready),
        .m_axi_bresp   (m_axi_bresp),
        .m_axi_bvalid  (m_axi_bvalid),
        .m_axi_bready  (m_axi_bready)
    );

endmodule
