`default_nettype none
// Event timestamping, interval statistics, contract checks, and the rolling
// commitment. Every decision here is a function of the observed pin stream.
module w_core #(
    parameter integer NID   = 16,
    parameter integer NRULE = 4,
    parameter integer DEPTH = 1024,
    parameter integer AW    = 10
) (
    input  wire                clk,
    input  wire                rst,
    input  wire                arm,
    input  wire                ev_strobe,
    input  wire [3:0]          ev_id,
    input  wire [7:0]          ev_tag,

    input  wire [NRULE-1:0]    dl_en,
    input  wire [NRULE*16-1:0] dl_budget,
    input  wire [NRULE*16-1:0] warn_budget,
    input  wire [NRULE-1:0]    ord_en,
    input  wire [3:0]          bal_en,

    output wire                ring_we,
    output wire [AW-1:0]       ring_wa,
    output wire [79:0]         ring_wd,
    output wire [AW-1:0]       wptr,
    input  wire [79:0]         evict_rec,

    output reg  [63:0]         total_events,
    output reg  [63:0]         hash_total,
    output reg  [63:0]         hash_base,
    output reg  [15:0]         order_viol,
    output reg  [15:0]         bal_viol,
    output reg  [31:0]         deadline_viol,
    output reg  [NID*16-1:0]   counts,
    output reg  [NRULE*16-1:0] i_min,
    output reg  [NRULE*16-1:0] i_max,
    output reg  [NRULE*16-1:0] i_viol,
    output reg  [NRULE*16-1:0] i_warn,
    output reg  [63:0]         uptime,
    output wire [15:0]         nest_open,
    output wire                ev_pulse
);
    localparam [63:0] H0     = 64'hCBF2_9CE4_8422_2325;
    localparam [63:0] GOLDEN = 64'h9E37_79B9_7F4A_7C15;

    // Commitment round. Must stay identical to w_fold() in host/witness.c.
    function [63:0] fold(input [63:0] h, input [63:0] x);
        reg [63:0] t;
        begin
            t = h ^ x;
            t = {t[50:0], t[63:51]};
            t = t + GOLDEN;
            t = t ^ (t >> 29);
            fold = t;
        end
    endfunction

    // Payload is captured with the same two-stage latency as the strobe, so a
    // slow edge on any single pin cannot tear the (id, tag) pair.
    reg       s0, s1, s2;
    reg [3:0] i0, i1;
    reg [7:0] t0r, t1r;
    always @(posedge clk) begin
        s0  <= ev_strobe;
        s1  <= s0;
        s2  <= s1;
        i0  <= ev_id;
        i1  <= i0;
        t0r <= ev_tag;
        t1r <= t0r;
    end
    wire ev = s1 & ~s2;
    assign ev_pulse = ev;

    reg [63:0] last  [0:NID-1];
    reg [15:0] depth [0:3];
    reg [1:0]  phase;
    reg [AW-1:0] wptr_r;

    wire [3:0]  eid  = i1;
    wire [7:0]  etag = t1r;
    wire [1:0]  rid  = eid[1:0];
    wire [1:0]  bgrp = eid[2:1];

    wire [15:0] cnt_sel  = counts[eid*16 +: 16];
    wire        first    = (cnt_sel == 16'd0);
    wire [63:0] last_sel = last[eid];
    wire [63:0] d64      = uptime - last_sel;
    wire [15:0] d16      = (|d64[63:16]) ? 16'hFFFF : d64[15:0];

    wire [15:0] budget_sel = dl_budget[rid*16 +: 16];
    wire        past_window = (total_events[63:32] != 32'd0) || (total_events[31:0] >= DEPTH);
    wire        rid_ok     = ~(|eid[3:2]);
    wire        has_dl     = rid_ok && dl_en[rid];
    wire        dl_bad     = has_dl && !first && ((|d64[63:16]) || (d64[15:0] > budget_sel));
    wire [15:0] warn_sel   = warn_budget[rid*16 +: 16];
    wire        warn_bad   = has_dl && !first && ((|d64[63:16]) || (d64[15:0] > warn_sel));

    wire        ord_on  = rid_ok && ord_en[rid];
    wire        ord_bad = ord_on && (eid != {2'b00, phase});

    wire [15:0] dep_sel = depth[bgrp];
    wire        b_on    = (eid < 4'd8) && bal_en[bgrp];
    wire        b_dir   = eid[0];
    wire        bal_bad = b_on && b_dir && (dep_sel == 16'd0);

    wire [3:0]  flags = {bal_bad, ord_bad, dl_bad, first};
    wire [79:0] rec   = {uptime, eid, etag, flags};

    // Two rounds bind the cycle stamp and the payload into one chain.
    wire [63:0] h1 = fold(hash_total, uptime);
    wire [63:0] h2 = fold(h1, {48'd0, eid, etag, flags});
    wire [63:0] hb = fold(fold(hash_base, evict_rec[79:16]),
                          {48'd0, evict_rec[15:12], evict_rec[11:4], evict_rec[3:0]});

    assign ring_we = ev;
    assign ring_wa = wptr_r;
    assign ring_wd = rec;
    assign wptr    = wptr_r;

    assign nest_open = {12'd0, (depth[3] != 16'd0), (depth[2] != 16'd0),
                               (depth[1] != 16'd0), (depth[0] != 16'd0)};

    integer k;
    always @(posedge clk) begin
        if (rst || arm) begin
            total_events  <= 64'd0;
            hash_total    <= H0;
            hash_base     <= H0;
            order_viol    <= 16'd0;
            bal_viol      <= 16'd0;
            deadline_viol <= 32'd0;
            counts        <= {(NID*16){1'b0}};
            i_min         <= {(NRULE*16){1'b1}};
            i_max         <= {(NRULE*16){1'b0}};
            i_viol        <= {(NRULE*16){1'b0}};
            i_warn        <= {(NRULE*16){1'b0}};
            uptime        <= 64'd0;
            phase         <= 2'd0;
            wptr_r        <= {AW{1'b0}};
            for (k = 0; k < NID; k = k + 1) last[k] <= 64'd0;
            for (k = 0; k < 4; k = k + 1) depth[k] <= 16'd0;
        end else begin
            uptime <= uptime + 64'd1;
            if (ev) begin
                total_events <= total_events + 64'd1;
                hash_total   <= h2;
                // The first eviction at n == DEPTH starts the base chain.
                if (past_window) hash_base <= hb;
                wptr_r       <= wptr_r + {{(AW-1){1'b0}}, 1'b1};

                if (cnt_sel != 16'hFFFF) counts[eid*16 +: 16] <= cnt_sel + 16'd1;

                if (rid_ok) begin
                    if (!first) begin
                        if (d16 < i_min[rid*16 +: 16]) i_min[rid*16 +: 16] <= d16;
                        if (d16 > i_max[rid*16 +: 16]) i_max[rid*16 +: 16] <= d16;
                    end
                    if (dl_bad) i_viol[rid*16 +: 16] <= i_viol[rid*16 +: 16] + 16'd1;
                    if (warn_bad && i_warn[rid*16 +: 16] != 16'hFFFF)
                        i_warn[rid*16 +: 16] <= i_warn[rid*16 +: 16] + 16'd1;
                end

                if (dl_bad) deadline_viol <= deadline_viol + 32'd1;

                if (ord_bad) begin
                    order_viol <= order_viol + 16'd1;
                    phase      <= eid[1:0] + 2'd1;
                end else if (ord_on) begin
                    phase <= phase + 2'd1;
                end

                if (b_on && !b_dir) begin
                    if (dep_sel != 16'hFFFF) depth[bgrp] <= dep_sel + 16'd1;
                end else if (b_on && b_dir) begin
                    if (dep_sel != 16'd0) depth[bgrp] <= dep_sel - 16'd1;
                    else bal_viol <= bal_viol + 16'd1;
                end

                last[eid] <= uptime;
            end
        end
    end
endmodule
`default_nettype wire
