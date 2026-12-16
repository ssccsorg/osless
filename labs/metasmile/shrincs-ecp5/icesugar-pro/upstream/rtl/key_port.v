// key_port.v -- the key, as the signing circuit has it: the one thing
// here that touches the key memory.
//
// The key memory (key_mem.v, outside the signing circuit) holds the key
// and the message as 32-bit words. A key is five things:
//
//   the secret seed    every secret of every one-time key and few-time
//                      leaf is a hash of it and of an address
//   a second secret    which keys the randomizer (msg_hash.v)
//   the public seed    which every hash of the key begins with
//   the two roots      of the stateless trees and of the stateful tree:
//                      with the public seed, the public key
//
// What this box does with them, one command at a time (a one-clock pulse
// when `idle`):
//
//   c_load      gives the hash engine what it needs of the key. Every
//               hash of a key but the message's begins with the same
//               64-byte block: the public seed, then zeros. That block
//               is compressed once, here, and the state SHA-256 is left
//               in (the key's start state) is written into every core; those
//               hashes then start from it, and are a block shorter. And
//               the secret seed is written into the engine's message
//               former, which puts it into the hashes that make
//               secrets: no other box ever holds it.
//   c_check     a computed root comes in and is held against the key's,
//               word by word (`which`: 1 the stateless root, 0 the
//               stateful); `same` when it has all come
//   c_put       a computed root comes in and is written into the key
//               memory, to be the key's (making a key)
//
// The check is the last thing before a signature is reported as made,
// and before a key's tree is called prepared: what was computed must
// fold up to the root that is in the key, or nothing is given out.
//
// The message's hashes read the key and the message a word at a time
// too, and keep their results in spare words of the same memory. They
// do it through here (`m_*`): while they are at work the memory is
// theirs.
module key_port #(
    parameter [2:0] ID = 3'd4
) (
    input  wire        clk,
    input  wire        rst,
    // the key memory
    output wire [5:0]  km_raddr,
    input  wire [31:0] kq,
    output wire        km_we,
    output wire [5:0]  km_waddr,
    output wire [31:0] km_wdata,
    // commands
    input  wire        c_load,
    input  wire        c_check,
    input  wire        c_put,
    input  wire        which,
    output wire        idle,
    output reg         same,
    output reg         bad,
    // a root in
    input  wire        r_tvalid,
    output wire        r_tready,
    input  wire [31:0] r_tdata,
    // the message's hashes, reading and writing the memory
    input  wire        m_busy,
    input  wire [5:0]  m_raddr,
    input  wire        m_we,
    input  wire [5:0]  m_waddr,
    input  wire [31:0] m_wdata,
    // into the hash engine: the key's start state, and the seed
    output wire        ctx_we,
    output wire        seed_we,
    output wire [2:0]  ctx_at,
    output wire [31:0] ctx_data,
    // the hash engine
    output wire        rq_tvalid,
    input  wire        rq_tready,
    output wire [31:0] rq_tdata,
    output wire        rq_tlast,
    input  wire        rs_tvalid,
    output wire        rs_tready,
    input  wire [31:0] rs_tdata,
    input  wire        rs_tlast,
    input  wire        rs_head,
    input  wire [2:0]  rs_idx
);
    // Where things are in the key memory, in words (key_mem.v has the layout).
    localparam [5:0] KM_SEED = 6'd0, KM_PK_SEED = 6'd8, KM_SL_ROOT = 6'd12, KM_SF_ROOT = 6'd17;
    localparam [2:0] K_IDLE = 3'd0, K_ROOT = 3'd1, K_ASK = 3'd2, K_WAIT = 3'd3, K_SEED = 3'd4;

    reg [2:0]    state;
    reg          rsl;                   // the root in hand is the stateless one
    reg          put;                   //   and is to be written (else: compared)
    reg [1:0]    pw;                    // the word of a root, or of the seed
    reg          ok;                    // the memory has answered for the word asked
    assign idle = (state == K_IDLE);

    // ---- a root in: written, or compared ---------------------------------------------
    wire [5:0]   root_at  = rsl ? KM_SL_ROOT : KM_SF_ROOT;
    assign r_tready = (state == K_ROOT) && (put || ok);
    wire         root_in  = r_tvalid && r_tready;
    wire [1:0]   pw_n     = root_in ? (pw + 2'd1) : pw;

    // ---- the key's start state: one block, as it is, to the hash engine -------------------
    // The header, the public seed's four words out of the memory, twelve
    // words of zeros. The answer's eight words are the state.
    reg [4:0]    sb;                    // the beat on offer: 0 the header, 1..16 the block
    wire [31:0]  header = {3'b001, ID, 26'd0};
    wire         asking = (state == K_ASK);
    wire         take   = asking && ok && rq_tready;
    wire [4:0]   sb_n   = take ? (sb + 5'd1) : sb;
    assign rq_tvalid = asking && ok;
    assign rq_tdata  = (sb == 5'd0) ? header : (sb <= 5'd4) ? kq : 32'd0;
    assign rq_tlast  = (sb == 5'd16);

    assign rs_tready = 1'b1;
    // ---- and the seed, a word every other clock ---------------------------------------------
    wire         seeding = (state == K_SEED);
    assign ctx_we   = rs_tvalid && !rs_head;
    assign seed_we  = seeding && ok;
    assign ctx_at   = seeding ? {1'b0, pw} : rs_idx;
    assign ctx_data = seeding ? kq : rs_tdata;

    // ---- the memory: the message's hashes' while they work, else this box's ---------------
    assign km_raddr = m_busy  ? m_raddr :
                      asking  ? (KM_PK_SEED + {4'd0, sb_n[1:0] - 2'd1}) :
                      seeding ? (KM_SEED + {4'd0, pw}) : (root_at + {4'd0, pw_n});
    assign km_we    = m_we || (root_in && put);
    assign km_waddr = m_we ? m_waddr : (root_at + {4'd0, pw});
    assign km_wdata = m_we ? m_wdata : r_tdata;

    wire unused = &{1'b0, sb_n[4:2]};

    always @(posedge clk) begin
        ok <= asking || (state == K_ROOT) || (seeding && !ok);
        if (take) sb <= sb + 5'd1;
        if (rs_tvalid && rs_head && (rs_tdata[31:8] != header[31:8] || state != K_WAIT)) bad <= 1'b1;

        if (rst) begin
            state   <= K_IDLE;
            bad     <= 1'b0;
            ok      <= 1'b0;
        end else begin
            case (state)
                K_IDLE: begin
                    rsl <= which;
                    put <= c_put;
                    pw  <= 2'd0;
                    sb  <= 5'd0;
                    ok  <= 1'b0;
                    if (c_check || c_put) begin
                        same  <= 1'b1;
                        state <= K_ROOT;
                    end else if (c_load) begin
                        state <= K_ASK;
                    end
                end
                K_ROOT: if (root_in) begin
                    pw <= pw + 2'd1;
                    if (!put && r_tdata != kq) same <= 1'b0;
                    if (pw == 2'd3) state <= K_IDLE;
                end
                K_ASK:  if (take && rq_tlast) state <= K_WAIT;
                K_WAIT: if (rs_tvalid && rs_tlast) begin
                    ok    <= 1'b0;
                    state <= K_SEED;
                end
                default: if (ok) begin                   // K_SEED: the word asked for a clock ago is written
                    pw <= pw + 2'd1;
                    if (pw == 2'd3) state <= K_IDLE;
                end
            endcase
        end
    end
endmodule
