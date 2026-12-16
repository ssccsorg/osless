// msg_former.v -- makes SHA-256 blocks out of "an address and some
// values".
//
// Every hash of the scheme but a handful has one shape: the key's own
// starting state, then a 22-byte address that says what the hash is for
// (which tree, which leaf, which chain, which step), then one or more
// 16-byte values, then SHA-256's padding and the length. Whoever wants
// such a hash sends only what differs, a compact request:
//
//   header | six words of address | four words a value ...
//
// (the address is the first 22 of those 24 bytes), and this makes of it
// what the hash engine takes:
//
//   header | sixteen words a block ...
//
// The values land two bytes late, because 22 is not a multiple of four:
// each word out is the last two bytes of one word in and the first two of
// the next. After the last value comes the byte 0x80, then zeros, and in
// the last word of the block the length in bits, counted from the start
// of the 64-byte block every hash of a key begins with.
//
// A request whose header has bit 29 set is blocks already (the few
// hashes that are not of this shape): it goes through as it is.
//
// A SECRET is such a hash too: its one value is the key's secret seed.
// The seed is kept here, written once for a key (`seed_*`), and a
// request whose header has bit 25 set ends with its address: the seed is
// put in as the value. So whoever needs a secret asks for it by its
// address, and never has the seed.
module msg_former (
    input  wire        clk,
    input  wire        rst,
    input  wire        seed_we,
    input  wire [1:0]  seed_at,
    input  wire [31:0] seed_data,
    input  wire        s_tvalid,
    output wire        s_tready,
    input  wire [31:0] s_tdata,
    input  wire        s_tlast,
    output wire        m_tvalid,
    input  wire        m_tready,
    output wire [31:0] m_tdata,
    output wire        m_tlast
);
    localparam [2:0] F_HEAD = 3'd0, F_RAW = 3'd1, F_ADDR = 3'd2, F_VAL = 3'd3, F_END = 3'd4, F_PAD = 3'd5, F_SEED = 3'd6;
    reg [2:0]   st;
    reg [2:0]   an;                     // the word of the address
    reg [15:0]  carry;                  // the two bytes still to go out
    reg [3:0]   oi;                     // the word of the block going out
    reg [12:0]  bits;                   // the message's length so far
    reg         secret;                 // the value is the seed
    reg [1:0]   sw;                     //   and the word of it
    wire [31:0] sq;

    wire        skip  = (st == F_ADDR) && (an == 3'd5);              // the address's last word: only kept
    wire        pass  = (st == F_HEAD) || (st == F_RAW) || ((st == F_ADDR) && !skip) || (st == F_VAL);
    wire        own   = (st == F_END) || (st == F_PAD) || (st == F_SEED);     // words made here
    assign m_tvalid = (pass && s_tvalid) || own;
    assign s_tready = skip || (pass && m_tready);
    assign m_tdata  = (st == F_VAL)  ? {carry, s_tdata[31:16]} :
                      (st == F_SEED) ? {carry, sq[31:16]} :
                      (st == F_END)  ? {carry, 16'h8000} :
                      (st == F_PAD) ? ((oi == 4'd15) ? {19'd0, bits} : 32'd0) : s_tdata;
    assign m_tlast  = (st == F_RAW) ? s_tlast : (st == F_PAD && oi == 4'd15);
    wire        out   = m_tvalid && m_tready;
    node_ram #(.AW(2), .DW(32)) u_seed (
        .clk(clk), .we(seed_we), .waddr(seed_at), .wdata(seed_data),
        .raddr((st == F_SEED && out) ? (sw + 2'd1) : sw), .q(sq));

    always @(posedge clk) begin
        if (rst) begin
            st <= F_HEAD;
        end else begin
            if (out && st != F_HEAD) oi <= oi + 4'd1;
            case (st)
                F_HEAD: if (out) begin
                    an   <= 3'd0;
                    oi   <= 4'd0;
                    bits <= 13'd688;                     // the first block and the address: (64 + 22) * 8
                    secret <= s_tdata[25];
                    sw     <= 2'd0;
                    st     <= s_tdata[29] ? F_RAW : F_ADDR;
                end
                F_RAW: if (out && s_tlast) st <= F_HEAD;
                F_ADDR: if (s_tvalid && s_tready) begin
                    an <= an + 3'd1;
                    if (skip) begin
                        carry <= s_tdata[31:16];
                        st    <= secret ? F_SEED : F_VAL;
                    end
                end
                F_SEED: if (out) begin
                    carry <= sq[15:0];
                    bits  <= bits + 13'd32;
                    sw    <= sw + 2'd1;
                    if (sw == 2'd3) st <= F_END;
                end
                F_VAL: if (out) begin
                    carry <= s_tdata[15:0];
                    bits  <= bits + 13'd32;
                    if (s_tlast) st <= F_END;
                end
                F_END: if (out) st <= F_PAD;
                default: if (out && oi == 4'd15) st <= F_HEAD;        // F_PAD
            endcase
        end
    end
endmodule
