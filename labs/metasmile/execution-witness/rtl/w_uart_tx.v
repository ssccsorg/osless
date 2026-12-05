`default_nettype none
// 8N1 transmitter. DIV is clocks per bit; sample-offset errors below 2% are safe.
module w_uart_tx #(
    parameter integer DIV = 417
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] data,
    input  wire       send,
    output reg        busy,
    output reg        txd
);
    reg [15:0] tick;
    reg [3:0]  bit_i;
    reg [9:0]  sh;

    always @(posedge clk) begin
        if (rst) begin
            busy  <= 1'b0;
            txd   <= 1'b1;
            tick  <= 16'd0;
            bit_i <= 4'd0;
            sh    <= 10'h3FF;
        end else if (!busy) begin
            txd <= 1'b1;
            if (send) begin
                sh    <= {1'b1, data, 1'b0};
                busy  <= 1'b1;
                bit_i <= 4'd0;
                tick  <= 16'd0;
                txd   <= 1'b0;
            end
        end else if (tick == DIV[15:0] - 16'd1) begin
            tick <= 16'd0;
            if (bit_i == 4'd9) begin
                busy <= 1'b0;
                txd  <= 1'b1;
            end else begin
                bit_i <= bit_i + 4'd1;
                txd   <= sh[bit_i + 4'd1];
            end
        end else begin
            tick <= tick + 16'd1;
        end
    end
endmodule
`default_nettype wire
