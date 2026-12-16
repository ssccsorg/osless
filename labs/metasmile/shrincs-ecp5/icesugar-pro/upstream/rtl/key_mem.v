// key_mem.v -- the key in the logic, and the message to sign: a small
// memory of 32-bit words, not registers. The hashes read it a word a
// clock. (It is where the key is read from and written to. The secret
// seed is also given to the signer's hash engine, which keeps it:
// hash_engine.v.)
//
// The secret key is the reference's 82 bytes: sk_seed, sk_prf, pk_seed,
// sl_root, tree shape, tree depth, sf_root. It and the message come in a
// byte at a time (`k_first` / `m_first` with the first byte of each: one
// that stops half way must not shift the next) and stay until replaced.
// In words:
//
//    0  sk_seed     4  sk_prf     8  pk_seed    12  sl_root
//   16  tree shape, depth (and two bytes of nothing)
//   17  sf_root    24  the message
//   32 and up: the message's hashes' own (what they would otherwise keep in wide
//   registers: a hash's result that the next hash's message has in it)
//
// So byte i of the key is byte i of the memory, or i + 2 from the
// stateful root on. (rtl/gen_words.py's MEMORY is the same layout, and
// tests/test_words.py holds the two together.)
//
// One thing reads it at a time. While the signing circuit works the read
// port is its own (`s_raddr`), and it can write a word (`s_we`: a root
// in its place, or a result of the message's hashes in a spare word).
// While it is idle, whoever stores the key or reports its public part
// asks for a byte of the key by number (`kr_at`): a clock later
// `kr_byte` is that byte and `kr_word` the word it is in, first byte on
// top.
//
// Two things are also kept where all their bits can be had at once:
// the tree's shape and depth.
module key_mem (
    input  wire         clk,
    // the key and the message coming in
    input  wire         k_valid,
    input  wire         k_first,
    input  wire [7:0]   k_data,
    input  wire         m_valid,
    input  wire         m_first,
    input  wire [7:0]   m_data,
    // the signing circuit
    input  wire         s_idle,
    input  wire [5:0]   s_raddr,
    input  wire         s_we,
    input  wire [5:0]   s_waddr,
    input  wire [31:0]  s_wdata,
    output wire [31:0]  q,
    // whoever else reads the key, while the signing circuit is idle
    input  wire [6:0]   kr_at,
    output wire [7:0]   kr_byte,
    output wire [31:0]  kr_word,
    // beside the memory
    output reg  [7:0]   shape,
    output reg  [7:0]   depth
);
    localparam [4:0] KM_MSG = 5'd24;

    reg [6:0]   kb;                     // where the next byte of the key goes
    reg [4:0]   mcnt;                   //   and of the message
    wire [6:0]  ka = k_first ? 7'd0 : kb;
    wire [4:0]  mc = m_first ? 5'd0 : mcnt;

    // Four memories of bytes side by side, so that a byte can be written
    // by itself and a word read at once.
    wire [6:0]   kr_mem   = kr_at + ((kr_at >= 7'd66) ? 7'd2 : 7'd0);
    wire [5:0]   km_waddr = k_valid ? {1'b0, ka[6:2]} : m_valid ? {1'b0, KM_MSG + {2'd0, mc[4:2]}} : s_waddr;
    wire [1:0]   km_lane  = k_valid ? ka[1:0] : mc[1:0];
    wire [31:0]  km_wdata = k_valid ? {4{k_data}} : m_valid ? {4{m_data}} : s_wdata;
    wire [5:0]   km_raddr = s_idle ? {1'b0, kr_mem[6:2]} : s_raddr;
    genvar gl;
    generate
        for (gl = 0; gl < 4; gl = gl + 1) begin : g_km
            localparam integer LI = gl;
            byte_ram #(.AW(6)) u_lane (
                .clk(clk), .we(s_we || ((k_valid || m_valid) && km_lane == LI[1:0])),
                .waddr(km_waddr), .wdata(km_wdata[31 - 8 * gl -: 8]),
                .raddr(km_raddr), .q(q[31 - 8 * gl -: 8]));
        end
    endgenerate
    reg [1:0] kr_lane;
    always @(posedge clk) kr_lane <= kr_mem[1:0];
    assign kr_word = q;
    assign kr_byte = (kr_lane == 2'd0) ? q[31:24] : (kr_lane == 2'd1) ? q[23:16] :
                     (kr_lane == 2'd2) ? q[15:8] : q[7:0];

    // The key and the message as they come in: where the next byte goes
    // (the memory skips two bytes before the stateful root), and the two
    // things kept beside the memory.
    always @(posedge clk) begin
        if (k_valid) begin
            kb <= (ka == 7'd65) ? 7'd68 : (ka + 7'd1);
            if (ka == 7'd64) shape   <= k_data;
            if (ka == 7'd65) depth   <= k_data;
        end
        if (m_valid) mcnt <= mc + 5'd1;
    end
endmodule
