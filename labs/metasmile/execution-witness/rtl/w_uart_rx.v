`default_nettype none
// 8N1 receiver, 2FF input synchroniser, mid-bit sampling.
module w_uart_rx #(
    parameter integer DIV = 417
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       rxd,
    output reg  [7:0] data,
    output reg        valid,
    output reg        frame_err
);
    localparam integer HALF = (DIV > 2) ? (DIV / 2) : 1;

    reg s0, s1, s2;
    always @(posedge clk) begin
        s0 <= rxd;
        s1 <= s0;
        s2 <= s1;
    end
    wire line = s2;
    wire fall = ~s1 & s2;

    localparam [1:0] S_IDLE = 2'd0, S_START = 2'd1, S_DATA = 2'd2, S_STOP = 2'd3;
    reg [1:0]  state;
    reg [15:0] tick;
    reg [2:0]  bit_i;
    reg [7:0]  sh;

    always @(posedge clk) begin
        if (rst) begin
            state     <= S_IDLE;
            tick      <= 16'd0;
            bit_i     <= 3'd0;
            sh        <= 8'd0;
            data      <= 8'd0;
            valid     <= 1'b0;
            frame_err <= 1'b0;
        end else begin
            valid     <= 1'b0;
            frame_err <= 1'b0;
            case (state)
            S_IDLE: begin
                if (fall) begin
                    state <= S_START;
                    tick  <= 16'd0;
                end
            end
            S_START: begin
                if (tick == HALF[15:0] - 16'd1) begin
                    tick <= 16'd0;
                    if (line) state <= S_IDLE;
                    else begin
                        state <= S_DATA;
                        bit_i <= 3'd0;
                    end
                end else begin
                    tick <= tick + 16'd1;
                end
            end
            S_DATA: begin
                if (tick == DIV[15:0] - 16'd1) begin
                    tick <= 16'd0;
                    sh   <= {line, sh[7:1]};
                    if (bit_i == 3'd7) state <= S_STOP;
                    else bit_i <= bit_i + 3'd1;
                end else begin
                    tick <= tick + 16'd1;
                end
            end
            S_STOP: begin
                if (tick == DIV[15:0] - 16'd1) begin
                    tick  <= 16'd0;
                    state <= S_IDLE;
                    if (line) begin
                        data  <= sh;
                        valid <= 1'b1;
                    end else begin
                        frame_err <= 1'b1;
                    end
                end else begin
                    tick <= tick + 16'd1;
                end
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
