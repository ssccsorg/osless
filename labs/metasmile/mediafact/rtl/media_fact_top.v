// media_fact_top.v -- fixture image on the ST7735S, hashed from the exact
// pixel stream the LCD receives. The die compares the computed content hash,
// content_id, and coordinates with the ROM image and reports raw values on UART.
`default_nettype none
module media_fact_top #(
    parameter integer FLIP_ENABLE = 0,
    parameter integer ORIGIN_SEL = 0,
    parameter         EXPECTED_FILE = "build/expected.hex"
)(
    input  wire clk,
    output wire uart_tx,
    output wire led_g,
    output wire lcd_rst_n,
    output wire lcd_cs_n,
    output wire lcd_dc,
    output wire lcd_sck,
    output wire lcd_mosi
);
    reg [15:0] por = 16'd0;
    always @(posedge clk) if (!por[15]) por <= por + 16'd1;
    wire rst = ~por[15];

    reg [25:0] beat = 26'd0;
    always @(posedge clk) beat <= beat + 26'd1;

    // Fixture and framebuffer
    wire        fix_we;
    wire [13:0] fix_waddr;
    wire [15:0] fix_wdata;
    wire        fix_done;

    fixture_loader #(
        .FLIP_ENABLE(FLIP_ENABLE),
        .FLIP_X(80),
        .FLIP_Y(40)
    ) u_fixture (
        .clk(clk), .rst(rst),
        .we(fix_we), .waddr(fix_waddr), .wdata(fix_wdata), .done(fix_done)
    );

    wire [13:0] fb_raddr;
    wire [15:0] fb_rdata;

    framebuf u_fb (
        .wclk(clk),
        .we(fix_we),
        .waddr(fix_waddr),
        .wdata(fix_wdata),
        .rclk(clk),
        .raddr(fb_raddr),
        .rdata(fb_rdata)
    );

    // LCD driver and pixel tap
    wire        lcd_tap_valid;
    wire [15:0] lcd_tap_data;
    wire        lcd_busy, lcd_done;

    st7735_fb #(
        .CLK_HZ(25_000_000),
        .SCK_DIV(4),
        .INIT_HEX("rtl/st7735_init.hex")
    ) u_lcd (
        .clk(clk), .rst_n(~rst),
        .lcd_rst_n(lcd_rst_n), .lcd_cs_n(lcd_cs_n), .lcd_dc(lcd_dc),
        .lcd_sck(lcd_sck), .lcd_mosi(lcd_mosi),
        .busy(lcd_busy), .done(lcd_done),
        .tap_valid(lcd_tap_valid), .tap_data(lcd_tap_data),
        .fb_raddr(fb_raddr), .fb_rdata(fb_rdata)
    );

    // Two-byte pixel tap queue feeding the fact engine
    reg [7:0]  b_hi, b_lo;
    reg [1:0]  b_count;
    wire       fact_payload_ready;
    wire       fact_payload_valid = (b_count != 2'd0);
    wire [7:0] fact_payload_data = b_hi;

    always @(posedge clk) begin
        if (rst) begin
            b_hi <= 8'd0; b_lo <= 8'd0; b_count <= 2'd0;
        end else if (lcd_tap_valid) begin
            b_hi <= lcd_tap_data[15:8];
            b_lo <= lcd_tap_data[7:0];
            b_count <= 2'd2;
        end else if (fact_payload_valid && fact_payload_ready) begin
            if (b_count == 2'd2) begin
                b_hi <= b_lo;
                b_count <= 2'd1;
            end else begin
                b_count <= 2'd0;
            end
        end
    end

    // Fact engine start after reset
    reg fact_started;
    reg fact_start;
    always @(posedge clk) begin
        if (rst) begin fact_started <= 1'b0; fact_start <= 1'b0; end
        else begin
            fact_start <= 1'b0;
            if (!fact_started) begin
                fact_started <= 1'b1;
                fact_start <= 1'b1;
            end
        end
    end

    wire         fact_busy, fact_done;
    wire [255:0] result_hash, result_id;
    wire [279:0] result_coords;

    fact_engine #(.ORIGIN_SEL(ORIGIN_SEL)) u_engine (
        .clk(clk), .rst(rst),
        .start(fact_start),
        .payload_len(32'd25600),
        .payload_valid(fact_payload_valid),
        .payload_data(fact_payload_data),
        .payload_ready(fact_payload_ready),
        .busy(fact_busy), .done(fact_done),
        .result_hash(result_hash), .result_id(result_id), .result_coords(result_coords)
    );

    // Expected payload identity ROM: 8 hash words, 8 id words, 20 coords.
    reg [31:0] expected_rom [0:35];
    initial $readmemh(EXPECTED_FILE, expected_rom);
    reg [5:0] cmp_idx;
    wire [31:0] exp_q = expected_rom[cmp_idx];

    reg [1:0] cmp_state;
    reg [255:0] cmp_hash_sh, cmp_id_sh;
    reg [279:0] cmp_coord_sh;
    reg hash_ok, id_ok, coord_ok;
    reg result_valid, hash_match, id_match, coord_match, all_match;

    wire hash_eq  = (cmp_hash_sh[255:224] == exp_q);
    wire id_eq    = (cmp_id_sh[255:224] == exp_q);
    wire coord_eq = (cmp_coord_sh[279:266] == exp_q[13:0]);

    always @(posedge clk) begin
        if (rst) begin
            cmp_state <= 2'd0; cmp_idx <= 6'd0;
            cmp_hash_sh <= 256'd0; cmp_id_sh <= 256'd0; cmp_coord_sh <= 280'd0;
            hash_ok <= 1'b0; id_ok <= 1'b0; coord_ok <= 1'b0;
            result_valid <= 1'b0; hash_match <= 1'b0; id_match <= 1'b0;
            coord_match <= 1'b0; all_match <= 1'b0;
        end else begin
            case (cmp_state)
            2'd0: begin
                if (fact_done) begin
                    cmp_hash_sh <= result_hash;
                    cmp_id_sh <= result_id;
                    cmp_coord_sh <= result_coords;
                    cmp_idx <= 6'd0;
                    hash_ok <= 1'b1;
                    id_ok <= 1'b1;
                    coord_ok <= 1'b1;
                    cmp_state <= 2'd1;
                end
            end
            2'd1: begin
                if (cmp_idx < 6'd8) begin
                    if (!hash_eq) hash_ok <= 1'b0;
                    cmp_hash_sh <= {cmp_hash_sh[223:0], 32'd0};
                end else if (cmp_idx < 6'd16) begin
                    if (!id_eq) id_ok <= 1'b0;
                    cmp_id_sh <= {cmp_id_sh[223:0], 32'd0};
                end else begin
                    if (!coord_eq) coord_ok <= 1'b0;
                    cmp_coord_sh <= {cmp_coord_sh[265:0], 14'd0};
                end
                if (cmp_idx == 6'd35) begin
                    result_valid <= 1'b1;
                    hash_match <= hash_ok;
                    id_match <= id_ok;
                    coord_match <= coord_ok && coord_eq;
                    all_match <= hash_ok && id_ok && coord_ok && coord_eq;
                    cmp_state <= 2'd0;
                end else begin
                    cmp_idx <= cmp_idx + 6'd1;
                end
            end
            default: cmp_state <= 2'd0;
            endcase
        end
    end

    // Periodic raw report on UART
    reg [23:0] rep_gap;
    reg rep_start;
    wire report_active, report_done;
    always @(posedge clk) begin
        rep_start <= 1'b0;
        if (rst) rep_gap <= 24'd0;
        else if (!result_valid) rep_gap <= 24'd0;
        else if (!report_active) begin
            if (rep_gap == 24'd8_000_000) begin
                rep_start <= 1'b1;
                rep_gap <= 24'd0;
            end else rep_gap <= rep_gap + 24'd1;
        end
    end

    wire [7:0] flags = {1'b0, ORIGIN_SEL[0], FLIP_ENABLE[0], all_match,
                        coord_match, id_match, hash_match, result_valid};

    uart_report u_report (
        .clk(clk), .rst(rst), .start(rep_start), .flags(flags),
        .content_hash(result_hash), .content_id(result_id), .coords(result_coords),
        .active(report_active), .done(report_done), .tx(uart_tx)
    );

    assign led_g = result_valid ? (all_match ? 1'b1 : beat[20]) : beat[24];
endmodule
`default_nettype wire
