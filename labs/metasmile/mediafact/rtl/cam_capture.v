// OV2640 DVP capture: decimates 320x240 RGB565 (BE) to 160x80 in the PCLK domain.
`default_nettype none
module cam_capture (
    input  wire        pclk,
    input  wire        rst_n,
    input  wire        vsync,
    input  wire        href,
    input  wire [7:0]  d,
    output wire        we,
    output wire [13:0] waddr,
    output wire [15:0] wdata,
    output reg         frame_tog,
    output reg  [8:0]  line_y_dbg,
    output reg  [9:0]  pix_x_dbg
);
    reg [7:0] d_r;
    reg       vs_r, href_r, vs_d, href_d;
    always @(posedge pclk) begin
        d_r    <= d;
        vs_r   <= vsync;
        href_r <= href;
        vs_d   <= vs_r;
        href_d <= href_r;
    end
    wire vs_rise   = vs_r & ~vs_d;
    wire href_rise = href_r & ~href_d;
    wire href_fall = ~href_r & href_d;

    reg [8:0]  line_y;
    reg [1:0]  mod3;
    reg [9:0]  pix_x;
    reg        byte_par;
    reg [7:0]  hi_byte;
    reg [13:0] wr_addr;

    wire store_now = href_r && byte_par && !pix_x[0] && (line_y < 9'd240) && (mod3 == 2'd0);
    assign we    = store_now;
    assign waddr = wr_addr;
    assign wdata = {hi_byte, d_r};

    always @(posedge pclk or negedge rst_n) begin
        if (!rst_n) begin
            line_y <= 9'd0; mod3 <= 2'd0; pix_x <= 10'd0;
            byte_par <= 1'b0; hi_byte <= 8'd0; wr_addr <= 14'd0;
            frame_tog <= 1'b0; line_y_dbg <= 9'd0; pix_x_dbg <= 10'd0;
        end else begin
            if (vs_rise) begin
                line_y <= 9'd0; mod3 <= 2'd0; pix_x <= 10'd0;
                byte_par <= 1'b0; wr_addr <= 14'd0;
                frame_tog <= ~frame_tog;
            end else begin
                if (href_rise) begin
                    pix_x <= 10'd0;
                    byte_par <= 1'b0;
                end
                if (href_r) begin
                    if (!byte_par) begin
                        hi_byte <= d_r;
                        byte_par <= 1'b1;
                    end else begin
                        byte_par <= 1'b0;
                        if (pix_x < 10'd400) pix_x <= pix_x + 10'd1;
                        if (store_now && wr_addr != 14'h3FFF) wr_addr <= wr_addr + 14'd1;
                    end
                end
                if (href_fall) begin
                    if (line_y < 9'd511) line_y <= line_y + 9'd1;
                    if (mod3 == 2'd2) mod3 <= 2'd0; else mod3 <= mod3 + 2'd1;
                end
            end
            line_y_dbg <= line_y;
            pix_x_dbg  <= pix_x;
        end
    end
endmodule
`default_nettype wire
