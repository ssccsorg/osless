// camera_view_top.v -- OV2640 live view on the ST7735S 160x80 panel.
// SCCB configures the sensor at 24 MHz XCLK; DVP capture writes the 160x80
// RGB565 frame into the dual-clock framebuffer and the LCD driver streams it.
`default_nettype none
module camera_view_top (
    input  wire       clk,
    output wire       uart_tx,
    output wire       led_g,
    output wire       xmclk,
    inout  wire       sda,
    inout  wire       scl,
    input  wire       pclk,
    input  wire       vsync,
    input  wire       href,
    input  wire [7:0] cam_d,
    output wire       lcd_rst_n,
    output wire       lcd_cs_n,
    output wire       lcd_dc,
    output wire       lcd_sck,
    output wire       lcd_mosi
);
    reg [15:0] por = 16'd0;
    always @(posedge clk) if (!por[15]) por <= por + 16'd1;
    wire rst_n = por[15];

    reg [25:0] beat = 26'd0;
    always @(posedge clk) beat <= beat + 26'd1;
    assign led_g = beat[24];

    wire clk24;
    wire pll_locked;
    pll u_pll (.clkin(clk), .clkout0(clk24), .locked(pll_locked));
    assign xmclk = clk24;

    wire sda_low, scl_low, sda_in, scl_in;
    assign sda = sda_low ? 1'b0 : 1'bz;
    assign scl = scl_low ? 1'b0 : 1'bz;
    assign sda_in = sda;
    assign scl_in = scl;

    reg cfg_started = 1'b0;
    reg cfg_start = 1'b0;
    always @(posedge clk) begin
        cfg_start <= 1'b0;
        if (rst_n && pll_locked && !cfg_started) begin
            cfg_started <= 1'b1;
            cfg_start <= 1'b1;
        end
    end

    wire        sccb_start, sccb_is_read;
    wire [15:0] sccb_reg;
    wire [7:0]  sccb_wdata;
    wire        sccb_done, sccb_ack_err;
    wire [7:0]  sccb_rdata;
    wire        sda_idle, scl_idle;

    sccb_master #(
        .CLK_HZ(25_000_000),
        .BIT_HZ(50_000),
        .ADDR8(1)
    ) u_sccb (
        .clk(clk), .rst_n(rst_n),
        .start(sccb_start), .is_read(sccb_is_read),
        .reg_addr(sccb_reg), .wr_data(sccb_wdata),
        .slave_addr(8'h60), .probe_only(1'b0), .read_stop_start(1'b1),
        .busy(), .done(sccb_done), .rd_data(sccb_rdata), .ack_err(sccb_ack_err),
        .ack_ok_cnt(), .ack_chk_cnt(), .ack_fail_cnt(),
        .sda_idle(sda_idle), .scl_idle(scl_idle),
        .cam_drive_cnt(), .scl_mismatch_cnt(),
        .sda_pin_ok(), .scl_pin_ok(),
        .scl_low(scl_low), .sda_low(sda_low), .sda_in(sda_in), .scl_in(scl_in)
    );

    wire cfg_busy, cfg_done, cfg_fail;
    wire [7:0] cfg_nack_cnt;
    wire [15:0] cfg_wr_cnt;
    ov2640_cfg #(.CLK_HZ(25_000_000), .POWERUP_MS(200)) u_cfg (
        .clk(clk), .rst_n(rst_n), .start(cfg_start),
        .busy(cfg_busy), .done(cfg_done), .fail(cfg_fail),
        .sccb_start(sccb_start), .sccb_is_read(sccb_is_read),
        .sccb_reg(sccb_reg), .sccb_wdata(sccb_wdata),
        .sccb_done(sccb_done), .sccb_ack_err(sccb_ack_err), .sccb_rdata(sccb_rdata),
        .rd0(), .rd1(), .rd2(), .rd3(), .rd4(), .rd5(), .rd6(), .rd7(),
        .rd8(), .rd9(), .rd10(), .rd11(),
        .nack_cnt(cfg_nack_cnt), .wr_cnt(cfg_wr_cnt), .rd_ok_cnt()
    );

    wire        fb_we;
    wire [13:0] fb_waddr;
    wire [15:0] fb_wdata;
    wire        frame_tog;
    wire [8:0]  line_y_dbg;
    wire [9:0]  pix_x_dbg;

    cam_capture u_cap (
        .pclk(pclk), .rst_n(rst_n), .vsync(vsync), .href(href), .d(cam_d),
        .we(fb_we), .waddr(fb_waddr), .wdata(fb_wdata),
        .frame_tog(frame_tog), .line_y_dbg(line_y_dbg), .pix_x_dbg(pix_x_dbg)
    );

    wire [13:0] fb_raddr;
    wire [15:0] fb_rdata;

    framebuf u_fb (
        .wclk(pclk), .we(fb_we), .waddr(fb_waddr), .wdata(fb_wdata),
        .rclk(clk), .raddr(fb_raddr), .rdata(fb_rdata)
    );

    wire lcd_busy, lcd_done;
    st7735_fb #(
        .CLK_HZ(25_000_000),
        .SCK_DIV(4),
        .INIT_HEX("rtl/st7735_init.hex")
    ) u_lcd (
        .clk(clk), .rst_n(rst_n),
        .lcd_rst_n(lcd_rst_n), .lcd_cs_n(lcd_cs_n), .lcd_dc(lcd_dc),
        .lcd_sck(lcd_sck), .lcd_mosi(lcd_mosi),
        .busy(lcd_busy), .done(lcd_done), .tap_valid(), .tap_data(),
        .fb_raddr(fb_raddr), .fb_rdata(fb_rdata)
    );

    reg lcd_done_seen = 1'b0;
    always @(posedge clk) if (lcd_done) lcd_done_seen <= 1'b1;

    reg [15:0] pclk_cnt = 16'd0;
    always @(posedge pclk) pclk_cnt <= pclk_cnt + 16'd1;

    reg vs_q = 1'b0, href_q = 1'b0;
    reg vs_seen = 1'b0, href_seen = 1'b0;
    reg pclk_q = 1'b0, pclk_seen = 1'b0;
    always @(posedge clk) begin
        vs_q <= vsync;
        href_q <= href;
        pclk_q <= pclk_cnt[15];
        if (vsync && !vs_q) vs_seen <= 1'b1;
        if (href && !href_q) href_seen <= 1'b1;
        if (pclk_cnt[15] != pclk_q) pclk_seen <= 1'b1;
    end

    reg [15:0] hb = 16'd0;
    always @(posedge clk) hb <= hb + 16'd1;

    wire [7:0] flags = {cfg_done, cfg_fail, cfg_busy, pll_locked,
                        frame_tog, vs_seen, href_seen, pclk_seen};
    wire [7:0] top_bits = {4'b0, lcd_done_seen, lcd_busy, line_y_dbg[8], pix_x_dbg[8]};
    wire [63:0] payload = {
        hb[15:8],
        top_bits,
        pix_x_dbg[7:0],
        line_y_dbg[7:0],
        cfg_wr_cnt[15:8],
        cfg_wr_cnt[7:0],
        cfg_nack_cnt,
        flags
    };

    uart_frame u_uart (
        .clk(clk),
        .payload(payload),
        .tx(uart_tx)
    );
endmodule
`default_nettype wire
