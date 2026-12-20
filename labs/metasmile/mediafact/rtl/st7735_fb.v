// ST7735S 160x80 driver that streams a 16-bit framebuffer to the panel.
`default_nettype none
module st7735_fb #(
    parameter integer CLK_HZ  = 25_000_000,
    parameter integer SCK_DIV = 4,
    parameter         INIT_HEX = "st7735_init.hex"
)(
    input  wire        clk,
    input  wire        rst_n,
    output reg         lcd_rst_n,
    output reg         lcd_cs_n,
    output reg         lcd_dc,
    output reg         lcd_sck,
    output reg         lcd_mosi,
    output reg         busy,
    output reg         done,
    output reg         tap_valid,
    output reg  [15:0] tap_data,
    output reg  [13:0] fb_raddr,
    input  wire [15:0] fb_rdata
);
    localparam integer MS_TICKS  = CLK_HZ / 1000;
    localparam integer T_RST_LOW = 20 * MS_TICKS;
    localparam integer T_RST_REL = 100 * MS_TICKS;

    localparam [1:0] OP_CMD = 2'd0, OP_DAT = 2'd1, OP_DLY = 2'd2, OP_END = 2'd3;

    localparam [3:0] ST_RST_LOW = 4'd0,
                     ST_RST_REL = 4'd1,
                     ST_F0      = 4'd2,
                     ST_F1      = 4'd3,
                     ST_EXEC    = 4'd4,
                     ST_DELAY   = 4'd5,
                     ST_RAMWR   = 4'd6,
                     ST_RAMWR_W = 4'd7,
                     ST_PIX_W   = 4'd8,
                     ST_PIX_LD  = 4'd9,
                     ST_PIX_HI  = 4'd10,
                     ST_PIX_LO  = 4'd11,
                     ST_DONE    = 4'd12;

    reg [3:0]  st;
    reg [23:0] ms_cnt;
    reg [23:0] ms_top;

    reg [15:0] rom [0:127];
    initial $readmemh(INIT_HEX, rom);

    reg [15:0] rom_q;
    reg [6:0]  rom_idx;
    always @(posedge clk) rom_q <= rom[rom_idx];

    reg        snd_req;
    reg [7:0]  snd_data;
    reg        snd_dc;
    wire       snd_taken;
    wire       snd_busy;
    wire       snd_done;

    reg        eng_busy, eng_taken, eng_done;
    reg [3:0]  bit_cnt;
    reg        phase;

    localparam [3:0] DIV_LAST = SCK_DIV - 1;
    reg [3:0] div_cnt;
    always @(posedge clk) begin
        if (!rst_n) div_cnt <= 4'd0;
        else        div_cnt <= (div_cnt == DIV_LAST) ? 4'd0 : div_cnt + 4'd1;
    end
    wire tick = (div_cnt == DIV_LAST);

    assign snd_busy  = eng_busy;
    assign snd_taken = eng_taken;
    assign snd_done  = eng_done;

    always @(posedge clk) begin
        if (!rst_n) begin
            eng_busy  <= 1'b0;
            eng_taken <= 1'b0;
            eng_done  <= 1'b0;
            bit_cnt   <= 4'd0;
            phase     <= 1'b0;
            lcd_cs_n  <= 1'b1;
            lcd_dc    <= 1'b0;
            lcd_sck   <= 1'b1;
            lcd_mosi  <= 1'b0;
        end else begin
            eng_taken <= 1'b0;
            eng_done  <= 1'b0;
            if (tick) begin
                if (!eng_busy) begin
                    lcd_sck  <= 1'b1;
                    lcd_mosi <= 1'b0;
                    if (snd_req) begin
                        eng_busy  <= 1'b1;
                        eng_taken <= 1'b1;
                        bit_cnt   <= 4'd7;
                        phase     <= 1'b0;
                        lcd_cs_n  <= 1'b0;
                        lcd_dc    <= snd_dc;
                        lcd_mosi  <= snd_data[7];
                        lcd_sck   <= 1'b0;
                    end
                end else begin
                    if (!phase) begin
                        lcd_sck <= 1'b1;
                        phase   <= 1'b1;
                    end else begin
                        if (bit_cnt == 4'd0) begin
                            eng_busy <= 1'b0;
                            eng_done <= 1'b1;
                            lcd_cs_n <= 1'b1;
                        end else begin
                            bit_cnt  <= bit_cnt - 4'd1;
                            lcd_mosi <= snd_data[bit_cnt-1];
                            lcd_sck  <= 1'b0;
                            phase    <= 1'b0;
                        end
                    end
                end
            end
        end
    end

    reg [15:0] cur_pixel;
    reg [13:0] pix_addr;
    reg [7:0]  x;
    reg [6:0]  y;

    always @(posedge clk) begin
        if (!rst_n) begin
            st        <= ST_RST_LOW;
            lcd_rst_n <= 1'b0;
            snd_req   <= 1'b0;
            snd_data  <= 8'h00;
            snd_dc    <= 1'b0;
            rom_idx   <= 7'd0;
            ms_cnt    <= 24'd0;
            ms_top    <= 24'd0;
            cur_pixel <= 16'd0;
            pix_addr  <= 14'd0;
            fb_raddr  <= 14'd0;
            x         <= 8'd0;
            y         <= 7'd0;
            busy      <= 1'b1;
            done      <= 1'b0;
            tap_valid <= 1'b0;
            tap_data  <= 16'd0;
        end else begin
            done <= 1'b0;
            tap_valid <= 1'b0;
            if (snd_taken) snd_req <= 1'b0;

            case (st)
            ST_RST_LOW: begin
                lcd_rst_n <= 1'b0;
                if (ms_cnt >= T_RST_LOW - 1) begin
                    ms_cnt <= 24'd0;
                    st     <= ST_RST_REL;
                end else ms_cnt <= ms_cnt + 24'd1;
            end
            ST_RST_REL: begin
                lcd_rst_n <= 1'b1;
                if (ms_cnt >= T_RST_REL - 1) begin
                    ms_cnt  <= 24'd0;
                    rom_idx <= 7'd0;
                    st      <= ST_F0;
                end else ms_cnt <= ms_cnt + 24'd1;
            end
            ST_F0: st <= ST_F1;
            ST_F1: begin
                case (rom_q[15:14])
                    OP_CMD: begin
                        snd_data <= rom_q[7:0];
                        snd_dc   <= 1'b0;
                        snd_req  <= 1'b1;
                        st       <= ST_EXEC;
                    end
                    OP_DAT: begin
                        snd_data <= rom_q[7:0];
                        snd_dc   <= 1'b1;
                        snd_req  <= 1'b1;
                        st       <= ST_EXEC;
                    end
                    OP_DLY: begin
                        ms_cnt <= 24'd0;
                        ms_top <= rom_q[7:0] * MS_TICKS;
                        st     <= ST_DELAY;
                    end
                    default: begin
                        x        <= 8'd0;
                        y        <= 7'd0;
                        pix_addr <= 14'd0;
                        fb_raddr <= 14'd0;
                        st       <= ST_RAMWR;
                    end
                endcase
            end
            ST_EXEC: begin
                if (snd_done) begin
                    rom_idx <= rom_idx + 7'd1;
                    st      <= ST_F0;
                end
            end
            ST_DELAY: begin
                if (ms_cnt >= ms_top - 24'd1) begin
                    ms_cnt  <= 24'd0;
                    rom_idx <= rom_idx + 7'd1;
                    st      <= ST_F0;
                end else ms_cnt <= ms_cnt + 24'd1;
            end
            ST_RAMWR: begin
                if (!snd_busy && !snd_req) begin
                    snd_data <= 8'h2C;
                    snd_dc   <= 1'b0;
                    snd_req  <= 1'b1;
                    st       <= ST_RAMWR_W;
                end
            end
            ST_RAMWR_W: begin
                if (snd_done) begin
                    x        <= 8'd0;
                    y        <= 7'd0;
                    pix_addr <= 14'd0;
                    fb_raddr <= 14'd0;
                    st       <= ST_PIX_W;
                end
            end
            ST_PIX_W: st <= ST_PIX_LD;
            ST_PIX_LD: begin
                cur_pixel <= fb_rdata;
                tap_valid <= 1'b1;
                tap_data  <= fb_rdata;
                snd_data  <= fb_rdata[15:8];
                snd_dc    <= 1'b1;
                snd_req   <= 1'b1;
                st        <= ST_PIX_HI;
            end
            ST_PIX_HI: begin
                if (snd_done) begin
                    snd_data <= cur_pixel[7:0];
                    snd_dc   <= 1'b1;
                    snd_req  <= 1'b1;
                    st       <= ST_PIX_LO;
                end
            end
            ST_PIX_LO: begin
                if (snd_done) begin
                    if (x == 8'd159 && y == 7'd79) begin
                        done <= 1'b1;
                        st   <= ST_RAMWR;
                    end else begin
                        if (x == 8'd159) begin
                            x <= 8'd0;
                            y <= y + 7'd1;
                        end else begin
                            x <= x + 8'd1;
                        end
                        pix_addr <= pix_addr + 14'd1;
                        fb_raddr <= pix_addr + 14'd1;
                        st       <= ST_PIX_W;
                    end
                end
            end
            ST_DONE: busy <= 1'b0;
            default: st <= ST_RST_LOW;
            endcase
        end
    end
endmodule
`default_nettype wire
