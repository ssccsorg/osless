// fixture_loader.v -- build the deterministic 160x80 RGB565 fixture into the
// framebuffer one word per clock. The host reference mirrors this palette,
// border, and optional one-pixel flip.
`default_nettype none
module fixture_loader #(
    parameter integer FLIP_ENABLE = 0,
    parameter [7:0] FLIP_X = 8'd80,
    parameter [6:0] FLIP_Y = 7'd40
)(
    input  wire        clk,
    input  wire        rst,
    output wire        we,
    output wire [13:0] waddr,
    output wire [15:0] wdata,
    output reg         done
);
    reg        active;
    reg [7:0]  x;
    reg [6:0]  y;
    reg [2:0]  bar_idx;
    reg [4:0]  bar_pos;
    reg [13:0] addr;

    function [15:0] palette;
        input [2:0] i;
        begin
            case (i)
                3'd0: palette = 16'hFFFF;
                3'd1: palette = 16'hFFE0;
                3'd2: palette = 16'h07FF;
                3'd3: palette = 16'h07E0;
                3'd4: palette = 16'hF81F;
                3'd5: palette = 16'hF800;
                3'd6: palette = 16'h001F;
                default: palette = 16'h0000;
            endcase
        end
    endfunction

    wire border = (x == 8'd0) || (x == 8'd159) || (y == 7'd0) || (y == 7'd79);
    wire flipped = (FLIP_ENABLE != 0) && (x == FLIP_X) && (y == FLIP_Y);
    wire [15:0] base_colour = border ? 16'hFFFF : palette(bar_idx);
    wire [15:0] colour = flipped ? (base_colour ^ 16'h0001) : base_colour;

    assign we    = active;
    assign waddr = addr;
    assign wdata = colour;

    always @(posedge clk) begin
        if (rst) begin
            active <= 1'b1;
            x <= 8'd0; y <= 7'd0;
            bar_idx <= 3'd0; bar_pos <= 5'd0;
            addr <= 14'd0; done <= 1'b0;
        end else if (active) begin
            addr <= addr + 14'd1;
            if (x == 8'd159) begin
                x <= 8'd0;
                bar_idx <= 3'd0;
                bar_pos <= 5'd0;
                if (y == 7'd79) begin
                    active <= 1'b0;
                    done <= 1'b1;
                end else begin
                    y <= y + 7'd1;
                end
            end else begin
                x <= x + 8'd1;
                if (bar_pos == 5'd19) begin
                    bar_pos <= 5'd0;
                    bar_idx <= bar_idx + 3'd1;
                end else begin
                    bar_pos <= bar_pos + 5'd1;
                end
            end
        end
    end
endmodule
`default_nettype wire
