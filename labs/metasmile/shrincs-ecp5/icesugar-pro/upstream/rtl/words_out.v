// words_out.v -- gives a node (four words) out of its owner's memory on a
// stream, the last word marked.
//
//   start   one clock, when not `busy`
//   v_at    the word wanted (0..3); `v_q` is it a clock later
//   done    one clock, as the last word is taken
module words_out (
    input  wire        clk,
    input  wire        rst,
    input  wire        start,
    output reg         busy,
    output wire        done,
    output wire [1:0]  v_at,
    input  wire [31:0] v_q,
    output wire        m_tvalid,
    input  wire        m_tready,
    output wire [31:0] m_tdata,
    output wire        m_tlast
);
    reg [1:0]   vi;
    reg         ok;                     // the memory has answered for word `vi`
    wire        take = busy && ok && m_tready;
    assign m_tvalid = busy && ok;
    assign m_tdata  = v_q;
    assign m_tlast  = (vi == 2'd3);
    assign v_at     = take ? (vi + 2'd1) : vi;
    assign done     = take && m_tlast;
    always @(posedge clk) begin
        if (rst) begin
            busy <= 1'b0;
            ok   <= 1'b0;
        end else if (!busy) begin
            ok <= 1'b0;
            if (start) begin
                busy <= 1'b1;
                vi   <= 2'd0;
            end
        end else begin
            ok <= 1'b1;
            if (take) begin
                vi <= vi + 2'd1;
                if (m_tlast) begin
                    busy <= 1'b0;
                    ok   <= 1'b0;
                end
            end
        end
    end
endmodule
