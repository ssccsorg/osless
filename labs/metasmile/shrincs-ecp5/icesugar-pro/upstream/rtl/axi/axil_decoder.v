// Brought in as source from the Blitz card's project (its rtl/axil/axil_decoder.v, 2026-12-07),
// unchanged below this note. Its comments speak of that project's own documents, work
// packages and review rounds (AXIL-FABRIC.md, "WP" numbers, "tranches", a "fix round", other
// modules such as fram_axil): none of those is in this repository.
// axil_decoder.v -- the shell AXI-Lite address decoder. ONE job: route the
// transport bridge's single AXI4-Lite master port to N master faces by
// INCLUSIVE byte-address window (LO/HI, flat, LSW = port 0; overlapping
// windows legal, HIGHEST index wins -- the carve-out idiom), answering
// every unclaimed address itself with a registered DECERR + 0 default
// completer. Spec of record: docs/AXIL-FABRIC.md section 3 WP6; the
// section-2 fabric conventions are binding (single outstanding per
// channel, registered responses, AW+W accepted only together AT THE
// SLAVE FACE, addresses word-granular fabric-wide). Split-accept
// amendment (stream/mailbox tranche 2026-07-27): a DOWNSTREAM slave may
// take AW and W in different cycles (the vendored shim's W_IDLE/W_DATA
// idiom) -- per-channel accept latches defer the slave-face handshake
// until both have landed; same-cycle slaves are bit-identical.
//
//   - Master faces FLATTEN with BROADCAST payloads: m_awaddr/m_wdata/
//     m_wstrb/m_araddr are shared across ports; per-port valids gate the
//     one-hot select; readies mux back from the selected port; m_bready/
//     m_rready broadcast (only the selected port can have a response
//     pending).
//   - Master-face addresses are PAGE-RELATIVE: the selected port sees
//     s_addr - LO[port]; addr[1:0] passes through (word granularity is
//     the banks' rule, section 2).
//   - W follows AW's select (the AW+W-same-cycle contract makes W's
//     address implicit). The READ select latches at AR accept to route
//     R; the WRITE select at AW/W accept to route B. One outstanding per
//     channel (upstream guarantee) means one latch each.
//   - Per-port valids are additionally gated by the decoder's own
//     response-channel free condition (bfree/rfree). Without it a bank
//     on an idle port could accept AW/W/AR while the decoder still holds
//     an unconsumed B/R from a PREVIOUS port -- the decoder must stay
//     handshake-correct, not cycle-scheduled.
//   - Response valids are ROUTED from the selected port (m_rvalid/
//     m_bvalid muxed by the latched select), NEVER synthesized at
//     accept+1: fram_axil's read is a fixed 2-cycle pipe (WP4) and any
//     multi-cycle slave must answer through the decoder uncorrupted. The
//     decoder tracks only the outstanding state (one pending bit + one
//     latched select per channel); the DEFAULT COMPLETER alone keeps its
//     own registered 1-cycle response. (Fix round, checker finding 1:
//     the synthesized accept+1 rvalid completed every FRAM read with
//     stale data.)
//   - Unclaimed address -> internal default completer: DECERR + rdata 0,
//     registered 1-cycle response, section-2 handshake idiom.
//   - Slave error responses pass through UNTOUCHED (SLVERR from an RO
//     bank write, DECERR from in-page past-N): flattening toward the
//     host is the transport bridge's job, not the fabric's.
//   - Reset: handshake/select state only.

