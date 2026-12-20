// uart_tx.v -- 8N1 transmitter with a valid/ready byte interface.
`default_nettype none
module uart_tx #(
    parameter integer CLK_HZ = 25_000_000,
    parameter integer BAUD   = 115200
)(
    input  wire       clk,
    input  wire       rst,
    input  wire       valid,
    input  wire [7:0] data,
    output wire       ready,
    output reg        tx
);
    localparam integer DIV = CLK_HZ / BAUD;

    reg        busy;
    reg [15:0] cnt;
    reg [3:0]  bit_idx;
    reg [9:0]  sh;

    assign ready = ~busy;

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0; tx <= 1'b1; cnt <= 16'd0; bit_idx <= 4'd0; sh <= 10'h3FF;
        end else if (!busy) begin
            tx <= 1'b1;
            cnt <= 16'd0;
            if (valid) begin
                busy <= 1'b1;
                bit_idx <= 4'd0;
                sh <= {1'b1, data, 1'b0};
                tx <= 1'b0;
            end
        end else if (cnt == DIV - 1) begin
            cnt <= 16'd0;
            if (bit_idx == 4'd9) begin
                busy <= 1'b0;
                tx <= 1'b1;
            end else begin
                bit_idx <= bit_idx + 4'd1;
                tx <= sh[1];
                sh <= {1'b1, sh[9:1]};
            end
        end else begin
            cnt <= cnt + 16'd1;
        end
    end
endmodule
`default_nettype wire
