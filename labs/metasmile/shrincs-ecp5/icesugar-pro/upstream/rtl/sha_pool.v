// sha_pool.v -- hashing as a service: one stream of requests in, one
// stream of responses out, and N SHA-256 cores between them.
//
//   requests -> dealt in turn -> core 0 .. core N-1 -> collected in turn -> responses
//
// A request is a frame: a header, then one block of sixteen 32-bit words
// (or several blocks, for a message of several: they are hashed in order
// by one core). Its response is a frame: the same header, then the state
// the hash arrived at. sha_core.v has the two formats.
//
// Requests are dealt to the cores a frame at a time in strict turn, and
// the responses collected in the same turn, so they come out in the order
// the requests went in. Every block costs the same, so a turn never waits
// on a core that could have been skipped; a frame of several blocks holds
// the turn for as long as it takes, and the other cores wait for it. The
// header comes back with every response: whoever uses the pool should
// check that it is the one it expects.
//
// Whoever submits need not wait for a response before the next request:
// the pool takes requests as fast as its cores can take them, and says
// so by the stream's ready. A block is taken a word a clock, so one
// source of blocks can keep about four cores busy (a block is 69 clocks,
// a request of one block 17 beats; made by msg_former.v it takes 18 clocks).
//
// The client's state (a header bit asks for a hash to start from it:
// here, the state every hash of a key starts from) is written into every
// core, a word at a time, through `ctx_we`; and only when no request is
// in the pool.
// `bad`: a core saw a frame that was not a whole number of blocks.
// Nothing after that can be trusted.
module sha_pool #(
    parameter N = 2
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         ctx_we,
    input  wire [2:0]   ctx_at,
    input  wire [31:0]  ctx_data,
    input  wire         s_tvalid,
    output wire         s_tready,
    input  wire [31:0]  s_tdata,
    input  wire         s_tlast,
    output wire         m_tvalid,
    input  wire         m_tready,
    output wire [31:0]  m_tdata,
    output wire         m_tlast,
    output wire         bad
);
    wire [N-1:0]    d_tvalid, d_tready, d_tlast, c_tvalid, c_tready, c_tlast, l_bad;
    wire [32*N-1:0] d_tdata, c_tdata;

    axis_cyclic_demux #(.W(32), .N(N)) u_deal (
        .clk(clk), .rst(rst), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tdata(s_tdata), .s_tlast(s_tlast),
        .m_tvalid(d_tvalid), .m_tready(d_tready), .m_tdata(d_tdata), .m_tlast(d_tlast));

    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : g_core
            sha_core u_core (
                .clk(clk), .rst(rst), .ctx_we(ctx_we), .ctx_at(ctx_at), .ctx_data(ctx_data),
                .s_tvalid(d_tvalid[g]), .s_tready(d_tready[g]), .s_tdata(d_tdata[32*g +: 32]), .s_tlast(d_tlast[g]),
                .m_tvalid(c_tvalid[g]), .m_tready(c_tready[g]), .m_tdata(c_tdata[32*g +: 32]), .m_tlast(c_tlast[g]),
                .bad(l_bad[g]));
        end
    endgenerate

    axis_cyclic_mux #(.W(32), .N(N)) u_collect (
        .clk(clk), .rst(rst), .s_tvalid(c_tvalid), .s_tready(c_tready), .s_tdata(c_tdata), .s_tlast(c_tlast),
        .m_tvalid(m_tvalid), .m_tready(m_tready), .m_tdata(m_tdata), .m_tlast(m_tlast));

    assign bad = |l_bad;
endmodule
