// flash_store.v -- the store's byte memory port over the board's W25Q256JV.
//
// The store (upstream rtl/store.v) expects byte writes to be durable when
// acknowledged, to read back what was written, and to fail loudly if the
// memory cannot answer. The NOR flash needs sector erases, so this adapter
// keeps the 256-byte state in a mirror RAM and appends each write as a
// 4-byte journal entry {addr, data, crc16} to one of two 4 KiB sectors.
// A sector holds a 16-byte header {magic, generation, crc16}, 256 snapshot
// entries, a commit marker and then log entries. When the active sector is
// full, the other sector is erased, the mirror is written as a new snapshot
// and committed, and only then does the active sector switch.
//
// Flash region: 0x00400000 and 0x00401000 (4 MiB, clear of the
// configuration image at 0 and inside icesprog's 8 MiB read window).
module flash_store (
    input  wire        clk,
    input  wire        rst,
    // the store's memory port
    input  wire        nv_req,
    input  wire        nv_we,
    input  wire [16:0] nv_addr,
    input  wire [7:0]  nv_wdata,
    output reg         nv_ack,
    output reg  [7:0]  nv_rdata,
    output reg         nv_fail,
    // flash pins (clock pin is driven by USRMCLK inside flash_spi)
    input  wire        flash_miso,
    output wire        flash_cs_n,
    output wire        flash_mosi
);
    localparam [23:0] SECTOR_BASE = 24'h400000;
    localparam [31:0] TIMEOUT     = 32'd125000000;   // 5 s at 25 MHz

    localparam [5:0]
        ST_IDLE = 6'd0, ST_MIRCLR = 6'd1, ST_JEDEC_REQ = 6'd2, ST_XWAIT = 6'd3,
        ST_JEDEC_CHK = 6'd4, ST_SCAN_INIT = 6'd5, ST_SCAN_HDR_REQ = 6'd6,
        ST_SCAN_HDR_CHK = 6'd7, ST_SCAN_SLOT_REQ = 6'd8, ST_SCAN_SLOT_CHK = 6'd9,
        ST_SCAN_NEXT = 6'd10, ST_SCAN_DONE = 6'd11, ST_APPLY_INIT = 6'd12,
        ST_APPLY_SLOT_REQ = 6'd13, ST_APPLY_SLOT_CHK = 6'd14, ST_READY = 6'd15,
        ST_FAIL = 6'd16, ST_READ_WAIT = 6'd17, ST_READ_RESP = 6'd18,
        ST_RESP_HOLD = 6'd19, ST_REQ_LOW = 6'd20, ST_APPEND_SETUP = 6'd21,
        ST_APPEND_FILL = 6'd22, ST_APPEND_WREN = 6'd23, ST_APPEND_PP = 6'd24,
        ST_POLL_REQ = 6'd25, ST_POLL_CHK = 6'd26, ST_APPEND_VERIFY = 6'd27,
        ST_APPEND_VERIFY_CHK = 6'd28, ST_CMP_ERASE_WREN = 6'd29, ST_CMP_ERASE = 6'd30,
        ST_CMP_HDR_INIT = 6'd31, ST_CMP_HDR_FILL = 6'd32, ST_CMP_HDR_WREN = 6'd33,
        ST_CMP_HDR_PP = 6'd34, ST_CMP_HDR_VERIFY = 6'd35, ST_CMP_HDR_VERIFY_CHK = 6'd36,
        ST_CMP_CHUNK_SETUP = 6'd37, ST_CMP_FILL_ADDR = 6'd38, ST_CMP_FILL_WAIT = 6'd39,
        ST_CMP_FILL_TAKE = 6'd40, ST_CMP_FILL_WRITE = 6'd41, ST_CMP_COMMIT = 6'd42,
        ST_CMP_CHUNK_WREN = 6'd43, ST_CMP_CHUNK_PP = 6'd44, ST_CMP_CHUNK_VERIFY = 6'd45,
        ST_CMP_CHUNK_VERIFY_CHK = 6'd46, ST_CMP_DONE = 6'd47;

    localparam [3:0]
        X_IDLE = 4'd0, X_SELA = 4'd1, X_SELW = 4'd2, X_HDR_LAUNCH = 4'd3,
        X_HDR_WAIT = 4'd4, X_TX_RD = 4'd5, X_TX_Q1 = 4'd6, X_TX_Q2 = 4'd7,
        X_TX_WAIT = 4'd8, X_RX_LAUNCH = 4'd9, X_RX_WAIT = 4'd10, X_END = 4'd11,
        X_GAP = 4'd12;

    localparam [2:0]
        RK_NONE = 3'd0, RK_JEDEC = 3'd1, RK_BYTE = 3'd2, RK_HDR = 3'd3,
        RK_ENTRY = 3'd4, RK_VERIFY = 3'd5;

    // CRC-16/CCITT (poly 0x1021, init 0xFFFF), MSB first, no final xor.
    function [15:0] crc16_byte;
        input [15:0] c;
        input [7:0]  b;
        integer i;
        reg [15:0] x;
        begin
            x = c ^ {b, 8'h00};
            for (i = 0; i < 8; i = i + 1)
                x = x[15] ? ({x[14:0], 1'b0} ^ 16'h1021) : {x[14:0], 1'b0};
            crc16_byte = x;
        end
    endfunction

    function [15:0] crc16_pair;
        input [7:0] a;
        input [7:0] b;
        begin
            crc16_pair = crc16_byte(crc16_byte(16'hFFFF, a), b);
        end
    endfunction

    function [7:0] hdr_magic;
        input [1:0] i;
        begin
            case (i)
                2'd0: hdr_magic = 8'h53;
                2'd1: hdr_magic = 8'h4C;
                2'd2: hdr_magic = 8'h47;
                default: hdr_magic = 8'h31;
            endcase
        end
    endfunction

    localparam [15:0] COMMIT_CRC = 16'hD67E;   // crc16_pair(0xFE, 0x5A)

    // ---- state ----------------------------------------------------------------
    reg [5:0]   st;
    reg [3:0]   xst;
    reg [31:0]  timer;
    reg [31:0]  timer_start;
    reg [5:0]   poll_ret;
    reg [5:0]   x_after;
    reg         fault;
    reg         serving;

    // mirror RAM and 256-byte page buffer
    reg         mir_we;
    reg [7:0]   mir_raddr, mir_waddr, mir_wdata;
    reg         pb_we;
    reg [7:0]   pb_raddr, pb_waddr, pb_wdata;
    wire [7:0]  mir_q, pb_q;
    byte_ram #(.AW(8)) u_mirror (
        .clk(clk), .we(mir_we), .waddr(mir_waddr), .wdata(mir_wdata),
        .raddr(mir_raddr), .q(mir_q));
    byte_ram #(.AW(8)) u_page (
        .clk(clk), .we(pb_we), .waddr(pb_waddr), .wdata(pb_wdata),
        .raddr(pb_raddr), .q(pb_q));

    // flash commands
    reg  [7:0]  spi_tx;
    reg         spi_start, spi_sel;
    wire        spi_busy, spi_done;
    wire [7:0]  spi_rx;
    flash_spi u_spi (
        .clk(clk), .rst(rst), .sel(spi_sel), .start(spi_start), .tx_data(spi_tx),
        .busy(spi_busy), .done(spi_done), .rx_data(spi_rx),
        .miso(flash_miso), .cs_n(flash_cs_n), .mosi(flash_mosi));

    // transfer parameters and engine registers
    reg [7:0]   x_cmd;
    reg [23:0]  x_addr;
    reg [10:0]  x_len;
    reg         x_has_addr, x_tx_mode;
    reg [10:0]  x_idx;
    reg [31:0]  x_hdr_sh;
    reg [2:0]   x_hidx, x_hdr_len;
    reg [2:0]   x_wait;
    reg [2:0]   rx_kind;
    reg [7:0]   rx_idx;
    reg         x_done, x_rx_valid;
    reg [7:0]   x_rx_data;

    // decoded transfer state
    reg [23:0]  jedec_sh;
    reg         status_busy;
    reg         verify_ok;
    reg         hdr_magic_ok;
    reg [15:0]  hdr_crc_calc, hdr_crc_rx;
    reg [31:0]  hdr_gen;
    reg [7:0]   scan_b0, scan_b1, scan_b2, scan_b3;

    // journal state
    reg         active;
    reg [31:0]  act_gen;
    reg [10:0]  app_slot;
    reg         sc_sec;
    reg [10:0]  sc_slot;
    reg         sec_hdr_ok0, sec_hdr_ok1;
    reg         sec_commit0, sec_commit1;
    reg [31:0]  sec_gen0, sec_gen1;
    reg         cmp_target, cmp_fresh;
    reg [31:0]  cmp_gen;
    reg [2:0]   cmp_chunk;
    reg [23:0]  chunk_off;
    reg [8:0]   chunk_len;
    reg [7:0]   chunk_e_start;
    reg [6:0]   chunk_entries;
    reg [8:0]   fill_ptr;
    reg [7:0]   fill_e;
    reg [7:0]   fill_addr;
    reg [7:0]   fill_data;
    reg [15:0]  fill_crc_e;
    reg [15:0]  fill_crc;
    reg [3:0]   fill_idx;
    reg [1:0]   fill_b;
    reg [7:0]   mir_idx;
    reg [7:0]   pending_addr, pending_data;
    reg [15:0]  pending_crc;

    wire [23:0] active_base    = SECTOR_BASE + (active ? 24'h001000 : 24'h000000);
    wire [23:0] cmp_base       = SECTOR_BASE + (cmp_target ? 24'h001000 : 24'h000000);
    wire [23:0] scan_base      = SECTOR_BASE + (sc_sec ? 24'h001000 : 24'h000000);
    wire [23:0] scan_slot_addr = scan_base + 24'd16 + {11'd0, sc_slot, 2'b00};
    wire [23:0] append_addr    = active_base + 24'd16 + {11'd0, app_slot, 2'b00};

    wire scan_all_ff = (scan_b0 == 8'hFF) && (scan_b1 == 8'hFF) &&
                       (scan_b2 == 8'hFF) && (scan_b3 == 8'hFF);
    wire scan_crc_ok = (crc16_pair(scan_b0, scan_b1) == {scan_b3, scan_b2});
    wire scan_commit = scan_crc_ok && (scan_b0 == 8'hFE) && (scan_b1 == 8'h5A);
    wire scan_data   = scan_crc_ok && !((scan_b0 == 8'hFE) && (scan_b1 == 8'h5A));

    reg [7:0] hdr_byte_val;
    always @* begin
        case (fill_idx)
            4'd0: hdr_byte_val = 8'h53;
            4'd1: hdr_byte_val = 8'h4C;
            4'd2: hdr_byte_val = 8'h47;
            4'd3: hdr_byte_val = 8'h31;
            4'd4: hdr_byte_val = cmp_gen[7:0];
            4'd5: hdr_byte_val = cmp_gen[15:8];
            4'd6: hdr_byte_val = cmp_gen[23:16];
            4'd7: hdr_byte_val = cmp_gen[31:24];
            4'd8: hdr_byte_val = fill_crc[7:0];
            4'd9: hdr_byte_val = fill_crc[15:8];
            default: hdr_byte_val = 8'h00;
        endcase
    end

    always @(posedge clk) begin
        nv_ack     <= 1'b0;
        spi_start  <= 1'b0;
        mir_we     <= 1'b0;
        pb_we      <= 1'b0;
        x_done     <= 1'b0;
        x_rx_valid <= 1'b0;
        timer      <= timer + 32'd1;

        if (rst) begin
            st           <= ST_MIRCLR;
            xst          <= X_IDLE;
            timer_start  <= 32'd0;
            poll_ret     <= ST_IDLE;
            x_after      <= ST_IDLE;
            fault        <= 1'b0;
            serving      <= 1'b0;
            nv_ack       <= 1'b0;
            nv_rdata     <= 8'd0;
            nv_fail      <= 1'b0;
            mir_we       <= 1'b0;
            pb_we        <= 1'b0;
            mir_idx      <= 8'd0;
            spi_sel      <= 1'b0;
            spi_start    <= 1'b0;
            spi_tx       <= 8'd0;
            x_done       <= 1'b0;
            x_rx_valid   <= 1'b0;
            x_rx_data    <= 8'd0;
            rx_kind      <= RK_NONE;
            rx_idx       <= 8'd0;
            active       <= 1'b0;
            act_gen      <= 32'd0;
            app_slot     <= 11'd0;
            sc_sec       <= 1'b0;
            sc_slot      <= 11'd0;
            sec_hdr_ok0  <= 1'b0;
            sec_hdr_ok1  <= 1'b0;
            sec_commit0  <= 1'b0;
            sec_commit1  <= 1'b0;
            sec_gen0     <= 32'd0;
            sec_gen1     <= 32'd0;
            cmp_target   <= 1'b0;
            cmp_gen      <= 32'd0;
            cmp_fresh    <= 1'b0;
            cmp_chunk    <= 3'd0;
            chunk_off    <= 24'd0;
            chunk_len    <= 9'd0;
            chunk_e_start <= 8'd0;
            chunk_entries <= 7'd0;
            fill_ptr     <= 9'd0;
            fill_e       <= 8'd0;
            fill_addr    <= 8'd0;
            fill_data    <= 8'd0;
            fill_crc_e   <= 16'd0;
            fill_crc     <= 16'd0;
            fill_idx     <= 4'd0;
            fill_b       <= 2'd0;
            pending_addr <= 8'd0;
            pending_data <= 8'd0;
            pending_crc  <= 16'd0;
            jedec_sh     <= 24'd0;
            status_busy  <= 1'b0;
            verify_ok    <= 1'b0;
            hdr_magic_ok <= 1'b0;
            hdr_crc_calc <= 16'd0;
            hdr_crc_rx   <= 16'd0;
            hdr_gen      <= 32'd0;
            scan_b0      <= 8'd0;
            scan_b1      <= 8'd0;
            scan_b2      <= 8'd0;
            scan_b3      <= 8'd0;
            x_cmd        <= 8'd0;
            x_addr       <= 24'd0;
            x_len        <= 11'd0;
            x_has_addr   <= 1'b0;
            x_tx_mode    <= 1'b0;
            x_idx        <= 11'd0;
            x_hdr_sh     <= 32'd0;
            x_hidx       <= 3'd0;
            x_hdr_len    <= 3'd0;
            x_wait       <= 3'd0;
        end else begin
            // ---- main controller ---------------------------------------------------
            case (st)
                ST_IDLE: begin
                    if (nv_req) begin
                        if (fault || (nv_addr[16:8] != 9'd0)) begin
                            nv_fail  <= 1'b1;
                            nv_rdata <= 8'd0;
                            nv_ack   <= 1'b1;
                            st       <= ST_RESP_HOLD;
                        end else if (!nv_we) begin
                            serving   <= 1'b1;
                            mir_raddr <= nv_addr[7:0];
                            st        <= ST_READ_WAIT;
                        end else begin
                            serving      <= 1'b1;
                            pending_addr <= nv_addr[7:0];
                            pending_data <= nv_wdata;
                            pending_crc  <= crc16_pair(nv_addr[7:0], nv_wdata);
                            if (app_slot >= 11'd1020) begin
                                cmp_target <= ~active;
                                cmp_gen    <= act_gen + 32'd1;
                                cmp_fresh  <= 1'b0;
                                st         <= ST_CMP_ERASE_WREN;
                            end else begin
                                st <= ST_APPEND_SETUP;
                            end
                        end
                    end
                end

                ST_MIRCLR: begin
                    mir_we    <= 1'b1;
                    mir_waddr <= mir_idx;
                    mir_wdata <= 8'h00;
                    if (mir_idx == 8'd255) begin
                        mir_idx <= 8'd0;
                        st      <= ST_JEDEC_REQ;
                    end else begin
                        mir_idx <= mir_idx + 8'd1;
                    end
                end

                ST_JEDEC_REQ: begin
                    x_cmd      <= 8'h9F;
                    x_addr     <= 24'd0;
                    x_has_addr <= 1'b0;
                    x_len      <= 11'd3;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_JEDEC;
                    rx_idx     <= 8'd0;
                    jedec_sh   <= 24'd0;
                    x_after    <= ST_JEDEC_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_XWAIT: begin
                    if (x_rx_valid) begin
                        rx_idx <= rx_idx + 8'd1;
                        case (rx_kind)
                            RK_JEDEC: jedec_sh <= {jedec_sh[15:0], x_rx_data};
                            RK_BYTE:  status_busy <= x_rx_data[0];
                            RK_HDR: begin
                                if (rx_idx < 8'd4) begin
                                    if (x_rx_data != hdr_magic(rx_idx[1:0]))
                                        hdr_magic_ok <= 1'b0;
                                end
                                case (rx_idx)
                                    8'd4: hdr_gen[7:0]   <= x_rx_data;
                                    8'd5: hdr_gen[15:8]  <= x_rx_data;
                                    8'd6: hdr_gen[23:16] <= x_rx_data;
                                    8'd7: hdr_gen[31:24] <= x_rx_data;
                                    8'd8: hdr_crc_rx[7:0]  <= x_rx_data;
                                    8'd9: hdr_crc_rx[15:8] <= x_rx_data;
                                    default: ;
                                endcase
                                if (rx_idx < 8'd8) begin
                                    if (rx_idx == 8'd0)
                                        hdr_crc_calc <= crc16_byte(16'hFFFF, x_rx_data);
                                    else
                                        hdr_crc_calc <= crc16_byte(hdr_crc_calc, x_rx_data);
                                end
                            end
                            RK_ENTRY: begin
                                case (rx_idx[1:0])
                                    2'd0: scan_b0 <= x_rx_data;
                                    2'd1: scan_b1 <= x_rx_data;
                                    2'd2: scan_b2 <= x_rx_data;
                                    default: scan_b3 <= x_rx_data;
                                endcase
                            end
                            RK_VERIFY: begin
                                if (x_rx_data != pb_q) verify_ok <= 1'b0;
                                pb_raddr <= rx_idx + 8'd1;
                            end
                            default: ;
                        endcase
                    end
                    if (x_done) st <= x_after;
                end

                ST_JEDEC_CHK: begin
                    if (jedec_sh == 24'hEF4019) st <= ST_SCAN_INIT;
                    else st <= ST_FAIL;
                end

                ST_SCAN_INIT: begin
                    sc_sec      <= 1'b0;
                    sec_hdr_ok0 <= 1'b0;
                    sec_hdr_ok1 <= 1'b0;
                    sec_commit0 <= 1'b0;
                    sec_commit1 <= 1'b0;
                    st          <= ST_SCAN_HDR_REQ;
                end

                ST_SCAN_HDR_REQ: begin
                    x_cmd        <= 8'h03;
                    x_addr       <= scan_base;
                    x_has_addr   <= 1'b1;
                    x_len        <= 11'd16;
                    x_tx_mode    <= 1'b0;
                    rx_kind      <= RK_HDR;
                    rx_idx       <= 8'd0;
                    hdr_magic_ok <= 1'b1;
                    hdr_crc_calc <= 16'hFFFF;
                    hdr_crc_rx   <= 16'd0;
                    hdr_gen      <= 32'd0;
                    x_after      <= ST_SCAN_HDR_CHK;
                    xst          <= X_SELA;
                    st           <= ST_XWAIT;
                end

                ST_SCAN_HDR_CHK: begin
                    if (sc_sec == 1'b0) begin
                        sec_hdr_ok0 <= hdr_magic_ok && (hdr_crc_calc == hdr_crc_rx);
                        sec_gen0    <= hdr_gen;
                    end else begin
                        sec_hdr_ok1 <= hdr_magic_ok && (hdr_crc_calc == hdr_crc_rx);
                        sec_gen1    <= hdr_gen;
                    end
                    if (hdr_magic_ok && (hdr_crc_calc == hdr_crc_rx)) begin
                        sc_slot <= 11'd0;
                        st      <= ST_SCAN_SLOT_REQ;
                    end else begin
                        st <= ST_SCAN_NEXT;
                    end
                end

                ST_SCAN_SLOT_REQ: begin
                    x_cmd      <= 8'h03;
                    x_addr     <= scan_slot_addr;
                    x_has_addr <= 1'b1;
                    x_len      <= 11'd4;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_ENTRY;
                    rx_idx     <= 8'd0;
                    x_after    <= ST_SCAN_SLOT_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_SCAN_SLOT_CHK: begin
                    if (scan_all_ff) begin
                        st <= ST_SCAN_NEXT;
                    end else if (scan_commit) begin
                        if (sc_sec == 1'b0) sec_commit0 <= 1'b1;
                        else                sec_commit1 <= 1'b1;
                        st <= ST_SCAN_NEXT;
                    end else if (sc_slot == 11'd1019) begin
                        st <= ST_SCAN_NEXT;
                    end else begin
                        sc_slot <= sc_slot + 11'd1;
                        st      <= ST_SCAN_SLOT_REQ;
                    end
                end

                ST_SCAN_NEXT: begin
                    if (sc_sec == 1'b0) begin
                        sc_sec <= 1'b1;
                        st     <= ST_SCAN_HDR_REQ;
                    end else begin
                        st <= ST_SCAN_DONE;
                    end
                end

                ST_SCAN_DONE: begin
                    if (sec_hdr_ok0 && sec_commit0 && sec_hdr_ok1 && sec_commit1) begin
                        if (sec_gen1 > sec_gen0) begin
                            active  <= 1'b1;
                            act_gen <= sec_gen1;
                        end else begin
                            active  <= 1'b0;
                            act_gen <= sec_gen0;
                        end
                        st <= ST_APPLY_INIT;
                    end else if (sec_hdr_ok0 && sec_commit0) begin
                        active  <= 1'b0;
                        act_gen <= sec_gen0;
                        st      <= ST_APPLY_INIT;
                    end else if (sec_hdr_ok1 && sec_commit1) begin
                        active  <= 1'b1;
                        act_gen <= sec_gen1;
                        st      <= ST_APPLY_INIT;
                    end else begin
                        cmp_target <= 1'b0;
                        cmp_gen    <= 32'd1;
                        cmp_fresh  <= 1'b1;
                        st         <= ST_CMP_ERASE_WREN;
                    end
                end

                ST_APPLY_INIT: begin
                    sc_sec  <= active;
                    sc_slot <= 11'd0;
                    st      <= ST_APPLY_SLOT_REQ;
                end

                ST_APPLY_SLOT_REQ: begin
                    x_cmd      <= 8'h03;
                    x_addr     <= scan_slot_addr;
                    x_has_addr <= 1'b1;
                    x_len      <= 11'd4;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_ENTRY;
                    rx_idx     <= 8'd0;
                    x_after    <= ST_APPLY_SLOT_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_APPLY_SLOT_CHK: begin
                    if (scan_all_ff) begin
                        app_slot <= sc_slot;
                        st       <= ST_READY;
                    end else begin
                        if (scan_data) begin
                            mir_we    <= 1'b1;
                            mir_waddr <= scan_b0;
                            mir_wdata <= scan_b1;
                        end
                        if (sc_slot == 11'd1019) begin
                            app_slot <= 11'd1020;
                            st       <= ST_READY;
                        end else begin
                            sc_slot <= sc_slot + 11'd1;
                            st      <= ST_APPLY_SLOT_REQ;
                        end
                    end
                end

                ST_READY: st <= ST_IDLE;

                ST_FAIL: begin
                    fault <= 1'b1;
                    if (serving) begin
                        nv_fail  <= 1'b1;
                        nv_rdata <= 8'd0;
                        nv_ack   <= 1'b1;
                        st       <= ST_RESP_HOLD;
                    end else begin
                        st <= ST_IDLE;
                    end
                end

                ST_READ_WAIT: st <= ST_READ_RESP;

                ST_READ_RESP: begin
                    nv_rdata <= mir_q;
                    nv_fail  <= 1'b0;
                    nv_ack   <= 1'b1;
                    st       <= ST_RESP_HOLD;
                end

                ST_RESP_HOLD: st <= ST_REQ_LOW;

                ST_REQ_LOW: begin
                    if (!nv_req) begin
                        serving <= 1'b0;
                        st      <= ST_IDLE;
                    end
                end

                ST_APPEND_SETUP: begin
                    fill_b <= 2'd0;
                    st     <= ST_APPEND_FILL;
                end

                ST_APPEND_FILL: begin
                    pb_we    <= 1'b1;
                    pb_waddr <= {6'd0, fill_b};
                    pb_wdata <= (fill_b == 2'd0) ? pending_addr :
                                (fill_b == 2'd1) ? pending_data :
                                (fill_b == 2'd2) ? pending_crc[7:0] : pending_crc[15:8];
                    if (fill_b == 2'd3) st <= ST_APPEND_WREN;
                    else fill_b <= fill_b + 2'd1;
                end

                ST_APPEND_WREN: begin
                    x_cmd      <= 8'h06;
                    x_addr     <= 24'd0;
                    x_has_addr <= 1'b0;
                    x_len      <= 11'd0;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_NONE;
                    x_after    <= ST_APPEND_PP;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_APPEND_PP: begin
                    x_cmd       <= 8'h02;
                    x_addr      <= append_addr;
                    x_has_addr  <= 1'b1;
                    x_len       <= 11'd4;
                    x_tx_mode   <= 1'b1;
                    rx_kind     <= RK_NONE;
                    timer_start <= timer;
                    poll_ret    <= ST_APPEND_VERIFY;
                    x_after     <= ST_POLL_REQ;
                    xst         <= X_SELA;
                    st          <= ST_XWAIT;
                end

                ST_POLL_REQ: begin
                    x_cmd      <= 8'h05;
                    x_addr     <= 24'd0;
                    x_has_addr <= 1'b0;
                    x_len      <= 11'd1;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_BYTE;
                    rx_idx     <= 8'd0;
                    x_after    <= ST_POLL_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_POLL_CHK: begin
                    if (status_busy) begin
                        if ((timer - timer_start) >= TIMEOUT) st <= ST_FAIL;
                        else st <= ST_POLL_REQ;
                    end else begin
                        st <= poll_ret;
                    end
                end

                ST_APPEND_VERIFY: begin
                    verify_ok  <= 1'b1;
                    rx_idx     <= 8'd0;
                    pb_raddr   <= 8'd0;
                    rx_kind    <= RK_VERIFY;
                    x_cmd      <= 8'h03;
                    x_addr     <= append_addr;
                    x_has_addr <= 1'b1;
                    x_len      <= 11'd4;
                    x_tx_mode  <= 1'b0;
                    x_after    <= ST_APPEND_VERIFY_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_APPEND_VERIFY_CHK: begin
                    if (!verify_ok) begin
                        st <= ST_FAIL;
                    end else begin
                        mir_we    <= 1'b1;
                        mir_waddr <= pending_addr;
                        mir_wdata <= pending_data;
                        app_slot  <= app_slot + 11'd1;
                        nv_rdata  <= 8'd0;
                        nv_fail   <= 1'b0;
                        nv_ack    <= 1'b1;
                        st        <= ST_RESP_HOLD;
                    end
                end

                ST_CMP_ERASE_WREN: begin
                    x_cmd      <= 8'h06;
                    x_addr     <= 24'd0;
                    x_has_addr <= 1'b0;
                    x_len      <= 11'd0;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_NONE;
                    x_after    <= ST_CMP_ERASE;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_CMP_ERASE: begin
                    x_cmd       <= 8'h20;
                    x_addr      <= cmp_base;
                    x_has_addr  <= 1'b1;
                    x_len       <= 11'd0;
                    x_tx_mode   <= 1'b0;
                    rx_kind     <= RK_NONE;
                    timer_start <= timer;
                    poll_ret    <= ST_CMP_HDR_INIT;
                    x_after     <= ST_POLL_REQ;
                    xst         <= X_SELA;
                    st          <= ST_XWAIT;
                end

                ST_CMP_HDR_INIT: begin
                    fill_idx <= 4'd0;
                    fill_crc <= 16'hFFFF;
                    st       <= ST_CMP_HDR_FILL;
                end

                ST_CMP_HDR_FILL: begin
                    pb_we    <= 1'b1;
                    pb_waddr <= {4'd0, fill_idx};
                    pb_wdata <= hdr_byte_val;
                    if (fill_idx < 4'd8) begin
                        if (fill_idx == 4'd0)
                            fill_crc <= crc16_byte(16'hFFFF, hdr_byte_val);
                        else
                            fill_crc <= crc16_byte(fill_crc, hdr_byte_val);
                    end
                    if (fill_idx == 4'd15) st <= ST_CMP_HDR_WREN;
                    else fill_idx <= fill_idx + 4'd1;
                end

                ST_CMP_HDR_WREN: begin
                    x_cmd      <= 8'h06;
                    x_addr     <= 24'd0;
                    x_has_addr <= 1'b0;
                    x_len      <= 11'd0;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_NONE;
                    x_after    <= ST_CMP_HDR_PP;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_CMP_HDR_PP: begin
                    x_cmd       <= 8'h02;
                    x_addr      <= cmp_base;
                    x_has_addr  <= 1'b1;
                    x_len       <= 11'd16;
                    x_tx_mode   <= 1'b1;
                    rx_kind     <= RK_NONE;
                    timer_start <= timer;
                    poll_ret    <= ST_CMP_HDR_VERIFY;
                    x_after     <= ST_POLL_REQ;
                    xst         <= X_SELA;
                    st          <= ST_XWAIT;
                end

                ST_CMP_HDR_VERIFY: begin
                    verify_ok  <= 1'b1;
                    rx_idx     <= 8'd0;
                    pb_raddr   <= 8'd0;
                    rx_kind    <= RK_VERIFY;
                    x_cmd      <= 8'h03;
                    x_addr     <= cmp_base;
                    x_has_addr <= 1'b1;
                    x_len      <= 11'd16;
                    x_tx_mode  <= 1'b0;
                    x_after    <= ST_CMP_HDR_VERIFY_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_CMP_HDR_VERIFY_CHK: begin
                    if (!verify_ok) begin
                        st <= ST_FAIL;
                    end else begin
                        cmp_chunk <= 3'd0;
                        st        <= ST_CMP_CHUNK_SETUP;
                    end
                end

                ST_CMP_CHUNK_SETUP: begin
                    fill_e   <= 8'd0;
                    fill_ptr <= 9'd0;
                    fill_b   <= 2'd0;
                    case (cmp_chunk)
                        3'd0: begin
                            chunk_off     <= 24'd16;
                            chunk_len     <= 9'd240;
                            chunk_e_start <= 8'd0;
                            chunk_entries <= 7'd60;
                        end
                        3'd1: begin
                            chunk_off     <= 24'd256;
                            chunk_len     <= 9'd256;
                            chunk_e_start <= 8'd60;
                            chunk_entries <= 7'd64;
                        end
                        3'd2: begin
                            chunk_off     <= 24'd512;
                            chunk_len     <= 9'd256;
                            chunk_e_start <= 8'd124;
                            chunk_entries <= 7'd64;
                        end
                        3'd3: begin
                            chunk_off     <= 24'd768;
                            chunk_len     <= 9'd256;
                            chunk_e_start <= 8'd188;
                            chunk_entries <= 7'd64;
                        end
                        default: begin
                            chunk_off     <= 24'd1024;
                            chunk_len     <= 9'd20;
                            chunk_e_start <= 8'd252;
                            chunk_entries <= 7'd4;
                        end
                    endcase
                    st <= ST_CMP_FILL_ADDR;
                end

                ST_CMP_FILL_ADDR: begin
                    fill_addr <= chunk_e_start + {1'b0, fill_e[6:0]};
                    mir_raddr <= chunk_e_start + {1'b0, fill_e[6:0]};
                    st        <= ST_CMP_FILL_WAIT;
                end

                ST_CMP_FILL_WAIT: st <= ST_CMP_FILL_TAKE;

                ST_CMP_FILL_TAKE: begin
                    fill_data  <= mir_q;
                    fill_crc_e <= crc16_pair(fill_addr, mir_q);
                    fill_b     <= 2'd0;
                    st         <= ST_CMP_FILL_WRITE;
                end

                ST_CMP_FILL_WRITE: begin
                    pb_we    <= 1'b1;
                    pb_waddr <= fill_ptr[7:0];
                    pb_wdata <= (fill_b == 2'd0) ? fill_addr :
                                (fill_b == 2'd1) ? fill_data :
                                (fill_b == 2'd2) ? fill_crc_e[7:0] : fill_crc_e[15:8];
                    fill_ptr <= fill_ptr + 9'd1;
                    if (fill_b == 2'd3) begin
                        if (fill_e == {1'b0, chunk_entries} - 8'd1) begin
                            if (cmp_chunk == 3'd4) begin
                                fill_b <= 2'd0;
                                st     <= ST_CMP_COMMIT;
                            end else begin
                                st <= ST_CMP_CHUNK_WREN;
                            end
                        end else begin
                            fill_e <= fill_e + 8'd1;
                            st     <= ST_CMP_FILL_ADDR;
                        end
                    end else begin
                        fill_b <= fill_b + 2'd1;
                    end
                end

                ST_CMP_COMMIT: begin
                    pb_we    <= 1'b1;
                    pb_waddr <= fill_ptr[7:0];
                    pb_wdata <= (fill_b == 2'd0) ? 8'hFE :
                                (fill_b == 2'd1) ? 8'h5A :
                                (fill_b == 2'd2) ? COMMIT_CRC[7:0] : COMMIT_CRC[15:8];
                    fill_ptr <= fill_ptr + 9'd1;
                    if (fill_b == 2'd3) st <= ST_CMP_CHUNK_WREN;
                    else fill_b <= fill_b + 2'd1;
                end

                ST_CMP_CHUNK_WREN: begin
                    x_cmd      <= 8'h06;
                    x_addr     <= 24'd0;
                    x_has_addr <= 1'b0;
                    x_len      <= 11'd0;
                    x_tx_mode  <= 1'b0;
                    rx_kind    <= RK_NONE;
                    x_after    <= ST_CMP_CHUNK_PP;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_CMP_CHUNK_PP: begin
                    x_cmd       <= 8'h02;
                    x_addr      <= cmp_base + chunk_off;
                    x_has_addr  <= 1'b1;
                    x_len       <= {2'b0, chunk_len};
                    x_tx_mode   <= 1'b1;
                    rx_kind     <= RK_NONE;
                    timer_start <= timer;
                    poll_ret    <= ST_CMP_CHUNK_VERIFY;
                    x_after     <= ST_POLL_REQ;
                    xst         <= X_SELA;
                    st          <= ST_XWAIT;
                end

                ST_CMP_CHUNK_VERIFY: begin
                    verify_ok  <= 1'b1;
                    rx_idx     <= 8'd0;
                    pb_raddr   <= 8'd0;
                    rx_kind    <= RK_VERIFY;
                    x_cmd      <= 8'h03;
                    x_addr     <= cmp_base + chunk_off;
                    x_has_addr <= 1'b1;
                    x_len      <= {2'b0, chunk_len};
                    x_tx_mode  <= 1'b0;
                    x_after    <= ST_CMP_CHUNK_VERIFY_CHK;
                    xst        <= X_SELA;
                    st         <= ST_XWAIT;
                end

                ST_CMP_CHUNK_VERIFY_CHK: begin
                    if (!verify_ok) begin
                        st <= ST_FAIL;
                    end else if (cmp_chunk == 3'd4) begin
                        st <= ST_CMP_DONE;
                    end else begin
                        cmp_chunk <= cmp_chunk + 3'd1;
                        st        <= ST_CMP_CHUNK_SETUP;
                    end
                end

                ST_CMP_DONE: begin
                    active   <= cmp_target;
                    act_gen  <= cmp_gen;
                    app_slot <= 11'd257;
                    if (cmp_fresh) st <= ST_READY;
                    else st <= ST_APPEND_SETUP;
                end

                default: st <= ST_IDLE;
            endcase

            // ---- flash transfer engine ---------------------------------------------
            case (xst)
                X_IDLE: ;
                X_SELA: begin
                    spi_sel <= 1'b1;
                    x_wait  <= 3'd4;
                    x_idx   <= 11'd0;
                    xst     <= X_SELW;
                end
                X_SELW: begin
                    if (x_wait == 3'd0) begin
                        x_hdr_sh  <= x_has_addr ? {x_cmd, x_addr} : {x_cmd, 24'd0};
                        x_hdr_len <= x_has_addr ? 3'd4 : 3'd1;
                        x_hidx    <= 3'd0;
                        xst       <= X_HDR_LAUNCH;
                    end else begin
                        x_wait <= x_wait - 3'd1;
                    end
                end
                X_HDR_LAUNCH: begin
                    spi_tx    <= x_hdr_sh[31:24];
                    x_hdr_sh  <= {x_hdr_sh[23:0], 8'h00};
                    spi_start <= 1'b1;
                    xst       <= X_HDR_WAIT;
                end
                X_HDR_WAIT: begin
                    if (spi_done) begin
                        x_hidx <= x_hidx + 3'd1;
                        if (x_hidx + 3'd1 == x_hdr_len) begin
                            if (x_len == 11'd0) begin
                                x_wait <= 3'd4;
                                xst    <= X_END;
                            end else if (x_tx_mode) begin
                                xst <= X_TX_RD;
                            end else begin
                                xst <= X_RX_LAUNCH;
                            end
                        end else begin
                            xst <= X_HDR_LAUNCH;
                        end
                    end
                end
                X_TX_RD: begin
                    pb_raddr <= x_idx[7:0];
                    xst      <= X_TX_Q1;
                end
                X_TX_Q1: xst <= X_TX_Q2;
                X_TX_Q2: begin
                    spi_tx    <= pb_q;
                    spi_start <= 1'b1;
                    xst       <= X_TX_WAIT;
                end
                X_TX_WAIT: begin
                    if (spi_done) begin
                        if (x_idx + 11'd1 == x_len) begin
                            x_wait <= 3'd4;
                            xst    <= X_END;
                        end else begin
                            x_idx <= x_idx + 11'd1;
                            xst   <= X_TX_RD;
                        end
                    end
                end
                X_RX_LAUNCH: begin
                    spi_tx    <= 8'h00;
                    spi_start <= 1'b1;
                    xst       <= X_RX_WAIT;
                end
                X_RX_WAIT: begin
                    if (spi_done) begin
                        x_rx_valid <= 1'b1;
                        x_rx_data  <= spi_rx;
                        x_idx      <= x_idx + 11'd1;
                        if (x_idx + 11'd1 == x_len) begin
                            x_wait <= 3'd4;
                            xst    <= X_END;
                        end else begin
                            xst <= X_RX_LAUNCH;
                        end
                    end
                end
                X_END: begin
                    if (x_wait == 3'd0) begin
                        spi_sel <= 1'b0;
                        x_wait  <= 3'd4;
                        xst     <= X_GAP;
                    end else begin
                        x_wait <= x_wait - 3'd1;
                    end
                end
                X_GAP: begin
                    if (x_wait == 3'd0) begin
                        x_done <= 1'b1;
                        xst    <= X_IDLE;
                    end else begin
                        x_wait <= x_wait - 3'd1;
                    end
                end
                default: xst <= X_IDLE;
            endcase
        end
    end

    wire unused = &{1'b0, spi_busy};
endmodule
