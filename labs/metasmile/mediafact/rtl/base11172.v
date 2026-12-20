// base11172.v -- convert a 256-bit digest into twenty base-11172 coordinate
// indices, most significant coordinate first. One bit is divided per clock
// and each digit takes 256 clocks.
`default_nettype none
module base11172 (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire [255:0] digest,
    output reg          busy,
    output reg          done,
    output reg  [279:0] coords
);
    localparam [2:0] S_IDLE = 3'd0, S_INIT = 3'd1, S_DIV = 3'd2, S_STORE = 3'd3, S_FINISH = 3'd4;
    localparam [14:0] BASE = 15'd11172;

    reg [2:0]  state;
    reg [255:0] src;
    reg [255:0] dst;
    reg [13:0] rem;
    reg [7:0]  bitcnt;
    reg [4:0]  iter;
    reg [13:0] digits [0:19];

    wire [14:0] shifted = {rem, src[255]};
    wire [14:0] reduced = shifted - BASE;

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE; busy <= 1'b0; done <= 1'b0; coords <= 280'd0;
            src <= 256'd0; dst <= 256'd0; rem <= 14'd0; bitcnt <= 8'd0; iter <= 5'd0;
        end else begin
            done <= 1'b0;
            case (state)
            S_IDLE: begin
                if (start) begin
                    src <= digest;
                    iter <= 5'd0;
                    coords <= 280'd0;
                    busy <= 1'b1;
                    state <= S_INIT;
                end
            end
            S_INIT: begin
                dst <= 256'd0;
                rem <= 14'd0;
                bitcnt <= 8'd0;
                state <= S_DIV;
            end
            S_DIV: begin
                if (shifted >= BASE) begin
                    rem <= reduced[13:0];
                    dst <= {dst[254:0], 1'b1};
                end else begin
                    rem <= shifted[13:0];
                    dst <= {dst[254:0], 1'b0};
                end
                src <= {src[254:0], 1'b0};
                bitcnt <= bitcnt + 8'd1;
                if (bitcnt == 8'd255) state <= S_STORE;
            end
            S_STORE: begin
                digits[iter] <= rem;
                src <= dst;
                iter <= iter + 5'd1;
                if (iter == 5'd19) state <= S_FINISH;
                else state <= S_INIT;
            end
            S_FINISH: begin
                coords <= {digits[19], digits[18], digits[17], digits[16],
                           digits[15], digits[14], digits[13], digits[12],
                           digits[11], digits[10], digits[9],  digits[8],
                           digits[7],  digits[6],  digits[5],  digits[4],
                           digits[3],  digits[2],  digits[1],  digits[0]};
                busy <= 1'b0;
                done <= 1'b1;
                state <= S_IDLE;
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
