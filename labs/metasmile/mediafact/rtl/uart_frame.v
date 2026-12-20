// Periodic 10-byte frame sender: 0xAA, 8 payload bytes, 0x55 at 115200 baud.
module uart_frame #(
    parameter integer DIV = 217,
    parameter integer INTERVAL = 24'd5000000
)(
    input  wire        clk,
    input  wire [63:0] payload,
    output wire        tx
);
    reg [23:0] period = 24'd0;
    reg [3:0]  idx = 4'd0;
    reg        sending = 1'b0;
    reg [8:0]  baud_cnt = 9'd0;
    reg [3:0]  bits_left = 4'd0;
    reg [8:0]  shifter = 9'h1FF;
    reg        tx_r = 1'b1;
    reg        busy = 1'b0;

    assign tx = tx_r;

    function [7:0] frame_byte;
        input [3:0] i;
        begin
            case (i)
                4'd0: frame_byte = 8'hAA;
                4'd1: frame_byte = payload[7:0];
                4'd2: frame_byte = payload[15:8];
                4'd3: frame_byte = payload[23:16];
                4'd4: frame_byte = payload[31:24];
                4'd5: frame_byte = payload[39:32];
                4'd6: frame_byte = payload[47:40];
                4'd7: frame_byte = payload[55:48];
                4'd8: frame_byte = payload[63:56];
                4'd9: frame_byte = 8'h55;
                default: frame_byte = 8'h00;
            endcase
        end
    endfunction

    always @(posedge clk) begin
        if (busy) begin
            if (baud_cnt == DIV - 1) begin
                baud_cnt <= 9'd0;
                if (bits_left == 4'd0) begin
                    busy <= 1'b0;
                    tx_r <= 1'b1;
                end else begin
                    tx_r <= shifter[0];
                    shifter <= {1'b1, shifter[8:1]};
                    bits_left <= bits_left - 4'd1;
                end
            end else begin
                baud_cnt <= baud_cnt + 9'd1;
            end
        end else if (sending) begin
            tx_r <= 1'b0;
            shifter <= {1'b1, frame_byte(idx)};
            bits_left <= 4'd9;
            baud_cnt <= 9'd0;
            busy <= 1'b1;
            if (idx == 4'd9) sending <= 1'b0;
            idx <= idx + 4'd1;
        end else if (period == INTERVAL - 1) begin
            period <= 24'd0;
            sending <= 1'b1;
            idx <= 4'd0;
        end else begin
            period <= period + 24'd1;
        end
    end
endmodule
