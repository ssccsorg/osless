// sha256_stream.v -- iterative SHA-256 over a byte stream of known length.
// The core adds the pad block itself and returns the digest when the last
// block has been compressed. One round per clock, 64 clocks per block.
`default_nettype none
module sha256_stream (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire [31:0]  msg_len,
    input  wire         in_valid,
    input  wire [7:0]   in_data,
    output wire         in_ready,
    output reg          done,
    output reg  [255:0] digest
);
    localparam [1:0] S_IDLE = 2'd0, S_FILL = 2'd1, S_INIT = 2'd2, S_ROUND = 2'd3;
    localparam [2:0] PH_DATA = 3'd0, PH_PAD80 = 3'd1, PH_PADZERO = 3'd2, PH_PADLEN = 3'd3;

    reg [1:0]  state;
    reg [2:0]  phase;
    reg [31:0] bytes_left;
    reg [5:0]  byte_pos;
    reg [31:0] word_shift;
    reg [511:0] block_buf;
    reg [511:0] w;
    reg [63:0] total_bits;
    reg [63:0] pad_len_shift;
    reg [2:0]  pad_len_idx;
    reg        is_final_block;

    reg [31:0] h0, h1, h2, h3, h4, h5, h6, h7;
    reg [31:0] a, b, c, d, e, f, g, h;
    reg [5:0]  round;

    function [31:0] rotr;
        input [31:0] x;
        input [4:0]  n;
        begin
            rotr = (x >> n) | (x << (32 - n));
        end
    endfunction

    function [31:0] small_sigma0;
        input [31:0] x;
        begin
            small_sigma0 = rotr(x, 7) ^ rotr(x, 18) ^ (x >> 3);
        end
    endfunction

    function [31:0] small_sigma1;
        input [31:0] x;
        begin
            small_sigma1 = rotr(x, 17) ^ rotr(x, 19) ^ (x >> 10);
        end
    endfunction

    function [31:0] kconst;
        input [5:0] i;
        begin
            case (i)
                6'd0: kconst = 32'h428a2f98; 6'd1: kconst = 32'h71374491;
                6'd2: kconst = 32'hb5c0fbcf; 6'd3: kconst = 32'he9b5dba5;
                6'd4: kconst = 32'h3956c25b; 6'd5: kconst = 32'h59f111f1;
                6'd6: kconst = 32'h923f82a4; 6'd7: kconst = 32'hab1c5ed5;
                6'd8: kconst = 32'hd807aa98; 6'd9: kconst = 32'h12835b01;
                6'd10: kconst = 32'h243185be; 6'd11: kconst = 32'h550c7dc3;
                6'd12: kconst = 32'h72be5d74; 6'd13: kconst = 32'h80deb1fe;
                6'd14: kconst = 32'h9bdc06a7; 6'd15: kconst = 32'hc19bf174;
                6'd16: kconst = 32'he49b69c1; 6'd17: kconst = 32'hefbe4786;
                6'd18: kconst = 32'h0fc19dc6; 6'd19: kconst = 32'h240ca1cc;
                6'd20: kconst = 32'h2de92c6f; 6'd21: kconst = 32'h4a7484aa;
                6'd22: kconst = 32'h5cb0a9dc; 6'd23: kconst = 32'h76f988da;
                6'd24: kconst = 32'h983e5152; 6'd25: kconst = 32'ha831c66d;
                6'd26: kconst = 32'hb00327c8; 6'd27: kconst = 32'hbf597fc7;
                6'd28: kconst = 32'hc6e00bf3; 6'd29: kconst = 32'hd5a79147;
                6'd30: kconst = 32'h06ca6351; 6'd31: kconst = 32'h14292967;
                6'd32: kconst = 32'h27b70a85; 6'd33: kconst = 32'h2e1b2138;
                6'd34: kconst = 32'h4d2c6dfc; 6'd35: kconst = 32'h53380d13;
                6'd36: kconst = 32'h650a7354; 6'd37: kconst = 32'h766a0abb;
                6'd38: kconst = 32'h81c2c92e; 6'd39: kconst = 32'h92722c85;
                6'd40: kconst = 32'ha2bfe8a1; 6'd41: kconst = 32'ha81a664b;
                6'd42: kconst = 32'hc24b8b70; 6'd43: kconst = 32'hc76c51a3;
                6'd44: kconst = 32'hd192e819; 6'd45: kconst = 32'hd6990624;
                6'd46: kconst = 32'hf40e3585; 6'd47: kconst = 32'h106aa070;
                6'd48: kconst = 32'h19a4c116; 6'd49: kconst = 32'h1e376c08;
                6'd50: kconst = 32'h2748774c; 6'd51: kconst = 32'h34b0bcb5;
                6'd52: kconst = 32'h391c0cb3; 6'd53: kconst = 32'h4ed8aa4a;
                6'd54: kconst = 32'h5b9cca4f; 6'd55: kconst = 32'h682e6ff3;
                6'd56: kconst = 32'h748f82ee; 6'd57: kconst = 32'h78a5636f;
                6'd58: kconst = 32'h84c87814; 6'd59: kconst = 32'h8cc70208;
                6'd60: kconst = 32'h90befffa; 6'd61: kconst = 32'ha4506ceb;
                6'd62: kconst = 32'hbef9a3f7; 6'd63: kconst = 32'hc67178f2;
                default: kconst = 32'd0;
            endcase
        end
    endfunction

    wire [31:0] wt   = w[511:480];
    wire [31:0] w1   = w[479:448];
    wire [31:0] w9   = w[223:192];
    wire [31:0] w14  = w[63:32];
    wire [31:0] wnew = small_sigma1(w14) + w9 + small_sigma0(w1) + wt;

    wire [31:0] s1  = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
    wire [31:0] ch  = (e & f) ^ (~e & g);
    wire [31:0] t1  = h + s1 + ch + kconst(round) + wt;
    wire [31:0] s0  = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
    wire [31:0] maj = (a & b) ^ (a & c) ^ (b & c);
    wire [31:0] t2  = s0 + maj;

    wire [31:0] h0_next = h0 + t1 + t2;
    wire [31:0] h1_next = h1 + a;
    wire [31:0] h2_next = h2 + b;
    wire [31:0] h3_next = h3 + c;
    wire [31:0] h4_next = h4 + d + t1;
    wire [31:0] h5_next = h5 + e;
    wire [31:0] h6_next = h6 + f;
    wire [31:0] h7_next = h7 + g;

    assign in_ready = (state == S_FILL) && (phase == PH_DATA) && (bytes_left != 0);
    wire data_take = in_valid && in_ready;
    wire pad_byte_emit = (state == S_FILL) && (
        (phase == PH_DATA && data_take) ||
        (phase == PH_PAD80) ||
        (phase == PH_PADZERO && byte_pos != 6'd56) ||
        (phase == PH_PADLEN)
    );
    wire [7:0] emit_byte = (phase == PH_DATA)    ? in_data :
                           (phase == PH_PAD80)   ? 8'h80 :
                           (phase == PH_PADZERO) ? 8'h00 : pad_len_shift[63:56];

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE; phase <= PH_DATA; bytes_left <= 32'd0; byte_pos <= 6'd0;
            word_shift <= 32'd0; block_buf <= 512'd0; w <= 512'd0;
            total_bits <= 64'd0; pad_len_shift <= 64'd0; pad_len_idx <= 3'd0;
            is_final_block <= 1'b0; done <= 1'b0; digest <= 256'd0;
            h0 <= 32'h6a09e667; h1 <= 32'hbb67ae85; h2 <= 32'h3c6ef372; h3 <= 32'ha54ff53a;
            h4 <= 32'h510e527f; h5 <= 32'h9b05688c; h6 <= 32'h1f83d9ab; h7 <= 32'h5be0cd19;
            a <= 32'd0; b <= 32'd0; c <= 32'd0; d <= 32'd0;
            e <= 32'd0; f <= 32'd0; g <= 32'd0; h <= 32'd0; round <= 6'd0;
        end else begin
            done <= 1'b0;
            case (state)
            S_IDLE: begin
                if (start) begin
                    h0 <= 32'h6a09e667; h1 <= 32'hbb67ae85; h2 <= 32'h3c6ef372; h3 <= 32'ha54ff53a;
                    h4 <= 32'h510e527f; h5 <= 32'h9b05688c; h6 <= 32'h1f83d9ab; h7 <= 32'h5be0cd19;
                    bytes_left <= msg_len;
                    total_bits <= {32'd0, msg_len} << 3;
                    byte_pos <= 6'd0; word_shift <= 32'd0; block_buf <= 512'd0;
                    is_final_block <= 1'b0; pad_len_idx <= 3'd0; pad_len_shift <= 64'd0;
                    phase <= (msg_len == 32'd0) ? PH_PAD80 : PH_DATA;
                    state <= S_FILL;
                end
            end
            S_FILL: begin
                if (phase == PH_PADZERO && byte_pos == 6'd56) begin
                    phase <= PH_PADLEN;
                    pad_len_shift <= total_bits;
                    pad_len_idx <= 3'd0;
                end else if (pad_byte_emit) begin
                    if (byte_pos[1:0] == 2'd3) begin
                        block_buf <= {block_buf[479:0], {word_shift[23:0], emit_byte}};
                        word_shift <= 32'd0;
                    end else begin
                        word_shift <= {word_shift[23:0], emit_byte};
                    end
                    if (byte_pos == 6'd63) begin
                        byte_pos <= 6'd0;
                        state <= S_INIT;
                    end else begin
                        byte_pos <= byte_pos + 6'd1;
                    end
                    case (phase)
                    PH_DATA: begin
                        bytes_left <= bytes_left - 32'd1;
                        if (bytes_left == 32'd1) phase <= PH_PAD80;
                    end
                    PH_PAD80: phase <= PH_PADZERO;
                    PH_PADZERO: ;
                    PH_PADLEN: begin
                        pad_len_shift <= {pad_len_shift[55:0], 8'h00};
                        if (pad_len_idx == 3'd7) is_final_block <= 1'b1;
                        else pad_len_idx <= pad_len_idx + 3'd1;
                    end
                    default: ;
                    endcase
                end
            end
            S_INIT: begin
                a <= h0; b <= h1; c <= h2; d <= h3;
                e <= h4; f <= h5; g <= h6; h <= h7;
                w <= block_buf;
                round <= 6'd0;
                state <= S_ROUND;
            end
            S_ROUND: begin
                a <= t1 + t2; b <= a; c <= b; d <= c;
                e <= d + t1; f <= e; g <= f; h <= g;
                w <= {w[479:0], wnew};
                if (round == 6'd63) begin
                    h0 <= h0_next; h1 <= h1_next; h2 <= h2_next; h3 <= h3_next;
                    h4 <= h4_next; h5 <= h5_next; h6 <= h6_next; h7 <= h7_next;
                    if (is_final_block) begin
                        digest <= {h0_next, h1_next, h2_next, h3_next,
                                   h4_next, h5_next, h6_next, h7_next};
                        done <= 1'b1;
                        state <= S_IDLE;
                    end else begin
                        byte_pos <= 6'd0; word_shift <= 32'd0; block_buf <= 512'd0;
                        state <= S_FILL;
                    end
                end else begin
                    round <= round + 6'd1;
                end
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