module axil_decoder #(
    parameter N = 3,                        // number of master ports
    parameter AW = 16,                      // byte-address width
    parameter [N*AW-1:0] LO = {N*AW{1'b0}}, // per-port window base (LSW = port 0)
    parameter [N*AW-1:0] HI = {N*AW{1'b0}}  // per-port window top, INCLUSIVE
) (
    input  wire           clk,
    input  wire           rst_n,

    // slave face (driven by the transport bridge's m_axil master)
    input  wire [AW-1:0]  s_axi_awaddr,
    input  wire           s_axi_awvalid,
    output wire           s_axi_awready,
    input  wire [31:0]    s_axi_wdata,
    input  wire [3:0]     s_axi_wstrb,
    input  wire           s_axi_wvalid,
    output wire           s_axi_wready,
    output wire [1:0]     s_axi_bresp,
    output wire           s_axi_bvalid,
    input  wire           s_axi_bready,

    input  wire [AW-1:0]  s_axi_araddr,
    input  wire           s_axi_arvalid,
    output wire           s_axi_arready,
    output wire [31:0]    s_axi_rdata,
    output wire [1:0]     s_axi_rresp,
    output wire           s_axi_rvalid,
    input  wire           s_axi_rready,

    // master faces: broadcast payloads, per-port valids/readies
    output wire [AW-1:0]   m_awaddr,
    output wire [N-1:0]   m_awvalid,
    input  wire [N-1:0]   m_awready,
    output wire [31:0]    m_wdata,
    output wire [3:0]     m_wstrb,
    output wire [N-1:0]   m_wvalid,
    input  wire [N-1:0]   m_wready,
    input  wire [2*N-1:0] m_bresp,
    input  wire [N-1:0]   m_bvalid,
    output wire           m_bready,

    output wire [AW-1:0]   m_araddr,
    output wire [N-1:0]   m_arvalid,
    input  wire [N-1:0]   m_arready,
    input  wire [32*N-1:0] m_rdata,
    input  wire [2*N-1:0]  m_rresp,
    input  wire [N-1:0]    m_rvalid,
    output wire            m_rready
);

    localparam [1:0] RESP_DECERR = 2'b11;

    integer k;

    // ---- combinational one-hot window selects. Overlapping windows are
    // LEGAL since the FRAM-tranche carve-out amendment (2026-07-27): the
    // HIGHEST-index matching entry wins -- later table entries carve out
    // of earlier ones (the interleaved-register idiom: a 1-word window
    // over a page routed elsewhere; each entry still subtracts its OWN
    // LO, so carve-out targets see address 0). With a disjoint table the
    // priority mask is inert and behavior is bit-identical to the
    // pre-amendment decoder. wsel/rsel are one-hot BY CONSTRUCTION. ----
    wire [N-1:0] whit;
    wire [N-1:0] rhit;
    wire [N-1:0] wsel;
    wire [N-1:0] rsel;
    genvar g;
    generate
        for (g = 0; g < N; g = g + 1) begin : g_sel
            // the LO compare folds away at elaboration when a window
            // starts at 0 (a legal table entry: the sens tranche uses
            // LO=0 so page-relative == absolute) -- an unconditional
            // `addr >= 0` is constant-true on unsigned and trips the
            // UNSIGNED lint; the generate-if keeps -Wall clean with
            // zero waivers
            if (LO[g*AW +: AW] == {AW{1'b0}}) begin : g_lo0
                assign whit[g] = (s_axi_awaddr <= HI[g*AW +: AW]);
                assign rhit[g] = (s_axi_araddr <= HI[g*AW +: AW]);
            end else begin : g_lon
                assign whit[g] = (s_axi_awaddr >= LO[g*AW +: AW]) &&
                                 (s_axi_awaddr <= HI[g*AW +: AW]);
                assign rhit[g] = (s_axi_araddr >= LO[g*AW +: AW]) &&
                                 (s_axi_araddr <= HI[g*AW +: AW]);
            end
            // carve-out priority mask (one-hot by construction)
            if (g == N-1) begin : g_pri_top
                assign wsel[g] = whit[g];
                assign rsel[g] = rhit[g];
            end else begin : g_pri
                assign wsel[g] = whit[g] & ~(|whit[N-1:g+1]);
                assign rsel[g] = rhit[g] & ~(|rhit[N-1:g+1]);
            end
        end
    endgenerate
    wire wclaimed = |wsel;
    wire rclaimed = |rsel;

    // ---- page-relative broadcast addresses: subtract the selected
    // port's LO; addr[1:0] passes through untouched --------------------
    reg [AW-1:0] aw_lo;
    reg [AW-1:0] ar_lo;
    always @* begin
        aw_lo = {AW{1'b0}};
        ar_lo = {AW{1'b0}};
        for (k = 0; k < N; k = k + 1) begin
            if (wsel[k]) aw_lo = LO[k*AW +: AW];
            if (rsel[k]) ar_lo = LO[k*AW +: AW];
        end
    end
    assign m_awaddr = s_axi_awaddr - aw_lo;
    assign m_araddr = s_axi_araddr - ar_lo;
    assign m_wdata  = s_axi_wdata;
    assign m_wstrb  = s_axi_wstrb;

    // ---- outstanding-transaction state: one pending bit + one latched
    // select per channel. Response valids/payloads are ROUTED from the
    // selected port; only the default completer synthesizes a response
    // (its own registered 1-cycle valid). The pending bit holds the
    // channel busy until the response COMPLETES, so a multi-cycle slave
    // (fram's 2-cycle read) can never be overrun.
    reg [N-1:0] bsel_q;
    reg         bdef_q;
    reg         bvalid_def_q;
    reg         wr_pending;
    reg [N-1:0] rsel_q;
    reg         rdef_q;
    reg         rvalid_def_q;
    reg         rd_pending;

    // ---- write channel --------------------------------------------------
    // bfree = the section-2 "B free" condition: no write outstanding, or
    // its response completes this cycle. AW and W are presented to the
    // selected slave only when B is free, and the SLAVE FACE accepts them
    // only together -- but the selected slave may take AW and W in
    // DIFFERENT cycles (split-accept amendment, stream/mailbox tranche
    // 2026-07-27: the vendored shim takes AW in W_IDLE and W in W_DATA;
    // the wave-1 banks accept same-cycle, for which the aw_tkn/w_tkn
    // latches below never observably set and behavior is bit-identical
    // to the pre-amendment decoder). The upstream master (the transport
    // bridge) holds valids and payloads stable until the slave-face
    // accept -- AXI stability -- so the broadcast payloads need no
    // capture registers and same-cycle slaves see zero added latency.
    // Unclaimed -> the default completer accepts immediately.
    wire bfree = !wr_pending || (s_axi_bvalid && s_axi_bready);

    reg aw_tkn, w_tkn;                  // per-channel accept latches for a
                                        // split-accept slave (one write
                                        // outstanding -> one latch each)

    generate
        for (g = 0; g < N; g = g + 1) begin : g_wgate
            assign m_awvalid[g] = s_axi_awvalid && wsel[g] && bfree && !aw_tkn;
            assign m_wvalid[g]  = s_axi_wvalid  && wsel[g] && bfree && !w_tkn;
        end
    endgenerate

    reg awready_sel;
    reg wready_sel;
    always @* begin
        awready_sel = 1'b0;
        wready_sel  = 1'b0;
        for (k = 0; k < N; k = k + 1) begin
            if (wsel[k]) begin
                awready_sel = m_awready[k];
                wready_sel  = m_wready[k];
            end
        end
    end

    // per-channel accept events toward the selected slave
    wire aw_take = s_axi_awvalid && wclaimed && bfree && !aw_tkn && awready_sel;
    wire w_take  = s_axi_wvalid  && wclaimed && bfree && !w_tkn  && wready_sel;

    wire wr_go = s_axi_awvalid && s_axi_wvalid && bfree &&
                 (wclaimed ? ((aw_tkn || aw_take) && (w_tkn || w_take))
                           : 1'b1);
    assign s_axi_awready = wr_go;
    assign s_axi_wready  = wr_go;
    // orphan-response drain (F1 fix, 2026-08-03): a sub-slave on the
    // POR tier can hold a response across THIS module's seam reset
    // (blitz_base two-tier split) or complete a long op (flashport
    // erase) after it. The routing mux already hides such a response
    // from the host (bsel_q/rsel_q cleared); without a drain it wedges
    // that port (its next-op ready stays low) or rotates responses.
    // Drain rule: whenever the channel has NO claimed op outstanding,
    // broadcast-accept -- it can never collide with a routed response
    // (wr/rd_pending gate), and ports drop at most one held response.
    assign m_bready      = s_axi_bready | ~wr_pending;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_tkn <= 1'b0; w_tkn <= 1'b0;
        end else if (wr_go) begin
            aw_tkn <= 1'b0; w_tkn <= 1'b0;
        end else begin
            if (aw_take) aw_tkn <= 1'b1;
            if (w_take)  w_tkn  <= 1'b1;
        end
    end

    // write state: latch the select at the AW/W accept (the default
    // completer's own valid rises one cycle later); on completion clear
    // only the pending bit and the completer valid -- the select/def
    // latches HOLD until the next accept, so the payload mux keeps
    // presenting the last response after the handshake, the same
    // registered payload-hold idiom the banks themselves follow
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_pending   <= 1'b0;
            bsel_q       <= {N{1'b0}};
            bdef_q       <= 1'b0;
            bvalid_def_q <= 1'b0;
        end else begin
            if (wr_go) begin
                wr_pending   <= 1'b1;
                bsel_q       <= wsel;
                bdef_q       <= !wclaimed;
                bvalid_def_q <= !wclaimed;
            end else if (s_axi_bvalid && s_axi_bready) begin
                wr_pending   <= 1'b0;
                bvalid_def_q <= 1'b0;
            end
        end
    end

    // B valid ROUTED from the selected port; the default completer alone
    // synthesizes its own
    reg bvalid_sel;
    always @* begin
        bvalid_sel = 1'b0;
        for (k = 0; k < N; k = k + 1)
            if (bsel_q[k]) bvalid_sel = m_bvalid[k];
    end
    assign s_axi_bvalid = bdef_q ? bvalid_def_q : bvalid_sel;

    // B payload: the selected bank holds its bresp stable until bready,
    // so a combinational mux is stable for the whole response; the
    // default completer's answer is DECERR.
    reg [1:0] bresp_sel;
    always @* begin
        bresp_sel = RESP_DECERR;
        for (k = 0; k < N; k = k + 1)
            if (bsel_q[k]) bresp_sel = m_bresp[k*2 +: 2];
    end
    assign s_axi_bresp = bdef_q ? RESP_DECERR : bresp_sel;

    // ---- read channel ---------------------------------------------------
    // rfree = the section-2 arready idiom extended to multi-cycle slaves:
    // no read outstanding, or the pending R completes this cycle. Claimed
    // ARs additionally need the selected bank's arready; unclaimed ARs are
    // answered by the default completer.
    wire rfree = !rd_pending || (s_axi_rvalid && s_axi_rready);

    generate
        for (g = 0; g < N; g = g + 1) begin : g_rgate
            assign m_arvalid[g] = s_axi_arvalid && rsel[g] && rfree;
        end
    endgenerate

    reg arready_sel;
    always @* begin
        arready_sel = 1'b0;
        for (k = 0; k < N; k = k + 1)
            if (rsel[k]) arready_sel = m_arready[k];
    end

    assign s_axi_arready = rfree && (rclaimed ? arready_sel : 1'b1);
    wire ar_fire = s_axi_arvalid && s_axi_arready;
    // read-side orphan drain: the write-side rule's twin (see above)
    assign m_rready = s_axi_rready | ~rd_pending;

    // read state: latch the select at the AR accept (the default
    // completer's own valid rises one cycle later); on completion clear
    // only the pending bit and the completer valid -- the select/def
    // latches HOLD until the next accept (payload-hold idiom, as on the
    // write side)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_pending   <= 1'b0;
            rsel_q       <= {N{1'b0}};
            rdef_q       <= 1'b0;
            rvalid_def_q <= 1'b0;
        end else begin
            if (ar_fire) begin
                rd_pending   <= 1'b1;
                rsel_q       <= rsel;
                rdef_q       <= !rclaimed;
                rvalid_def_q <= !rclaimed;
            end else if (s_axi_rvalid && s_axi_rready) begin
                rd_pending   <= 1'b0;
                rvalid_def_q <= 1'b0;
            end
        end
    end

    // R valid ROUTED from the selected port; the default completer alone
    // synthesizes its own
    reg rvalid_sel;
    always @* begin
        rvalid_sel = 1'b0;
        for (k = 0; k < N; k = k + 1)
            if (rsel_q[k]) rvalid_sel = m_rvalid[k];
    end
    assign s_axi_rvalid = rdef_q ? rvalid_def_q : rvalid_sel;

    // R payload: combinational mux of the selected bank's held rdata/
    // rresp; the default completer answers DECERR + 0.
    reg [31:0] rdata_sel;
    reg [1:0]  rresp_sel;
    always @* begin
        rdata_sel = 32'h0000_0000;
        rresp_sel = RESP_DECERR;
        for (k = 0; k < N; k = k + 1) begin
            if (rsel_q[k]) begin
                rdata_sel = m_rdata[k*32 +: 32];
                rresp_sel = m_rresp[k*2 +: 2];
            end
        end
    end
    assign s_axi_rdata = rdef_q ? 32'h0000_0000 : rdata_sel;
    assign s_axi_rresp = rdef_q ? RESP_DECERR   : rresp_sel;

endmodule
