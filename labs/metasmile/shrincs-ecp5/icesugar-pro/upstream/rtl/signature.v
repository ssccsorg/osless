// signature.v -- the signature being put together: bytes at their
// places, from whoever has them.
//
// A signature is a row of pieces, most of them 16 bytes, and the pieces
// do not arrive in the order they stand in: a one-time key's values
// come as each chain reaches its digit, a tree's path nodes as the fold
// gets to them. So every box that has a piece of the signature sends it
// here as an item (a short frame of words) and says what it is, and
// where each kind of item stands is known here and nowhere else:
//
//   a stateful signature
//       1 the leaf's height | 16 randomizer | 1..8 leaf index | 2 counter     in the order they come
//       32 values of the one-time key        value c at        16 c           (section "stateful")
//       the nodes beside the path            node j at   512 + 16 j
//
//   a stateless signature
//       1 the mark | 16 randomizer                                             in the order they come
//       ten few-time trees, each             its secret at     0               (section "few-time")
//                                            the node of level l at 16 (l + 1)
//       five layers, each                    value c at        16 c            (section "layer")
//                                            the node of level l at 560 + 16 l
//
// An item's kind: SEQ (the next bytes in order), VAL (a value or a
// secret: slot c of the section), NODE (a path node: slot l or j of the
// section's nodes). `sec` begins a section, straight after what came in
// order, or after the section before it.
//
// Items are taken a whole one at a time from whichever box has one, and
// written a byte a clock. The length is the highest byte written.
module signature #(
    parameter XMSS_HEIGHT = 9,
    parameter FORS_HEIGHT = 13,
    parameter N           = 5
) (
    input  wire            clk,
    input  wire            rst,
    input  wire            clear,          // a new signature
    input  wire            sec,            // a section begins:
    input  wire [1:0]      sec_kind,       //   0 stateful, 1 a few-time tree, 2 a layer
    output wire            quiet,          // nothing is being written (a piece offered but not yet granted does not show:
                                           //   whoever asks must also know that the producers are idle)
    output reg  [12:0]     length,
    // items: each producer's stream, side by side
    input  wire [N-1:0]    p_tvalid,
    output wire [N-1:0]    p_tready,
    input  wire [32*N-1:0] p_tdata,
    input  wire [N-1:0]    p_tlast,
    input  wire [3*N-1:0]  p_n,            // bytes in the word, 1..4, from its top
    input  wire [2*N-1:0]  p_kind,
    input  wire [8*N-1:0]  p_slot,
    // the signature read out
    input  wire [12:0]     rd_addr,
    output wire [7:0]      rd_data
);
    localparam [1:0] K_SEQ = 2'd0, K_NODE = 2'd2;          // (1: a value or a secret)
    localparam [1:0] SEC_SF = 2'd0, SEC_FEW = 2'd1;
    localparam integer I_FEW   = 16 * (FORS_HEIGHT + 1);
    localparam integer I_LAYER = 16 * (35 + XMSS_HEIGHT);
    localparam [12:0]  FEW_SIZE = I_FEW[12:0], LAYER_SIZE = I_LAYER[12:0];

    // One item at a time, whoever has one.
    wire [44*N-1:0] bus;
    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : g_bus
            wire [2:0] n1 = p_n[3*g +: 3] - 3'd1;
            assign bus[44*g +: 44] = {p_slot[8*g +: 8], p_kind[2*g +: 2], n1[1:0], p_tdata[32*g +: 32]};
            wire unused_n = n1[2];
        end
    endgenerate
    wire         i_tvalid, i_tready, i_tlast;
    wire [43:0]  i_bus;
    axis_frame_mux #(.W(44), .N(N)) u_share (
        .clk(clk), .rst(rst), .s_tvalid(p_tvalid), .s_tready(p_tready), .s_tdata(bus), .s_tlast(p_tlast),
        .m_tvalid(i_tvalid), .m_tready(i_tready), .m_tdata(i_bus), .m_tlast(i_tlast));
    wire [31:0]  i_word = i_bus[31:0];
    wire [1:0]   i_n1   = i_bus[33:32];           // bytes in the word, less one
    wire [1:0]   i_kind = i_bus[35:34];
    wire [7:0]   i_slot = i_bus[43:36];

    reg [12:0]   wp;                    // where the next byte goes
    reg [12:0]   base;                  // where the section in hand begins
    reg          in_sec;
    reg [1:0]    kind;                  //   and its kind
    reg          mid;                   // in the middle of an item
    reg [31:0]   sh;                    // the word being written, the next byte on top
    reg [2:0]    left;                  //   and how many bytes of it are left
    wire         busy = (left != 3'd0);
    assign i_tready = !busy;
    assign quiet    = !busy && !i_tvalid;

    wire [12:0]  size   = (kind == SEC_FEW) ? FEW_SIZE : LAYER_SIZE;
    wire [12:0]  nodes  = (kind == SEC_SF) ? 13'd512 : (kind == SEC_FEW) ? 13'd16 : 13'd560;
    wire [12:0]  place  = base + {1'b0, i_slot, 4'd0} + ((i_kind == K_NODE) ? nodes : 13'd0);

    byte_ram #(.AW(13)) u_sig (
        .clk(clk), .we(busy), .waddr(wp), .wdata(sh[31:24]), .raddr(rd_addr), .q(rd_data));

    always @(posedge clk) begin
        if (rst || clear) begin
            wp     <= 13'd0;
            length <= 13'd0;
            in_sec <= 1'b0;
            mid    <= 1'b0;
            left   <= 3'd0;
        end else begin
            if (sec) begin
                base   <= in_sec ? (base + size) : wp;
                kind   <= sec_kind;
                in_sec <= 1'b1;
            end
            if (i_tvalid && i_tready) begin
                sh   <= i_word;
                left <= {1'b0, i_n1} + 3'd1;
                if (!mid && i_kind != K_SEQ) wp <= place;      // an item with a place: its first word
                mid  <= !i_tlast;
            end
            if (busy) begin
                sh   <= {sh[23:0], 8'd0};
                left <= left - 3'd1;
                wp   <= wp + 13'd1;
                if (wp + 13'd1 > length) length <= wp + 13'd1;
            end
        end
    end
endmodule
