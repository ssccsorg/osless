// req_sender.v -- sends one request to the hash engine: a header, the
// 22-byte address as six words, and then the values, which it reads a
// word a clock out of its owner's memory.
//
//   start     one clock, when not `busy`: send the frame described by
//   header    its first word
//   address   the 22 bytes
//   nwords    how many words of values follow (four a value; none for a
//             secret, whose value the engine has)
//   v_at      the value word wanted (0 .. nwords - 1): the owner gives it
//   v_q       a clock later (it is asked for a clock ahead, and asked for
//             again while a word waits to be taken)
//   done      one clock, as the last word is taken
module req_sender (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire [31:0]  header,
    input  wire [175:0] address,
    input  wire [7:0]   nwords,
    output reg          busy,
    output wire         done,
    output wire [7:0]   v_at,
    input  wire [31:0]  v_q,
    output wire         m_tvalid,
    input  wire         m_tready,
    output wire [31:0]  m_tdata,
    output wire         m_tlast
);
    reg [2:0]   b;                      // 0 the header, 1..6 the address, 7 the values
    reg [7:0]   vi;
    wire        values = (b == 3'd7);
    wire        take   = busy && m_tready;
    reg [31:0]  aw;
    always @* begin
        case (b)
            3'd1:    aw = address[175:144];
            3'd2:    aw = address[143:112];
            3'd3:    aw = address[111:80];
            3'd4:    aw = address[79:48];
            3'd5:    aw = address[47:16];
            default: aw = {address[15:0], 16'd0};
        endcase
    end
    assign m_tvalid = busy;
    assign m_tdata  = (b == 3'd0) ? header : values ? v_q : aw;
    assign m_tlast  = (nwords == 8'd0) ? (b == 3'd6) : (values && (vi == nwords - 8'd1));
    assign v_at     = (values && take) ? (vi + 8'd1) : vi;
    assign done     = take && m_tlast;

    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0;
        end else if (!busy) begin
            if (start) begin
                busy <= 1'b1;
                b    <= 3'd0;
                vi   <= 8'd0;
            end
        end else if (take) begin
            if (!values) b <= b + 3'd1;                  // (after the address's last word: the values)
            else         vi <= vi + 8'd1;
            if (m_tlast) busy <= 1'b0;
        end
    end
endmodule
