// fact_engine.v -- hash a payload, derive the FIH content_id, and encode its
// coordinates in gates. The second hash covers content_hash || entity(0) ||
// origin || creator; the fixed metadata here is 43 bytes total.
`default_nettype none
module fact_engine #(
    parameter integer ORIGIN_SEL = 0   // 0 = "image", 1 = "media"
)(
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire [31:0]  payload_len,
    input  wire         payload_valid,
    input  wire [7:0]   payload_data,
    output wire         payload_ready,
    output reg          busy,
    output reg          done,
    output reg  [255:0] result_hash,
    output reg  [255:0] result_id,
    output reg  [279:0] result_coords
);
    localparam [2:0] S_IDLE       = 3'd0,
                     S_FEED       = 3'd1,
                     S_WAIT_HASH  = 3'd2,
                     S_FEED_META  = 3'd3,
                     S_WAIT_ID    = 3'd4,
                     S_WAIT_COORD = 3'd5;

    reg [2:0] state;
    reg [31:0] fed;
    reg [255:0] hash_reg;
    reg [255:0] id_reg;
    reg [255:0] meta_shift;
    reg [5:0] meta_idx;

    reg        sha_a_start;
    reg [31:0] sha_a_len;
    wire       sha_a_valid;
    wire [7:0] sha_a_data;
    wire       sha_a_ready;
    wire       sha_a_done;
    wire [255:0] sha_a_digest;

    reg        sha_b_start;
    reg [31:0] sha_b_len;
    wire       sha_b_valid;
    wire [7:0] sha_b_data;
    wire       sha_b_ready;
    wire       sha_b_done;
    wire [255:0] sha_b_digest;

    reg        b_start;
    reg [255:0] b_digest;
    wire       b_busy, b_done;
    wire [279:0] b_coords;

    wire [7:0] meta_byte =
        (meta_idx == 6'd32 || meta_idx == 6'd33) ? 8'h00 :
        (meta_idx == 6'd34) ? ((ORIGIN_SEL == 0) ? 8'h69 : 8'h6d) : // i / m
        (meta_idx == 6'd35) ? ((ORIGIN_SEL == 0) ? 8'h6d : 8'h65) : // m / e
        (meta_idx == 6'd36) ? ((ORIGIN_SEL == 0) ? 8'h61 : 8'h64) : // a / d
        (meta_idx == 6'd37) ? ((ORIGIN_SEL == 0) ? 8'h67 : 8'h69) : // g / i
        (meta_idx == 6'd38) ? ((ORIGIN_SEL == 0) ? 8'h65 : 8'h61) : // e / a
        (meta_idx == 6'd39) ? 8'h65 :                               // e
        (meta_idx == 6'd40) ? 8'h63 :                               // c
        (meta_idx == 6'd41) ? 8'h70 :                               // p
        (meta_idx == 6'd42) ? 8'h35 : 8'h00;                        // 5

    assign payload_ready = (state == S_FEED) && sha_a_ready;
    assign sha_a_valid = (state == S_FEED) ? payload_valid : 1'b0;
    assign sha_a_data  = payload_data;
    assign sha_b_valid = (state == S_FEED_META);
    assign sha_b_data  = (meta_idx < 6'd32) ? meta_shift[255:248] : meta_byte;

    sha256_stream u_sha_payload (
        .clk(clk), .rst(rst), .start(sha_a_start), .msg_len(sha_a_len),
        .in_valid(sha_a_valid), .in_data(sha_a_data), .in_ready(sha_a_ready),
        .done(sha_a_done), .digest(sha_a_digest)
    );

    sha256_stream u_sha_id (
        .clk(clk), .rst(rst), .start(sha_b_start), .msg_len(sha_b_len),
        .in_valid(sha_b_valid), .in_data(sha_b_data), .in_ready(sha_b_ready),
        .done(sha_b_done), .digest(sha_b_digest)
    );

    base11172 u_base11172 (
        .clk(clk), .rst(rst), .start(b_start), .digest(b_digest),
        .busy(b_busy), .done(b_done), .coords(b_coords)
    );

    always @(posedge clk) begin
        if (rst) begin
            state <= S_IDLE; busy <= 1'b0; done <= 1'b0;
            fed <= 32'd0; hash_reg <= 256'd0; id_reg <= 256'd0;
            meta_shift <= 256'd0; meta_idx <= 6'd0;
            sha_a_start <= 1'b0; sha_a_len <= 32'd0;
            sha_b_start <= 1'b0; sha_b_len <= 32'd43;
            b_start <= 1'b0; b_digest <= 256'd0;
            result_hash <= 256'd0; result_id <= 256'd0; result_coords <= 280'd0;
        end else begin
            done <= 1'b0;
            sha_a_start <= 1'b0;
            sha_b_start <= 1'b0;
            b_start <= 1'b0;
            case (state)
            S_IDLE: begin
                if (start) begin
                    busy <= 1'b1;
                    fed <= 32'd0;
                    sha_a_start <= 1'b1;
                    sha_a_len <= payload_len;
                    state <= (payload_len == 32'd0) ? S_WAIT_HASH : S_FEED;
                end
            end
            S_FEED: begin
                if (payload_valid && payload_ready) begin
                    if (fed + 32'd1 == payload_len) state <= S_WAIT_HASH;
                    else fed <= fed + 32'd1;
                end
            end
            S_WAIT_HASH: begin
                if (sha_a_done) begin
                    hash_reg <= sha_a_digest;
                    meta_shift <= sha_a_digest;
                    meta_idx <= 6'd0;
                    sha_b_start <= 1'b1;
                    sha_b_len <= 32'd43;
                    state <= S_FEED_META;
                end
            end
            S_FEED_META: begin
                if (sha_b_valid && sha_b_ready) begin
                    if (meta_idx < 6'd32) meta_shift <= {meta_shift[247:0], 8'h00};
                    if (meta_idx == 6'd42) state <= S_WAIT_ID;
                    else meta_idx <= meta_idx + 6'd1;
                end
            end
            S_WAIT_ID: begin
                if (sha_b_done) begin
                    id_reg <= sha_b_digest;
                    b_digest <= sha_b_digest;
                    b_start <= 1'b1;
                    state <= S_WAIT_COORD;
                end
            end
            S_WAIT_COORD: begin
                if (b_done) begin
                    result_hash <= hash_reg;
                    result_id <= id_reg;
                    result_coords <= b_coords;
                    busy <= 1'b0;
                    done <= 1'b1;
                    state <= S_IDLE;
                end
            end
            default: state <= S_IDLE;
            endcase
        end
    end
endmodule
`default_nettype wire
