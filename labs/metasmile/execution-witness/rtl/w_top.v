`default_nettype none
// Observer top: capture, commitment, and the request/response link.
// Contract parameters are part of the bitstream, not of the host tool.
module w_top #(
    parameter integer CLK_HZ = 25_000_000,   // iCESugar Pro oscillator on P6
    parameter integer BAUD   = 115_200,
    parameter integer DEPTH  = 1024,
    parameter integer AW     = 10,
    parameter [3:0]   DL_EN  = 4'b1010,
    parameter [63:0]  DL_BUD = {16'd8000, 16'd0, 16'd2000, 16'd0},
    parameter [63:0]  WARN_BUD = {16'd4800, 16'd0, 16'd1200, 16'd0},
    parameter [3:0]   ORD_EN = 4'b1111,
    parameter [3:0]   BAL_EN = 4'b0011,
    // Event injector, off in the shipped bitstream. A board with no external
    // driver uses it to exercise capture, ring, chain, and dump on silicon;
    // it proves the datapath, never the pins.
    parameter integer SELFTEST = 0,
    parameter integer SELFTEST_EVENTS = 1200
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       ev_strobe,
    input  wire [3:0] ev_id,
    input  wire [7:0] ev_tag,
    input  wire       uart_rxd,
    output wire       uart_txd,
    output wire       led0,
    output wire       led1,
    output wire       led2
);
    localparam integer DIV     = (CLK_HZ + (BAUD / 2)) / BAUD;
    localparam [31:0]  DEPTH32 = DEPTH;
    localparam [31:0]  GEN_LAST = SELFTEST_EVENTS;

    wire rst = ~rst_n;
    reg  arm_w;

    // ---- event source -------------------------------------------------
    // The injector exists only in a self-test build: one event every 200
    // cycles after arm, phases 0 to 3 in order, tags counting loops, stopping
    // at SELFTEST_EVENTS. The cadence keeps every interval inside the declared
    // budgets, so a mismatch is a fault and not jitter.
    wire       obs_strobe;
    wire [3:0] obs_id;
    wire [7:0] obs_tag;

    generate
    if (SELFTEST != 0) begin : g_inject
        reg        gen_started, gen_strobe;
        reg [3:0]  gen_out_id;
        reg [7:0]  gen_out_tag;
        reg [1:0]  gen_phase;
        reg [7:0]  gen_tag;
        reg [31:0] gen_count;
        reg [7:0]  gen_pace;

        always @(posedge clk) begin
            if (rst) begin
                gen_started <= 1'b0;
                gen_strobe  <= 1'b0;
                gen_out_id  <= 4'd0;
                gen_out_tag <= 8'd0;
                gen_phase   <= 2'd0;
                gen_tag     <= 8'd0;
                gen_count   <= 32'd0;
                gen_pace    <= 8'd0;
            end else begin
                gen_strobe <= 1'b0;
                if (arm_w) begin
                    gen_started <= 1'b1;
                    gen_count   <= 32'd0;
                    gen_phase   <= 2'd0;
                    gen_tag     <= 8'd0;
                    gen_pace    <= 8'd0;
                end else if (gen_started && gen_count != GEN_LAST) begin
                    if (gen_pace == 8'd0) begin
                        gen_pace    <= 8'd199;
                        gen_strobe  <= 1'b1;
                        // The payload is latched with the strobe, or the core
                        // samples the next event's phase.
                        gen_out_id  <= {2'b00, gen_phase};
                        gen_out_tag <= gen_tag;
                        gen_count   <= gen_count + 32'd1;
                        gen_phase   <= gen_phase + 2'd1;
                        if (gen_phase == 2'd3) gen_tag <= gen_tag + 8'd1;
                    end else begin
                        gen_pace <= gen_pace - 8'd1;
                    end
                end
            end
        end

        assign obs_strobe = gen_strobe;
        assign obs_id     = gen_out_id;
        assign obs_tag    = gen_out_tag;
    end else begin : g_pins
        assign obs_strobe = ev_strobe;
        assign obs_id     = ev_id;
        assign obs_tag    = ev_tag;
    end
    endgenerate

    // ---- observer core ------------------------------------------------
    wire [AW-1:0] wptr, ring_wa;
    wire          ring_we;
    wire [79:0]   ring_wd, ring_evict, ring_dump;
    wire [63:0]   total_events, hash_total, hash_base, uptime;
    wire [15:0]   order_viol, bal_viol, nest_open;
    wire [31:0]   deadline_viol;
    wire [255:0]  counts;
    wire [63:0]   i_min, i_max, i_viol, i_warn;
    wire          ev_pulse;
    reg  [AW-1:0] d_addr;

    w_core #(.NID(16), .NRULE(4), .DEPTH(DEPTH), .AW(AW)) core (
        .clk(clk), .rst(rst), .arm(arm_w),
        .ev_strobe(obs_strobe), .ev_id(obs_id), .ev_tag(obs_tag),
        .dl_en(DL_EN), .dl_budget(DL_BUD), .warn_budget(WARN_BUD),
        .ord_en(ORD_EN), .bal_en(BAL_EN),
        .ring_we(ring_we), .ring_wa(ring_wa), .ring_wd(ring_wd),
        .wptr(wptr), .evict_rec(ring_evict),
        .total_events(total_events), .hash_total(hash_total), .hash_base(hash_base),
        .order_viol(order_viol), .bal_viol(bal_viol), .deadline_viol(deadline_viol),
        .counts(counts), .i_min(i_min), .i_max(i_max), .i_viol(i_viol), .i_warn(i_warn),
        .uptime(uptime), .nest_open(nest_open), .ev_pulse(ev_pulse)
    );

    w_ring #(.DEPTH(DEPTH), .W(80), .AW(AW)) ring (
        .clk(clk), .we(ring_we), .waddr(ring_wa), .wdata(ring_wd),
        .raddr_a(wptr), .rdata_a(ring_evict),
        .raddr_b(d_addr), .rdata_b(ring_dump)
    );

    // ---- report snapshot ----------------------------------------------
    reg [63:0] s_total, s_hash, s_base, s_uptime;
    reg [63:0] s_imin, s_imax, s_iviol, s_iwarn;
    reg [31:0] s_head, s_len, s_dlv, s_crc;
    reg [15:0] s_ordv, s_balv, s_nest;
    reg [255:0] s_cnt;

    function [63:0] rword(input [4:0] wi);
        begin
            case (wi)
            5'd0:  rword = {8'h00, 8'h00, 8'h00, 8'h01, 8'h4E, 8'h54, 8'h31, 8'h57};
            5'd1:  rword = s_total;
            5'd2:  rword = s_hash;
            5'd3:  rword = s_base;
            5'd4:  rword = {s_len, s_head};
            5'd5:  rword = {16'h0, s_nest, s_balv, s_ordv};
            5'd6:  rword = {32'h0, s_dlv};
            5'd7:  rword = s_uptime;
            5'd8:  rword = s_cnt[63:0];
            5'd9:  rword = s_cnt[127:64];
            5'd10: rword = s_cnt[191:128];
            5'd11: rword = s_cnt[255:192];
            5'd12: rword = {s_iwarn[15:0],  s_iviol[15:0],  s_imax[15:0],  s_imin[15:0]};
            5'd13: rword = {s_iwarn[31:16], s_iviol[31:16], s_imax[31:16], s_imin[31:16]};
            5'd14: rword = {s_iwarn[47:32], s_iviol[47:32], s_imax[47:32], s_imin[47:32]};
            5'd15: rword = {s_iwarn[63:48], s_iviol[63:48], s_imax[63:48], s_imin[63:48]};
            5'd16: rword = DL_BUD;
            5'd17: rword = {40'h0, {4'h0, ORD_EN}, {4'h0, BAL_EN}, {4'h0, DL_EN}};
            5'd18: rword = WARN_BUD;
            5'd19: rword = {32'h0, s_crc};
            default: rword = 64'h0;
            endcase
        end
    endfunction

    function [7:0] rbyte(input [7:0] i);
        reg [63:0] w;
        begin
            w = rword(i[7:3]);
            rbyte = w[{i[2:0], 3'b000} +: 8];
        end
    endfunction

    // 80-bit record -> 10 wire bytes.
    function [7:0] wrec_byte(input [3:0] b, input [79:0] r);
        begin
            case (b)
            4'd0: wrec_byte = r[23:16];
            4'd1: wrec_byte = r[31:24];
            4'd2: wrec_byte = r[39:32];
            4'd3: wrec_byte = r[47:40];
            4'd4: wrec_byte = r[55:48];
            4'd5: wrec_byte = r[63:56];
            4'd6: wrec_byte = r[71:64];
            4'd7: wrec_byte = r[79:72];
            4'd8: wrec_byte = {r[3:0], r[15:12]};
            4'd9: wrec_byte = r[11:4];
            default: wrec_byte = 8'h00;
            endcase
        end
    endfunction

    reg [15:0] d_count, d_j;

    function [7:0] dhdr_byte(input [1:0] n);
        begin
            case (n)
            2'd0: dhdr_byte = 8'h44;
            2'd1: dhdr_byte = 8'h01;
            2'd2: dhdr_byte = d_count[15:8];
            2'd3: dhdr_byte = d_count[7:0];
            endcase
        end
    endfunction

    // ---- transport ----------------------------------------------------
    wire [7:0] rx_data;
    wire       rx_valid;

    w_uart_rx #(.DIV(DIV)) urx (
        .clk(clk), .rst(rst), .rxd(uart_rxd),
        .data(rx_data), .valid(rx_valid)
    );

    reg        tx_have;
    reg [7:0]  tx_byte;
    wire       tx_busy;
    wire       tx_fire = tx_have & ~tx_busy;

    w_uart_tx #(.DIV(DIV)) utx (
        .clk(clk), .rst(rst), .data(tx_byte), .send(tx_fire),
        .busy(tx_busy), .txd(uart_txd)
    );

    // ---- command / stream state machine -------------------------------
    localparam [3:0] T_IDLE  = 4'd0,
                     T_DARG  = 4'd1,
                     T_PRE   = 4'd2,
                     T_RPT   = 4'd3,
                     T_DHDR  = 4'd4,
                     T_DBODY = 4'd5,
                     T_DCRC  = 4'd6;

    reg [3:0]  state;
    reg [7:0]  idx;
    reg [31:0] crc_r;
    reg [31:0] d_crc;
    reg [3:0]  arg_n;
    reg [31:0] arg;
    reg [3:0]  d_byte;
    reg [1:0]  d_wait, d_hdr;
    reg        d_loaded;
    reg [79:0] drec;
    reg        act;

    wire [31:0] arg_next = {arg[23:0], rx_data};
    wire [15:0] cnt_req  = arg_next[15:0];

    reg  [7:0]  crc_byte;
    wire [31:0] crc_next;
    w_crc32 crc_unit (.crc_in(crc_r), .byte_in(crc_byte), .crc_out(crc_next));

    always @* begin
        case (state)
        T_PRE:   crc_byte = rbyte(idx);
        T_DHDR:  crc_byte = dhdr_byte(d_hdr);
        T_DBODY: crc_byte = wrec_byte(d_byte, drec);
        default: crc_byte = 8'h00;
        endcase
    end

    wire [7:0] rpt_byte = (idx < 8'd152) ? rbyte(idx)
                        : ((idx < 8'd156) ? s_crc[{idx[1:0], 3'b000} +: 8] : 8'h00);

    always @(posedge clk) begin
        if (rst) begin
            state    <= T_IDLE;
            idx      <= 8'd0;
            crc_r    <= 32'hFFFF_FFFF;
            d_crc    <= 32'hFFFF_FFFF;
            arm_w    <= 1'b0;
            tx_have  <= 1'b0;
            tx_byte  <= 8'h00;
            arg_n    <= 4'd0;
            arg      <= 32'd0;
            d_addr   <= {AW{1'b0}};
            d_count  <= 16'd0;
            d_j      <= 16'd0;
            d_byte   <= 4'd0;
            d_wait   <= 2'd0;
            d_hdr    <= 2'd0;
            d_loaded <= 1'b0;
            drec     <= 80'd0;
            act      <= 1'b0;
            s_total  <= 64'd0;
            s_hash   <= 64'd0;
            s_base   <= 64'd0;
            s_uptime <= 64'd0;
            s_imin   <= 64'd0;
            s_imax   <= 64'd0;
            s_iviol  <= 64'd0;
            s_iwarn  <= 64'd0;
            s_head   <= 32'd0;
            s_len    <= 32'd0;
            s_dlv    <= 32'd0;
            s_crc    <= 32'd0;
            s_ordv   <= 16'd0;
            s_balv   <= 16'd0;
            s_nest   <= 16'd0;
            s_cnt    <= 256'd0;
        end else begin
            arm_w <= 1'b0;
            if (tx_fire) tx_have <= 1'b0;
            if (ev_pulse) act <= ~act;

            case (state)
            T_IDLE: begin
                if (rx_valid && !tx_have) begin
                    case (rx_data)
                    8'h50: begin
                        s_total  <= total_events;
                        s_hash   <= hash_total;
                        s_base   <= hash_base;
                        s_uptime <= uptime;
                        s_head   <= {{(32-AW){1'b0}}, wptr};
                        s_len    <= (total_events[63:32] != 32'd0 || total_events[31:0] >= DEPTH) ? DEPTH32 : total_events[31:0];
                        s_ordv   <= order_viol;
                        s_balv   <= bal_viol;
                        s_nest   <= nest_open;
                        s_dlv    <= deadline_viol;
                        s_cnt    <= counts;
                        s_imin   <= i_min;
                        s_imax   <= i_max;
                        s_iviol  <= i_viol;
                        s_iwarn  <= i_warn;
                        idx      <= 8'd0;
                        crc_r    <= 32'hFFFF_FFFF;
                        state    <= T_PRE;
                    end
                    8'h41: begin
                        arm_w   <= 1'b1;
                        tx_byte <= 8'h06;
                        tx_have <= 1'b1;
                    end
                    8'h52: begin
                        arg_n <= 4'd0;
                        state <= T_DARG;
                    end
                    default: begin
                        tx_byte <= 8'h15;
                        tx_have <= 1'b1;
                    end
                    endcase
                end
            end

            T_DARG: begin
                if (rx_valid) begin
                    arg <= arg_next;
                    if (arg_n == 4'd3) begin
                        d_count  <= (cnt_req > DEPTH32[15:0]) ? DEPTH32[15:0] : cnt_req;
                        d_addr   <= arg_next[16 +: AW];
                        d_j      <= 16'd0;
                        d_wait   <= 2'd2;
                        d_loaded <= 1'b0;
                        d_hdr    <= 2'd0;
                        crc_r    <= 32'hFFFF_FFFF;
                        if (cnt_req == 16'd0) begin
                            tx_byte <= 8'h15;
                            tx_have <= 1'b1;
                            state   <= T_IDLE;
                        end else begin
                            state <= T_DHDR;
                        end
                    end else begin
                        arg_n <= arg_n + 4'd1;
                    end
                end
            end

            T_PRE: begin
                crc_r <= crc_next;
                if (idx == 8'd151) begin
                    s_crc <= ~crc_next;
                    idx   <= 8'd0;
                    state <= T_RPT;
                end else begin
                    idx <= idx + 8'd1;
                end
            end

            T_RPT: begin
                if (!tx_have) begin
                    tx_byte <= rpt_byte;
                    tx_have <= 1'b1;
                    if (idx == 8'd159) begin
                        idx   <= 8'd0;
                        state <= T_IDLE;
                    end else begin
                        idx <= idx + 8'd1;
                    end
                end
            end

            T_DHDR: begin
                if (!tx_have) begin
                    tx_byte <= dhdr_byte(d_hdr);
                    tx_have <= 1'b1;
                    crc_r   <= crc_next;
                    if (d_hdr == 2'd3) begin
                        d_hdr <= 2'd0;
                        state <= T_DBODY;
                    end else begin
                        d_hdr <= d_hdr + 2'd1;
                    end
                end
            end

            T_DBODY: begin
                if (!d_loaded) begin
                    if (d_wait != 2'd0) begin
                        d_wait <= d_wait - 2'd1;
                    end else begin
                        drec     <= ring_dump;
                        d_loaded <= 1'b1;
                        d_byte   <= 4'd0;
                    end
                end else if (!tx_have) begin
                    tx_byte <= wrec_byte(d_byte, drec);
                    tx_have <= 1'b1;
                    crc_r   <= crc_next;
                    if (d_byte == 4'd9) begin
                        d_loaded <= 1'b0;
                        d_crc    <= ~crc_next;
                        if (d_j + 16'd1 == d_count) begin
                            d_hdr <= 2'd0;
                            state <= T_DCRC;
                        end else begin
                            d_j    <= d_j + 16'd1;
                            d_addr <= d_addr + {{(AW-1){1'b0}}, 1'b1};
                            d_wait <= 2'd2;
                        end
                    end else begin
                        d_byte <= d_byte + 4'd1;
                    end
                end
            end

            T_DCRC: begin
                if (!tx_have) begin
                    tx_byte <= d_crc[{d_hdr[1:0], 3'b000} +: 8];
                    tx_have <= 1'b1;
                    if (d_hdr == 2'd3) begin
                        d_hdr <= 2'd0;
                        state <= T_IDLE;
                    end else begin
                        d_hdr <= d_hdr + 2'd1;
                    end
                end
            end

            default: state <= T_IDLE;
            endcase
        end
    end

    assign led0 = (state != T_IDLE);
    assign led1 = act;
    assign led2 = (order_viol != 16'd0) || (bal_viol != 16'd0) || (deadline_viol != 32'd0);
endmodule
`default_nettype wire
