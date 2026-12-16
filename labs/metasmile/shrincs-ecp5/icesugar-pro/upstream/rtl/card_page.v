// card_page.v -- the card's common page, as far as this image fills it.
//
// The layout is the Blitz card's (the first page of its register map,
// "the controller page"), so that a host that knows the card finds the
// same things at the same addresses whatever application the image
// carries. Rows this image has nothing for read 0, which that map
// defines as "absent":
//
//   0x00  BUILD_HASH0   R   the source commit, digits 9 to 16 of the first sixteen
//   0x04  BUILD_HASH1   R   digits 1 to 8: read HASH1 then HASH0 for what git prints
//   0x08  IDENT         R   [7:0] hardware revision (0: not strapped), [15:8] product,
//                           [23:16] ABI version, [31:24] substrate (0 silicon, 2 simulated)
//   0x10  SERIAL0..3    R   the board's number; 0: none
//   0x20  STATUS        R   [0] valid, always 1; [1] built from a tree with changes not
//                           committed; [6] the FRAM cannot be reached; healthy reads 1
//   0x38  FRAM_SIZE     R   bytes of the non-volatile memory the store has
//   0x3C  MAX_INFLIGHT  R   requests the record window's queue holds
//   0x78  SCRATCH0      RW  two words that do nothing: to see that a write
//   0x7C  SCRATCH1      RW  arrives, and at the address it was sent to
//
// Temperature, measured clocks, measured power and the board's number
// are the card's to give and are not connected in this image.
//
// AXI4-Lite, one access at a time in each direction, registered
// responses. A write to anything but the scratch words is answered with
// an error.
module card_page #(
    parameter [63:0] BUILD_HASH = 64'd0,        // the first sixteen digits of the source commit
    parameter        DIRTY      = 0,
    parameter [7:0]  PRODUCT    = 8'd1,         // the card's
    parameter [7:0]  ABI_VER    = 8'h53,
    parameter [7:0]  SUBSTRATE  = 8'd0,
    parameter        FRAM_BYTES = 0,
    parameter        MAX_INFLIGHT = 0
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [7:0]  s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output wire        s_axil_awready,
    input  wire [31:0] s_axil_wdata,
    input  wire [3:0]  s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output wire        s_axil_wready,
    output reg  [1:0]  s_axil_bresp,
    output reg         s_axil_bvalid,
    input  wire        s_axil_bready,
    input  wire [7:0]  s_axil_araddr,
    input  wire        s_axil_arvalid,
    output wire        s_axil_arready,
    output reg  [31:0] s_axil_rdata,
    output reg  [1:0]  s_axil_rresp,
    output reg         s_axil_rvalid,
    input  wire        s_axil_rready,
    input  wire        fram_fault       // the store's memory did not answer or did not read back
);
    localparam [1:0] OKAY = 2'b00, SLVERR = 2'b10;
    localparam [7:0] A_HASH0 = 8'h00, A_HASH1 = 8'h04, A_IDENT = 8'h08, A_STATUS = 8'h20,
                     A_FRAM_SIZE = 8'h38, A_MAX_INFLIGHT = 8'h3c, A_SCRATCH0 = 8'h78, A_SCRATCH1 = 8'h7c;

    wire [31:0] fram_w = FRAM_BYTES;
    wire [31:0] infl_w = MAX_INFLIGHT;
    wire        dirty  = (DIRTY != 0);
    reg  [31:0] scratch0, scratch1;

    wire wr_fire = s_axil_awvalid && s_axil_wvalid && (!s_axil_bvalid || s_axil_bready);
    wire rd_fire = s_axil_arvalid && (!s_axil_rvalid || s_axil_rready);
    assign s_axil_awready = wr_fire;
    assign s_axil_wready  = wr_fire;
    assign s_axil_arready = rd_fire;

    reg [31:0] word;
    always @* begin
        case (s_axil_araddr)
            A_HASH0:        word = BUILD_HASH[31:0];
            A_HASH1:        word = BUILD_HASH[63:32];
            A_IDENT:        word = {SUBSTRATE, ABI_VER, PRODUCT, 8'd0};
            A_STATUS:       word = {25'd0, fram_fault, 4'd0, dirty, 1'b1};
            A_FRAM_SIZE:    word = fram_w;
            A_MAX_INFLIGHT: word = infl_w;
            A_SCRATCH0:     word = scratch0;
            A_SCRATCH1:     word = scratch1;
            default:        word = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        if (rst) begin
            s_axil_bvalid <= 1'b0;
            s_axil_rvalid <= 1'b0;
            scratch0      <= 32'd0;
            scratch1      <= 32'd0;
        end else begin
            if (s_axil_bvalid && s_axil_bready) s_axil_bvalid <= 1'b0;
            if (wr_fire) begin
                s_axil_bvalid <= 1'b1;
                s_axil_bresp  <= SLVERR;
                if (s_axil_wstrb == 4'hf && s_axil_awaddr == A_SCRATCH0) begin
                    scratch0     <= s_axil_wdata;
                    s_axil_bresp <= OKAY;
                end
                if (s_axil_wstrb == 4'hf && s_axil_awaddr == A_SCRATCH1) begin
                    scratch1     <= s_axil_wdata;
                    s_axil_bresp <= OKAY;
                end
            end
            if (s_axil_rvalid && s_axil_rready) s_axil_rvalid <= 1'b0;
            if (rd_fire) begin
                s_axil_rvalid <= 1'b1;
                s_axil_rresp  <= OKAY;
                s_axil_rdata  <= word;
            end
        end
    end
endmodule
