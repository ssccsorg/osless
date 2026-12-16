// Top for the iCESugar-Pro (ECP5 LFE5U-25F-6BG256C).
// 25 MHz clock, internal power-on reset, UART link, key and counter in the
// board SPI flash (W25Q256JV, journal region at 4 MiB), and the ECP5
// ring oscillator bank for the seed source.
module shrincs_icesugar_pro #(
    parameter CLK_HZ = 25000000,
    parameter BAUD   = 115200,
    parameter CORES  = 1,
    parameter TEST   = 0,
    parameter [63:0] BUILD_HASH = 64'hecb5b47da8e49366
) (
    input  wire clk,
    input  wire uart_rxd,
    output wire uart_txd,
    output wire led,
    input  wire flash_miso,
    output wire flash_cs_n,
    output wire flash_mosi,
    output wire flash_io2,
    output wire flash_io3
);
    // Reset: held for 2**16 clocks after configuration.
    reg [15:0] por = 16'd0;
    wire       rst_por = !por[15];
    always @(posedge clk) if (!por[15]) por <= por + 16'd1;

    // Driven directly: the DCCA buffer used earlier left the board unresponsive.
    wire rst = rst_por;

    reg [24:0] beat = 25'd0;
    always @(posedge clk) beat <= beat + 25'd1;

    wire        nv_req, nv_we, nv_ack, nv_fail, busy, nv_bad;
    wire [16:0] nv_addr;
    wire [7:0]  nv_wdata, nv_rdata;
    wire [1:0]  state;
    wire        osc_en, osc_bit;

    signer_card #(
        .CLK_HZ(CLK_HZ), .BAUD(BAUD), .CORES(CORES), .TEST(TEST),
        .BUILD_HASH(BUILD_HASH), .DIRTY(0), .SUBSTRATE(8'd0), .FRAM_BYTES(0)
    ) u_signer (
        .clk(clk), .rst(rst), .uart_rxd(uart_rxd), .uart_txd(uart_txd),
        .state_o(state), .busy_o(busy),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata),
        .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail), .nv_bad(nv_bad),
        .osc_en(osc_en), .osc_bit(osc_bit)
    );

    flash_store u_nv (
        .clk(clk), .rst(rst), .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr),
        .nv_wdata(nv_wdata), .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail),
        .flash_miso(flash_miso), .flash_cs_n(flash_cs_n), .flash_mosi(flash_mosi)
    );

    // /WP and /HOLD are kept high for standard SPI mode.
    assign flash_io2 = 1'b1;
    assign flash_io3 = 1'b1;

    ro_bank u_osc (.clk(clk), .en(osc_en), .bit_o(osc_bit));

    assign led = beat[23];              // heartbeat, about 1.5 Hz at 25 MHz
    wire unused = &{1'b0, state, busy, nv_bad};
endmodule
