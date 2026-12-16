// signer_app.v -- the signer as an application: a register page, and
// request records in and response records out as two streams of bytes.
//
// The streams are AXI-Stream, 8 bits, the last byte of a record marked
// (TLAST). What carries them is not this module's business. The records
// (host/regmap.py, docs/regmap.md):
//
//   request   message (32) | flags | key | tag (2) | 0 0 0 | crc8      40 bytes
//   response  tag (2) | result | 0 | counter (4) | length (2) | signature | crc8
//
// A request that is not 40 bytes with the right CRC is dropped whole and
// gets no response. Every other request gets exactly one, a refusal
// included, in the order the requests came. One request is in hand at a
// time: the next byte of the next request is not taken until the
// response to this one has gone out, and a response goes out only as
// fast as it is taken. Nothing is dropped on the way out: a signature
// made with a one-time leaf cannot be made again.
//
// This file is the wiring of the application's parts, each with one
// job:
//
//   rec_codec.v    the records on the two streams
//   signer_ctl.v   what is done, one thing at a time: where the one rule
//                  is (reserve a counter, read it back, only then sign)
//   key_maker.v    a key made, once, and the seed window
//   signer_page.v  the register page
//   seed_source.v  the device's own seed
//   store.v        the key and its counter in non-volatile memory
//   key_mem.v      the key in the logic, and the message
//   signer.v       the hashing
//
// The key in the logic is in the key memory (key_mem.v); bytes of a seed
// go into it only while the store holds no key. (The signer's hash
// engine also has the key's secret seed while it works, and keeps it:
// hash_engine.v.)
module signer_app #(
    parameter CLK_HZ      = 100000000,
    parameter XMSS_HEIGHT = 9,
    parameter FORS_HEIGHT = 13,
    parameter CORES       = 1,
    parameter TEST        = 0
) (
    input  wire        clk,
    input  wire        rst,
    // the page
    input  wire [7:0]  s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output wire        s_axil_awready,
    input  wire [31:0] s_axil_wdata,
    input  wire [3:0]  s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output wire        s_axil_wready,
    output wire [1:0]  s_axil_bresp,
    output wire        s_axil_bvalid,
    input  wire        s_axil_bready,
    input  wire [7:0]  s_axil_araddr,
    input  wire        s_axil_arvalid,
    output wire        s_axil_arready,
    output wire [31:0] s_axil_rdata,
    output wire [1:0]  s_axil_rresp,
    output wire        s_axil_rvalid,
    input  wire        s_axil_rready,
    // requests in
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire [7:0]  s_axis_tdata,
    input  wire        s_axis_tlast,
    // responses out
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire [7:0]  m_axis_tdata,
    output wire        m_axis_tlast,
    // for lamps, and for whoever reports the device's health
    output wire [1:0]  state_o,
    output wire        busy_o,
    output wire        mem_bad_o,       // the memory did not answer or did not read back
    // the bit the seed is made from: oscillators, outside
    output wire        osc_en,
    input  wire        osc_bit,
    // the non-volatile memory
    output wire        nv_req,
    output wire        nv_we,
    output wire [16:0] nv_addr,
    output wire [7:0]  nv_wdata,
    input  wire        nv_ack,
    input  wire [7:0]  nv_rdata,
    input  wire        nv_fail
);
    // ---- the store and the signer -------------------------------------------------
    wire         cmd_load, cmd_reserve, cmd_provision, cmd_wipe;
    wire         st_idle, st_done, st_ok, st_bad, st_loaded, sk_valid, sk_first, hk_next;
    wire [1:0]   st_state;
    wire [63:0]  st_counter;
    wire [7:0]   sk_data, kr_byte;
    wire [31:0]  kr_word;
    wire [6:0]   kr_at;

    store u_store (
        .clk(clk), .rst(rst), .cmd_load(cmd_load), .cmd_reserve(cmd_reserve), .cmd_provision(cmd_provision),
        .cmd_wipe(cmd_wipe), .idle(st_idle), .done(st_done), .ok(st_ok), .nv_bad(st_bad), .state(st_state),
        .counter(st_counter), .loaded(st_loaded), .k_valid(sk_valid), .k_first(sk_first), .k_data(sk_data),
        .hk_byte(kr_byte), .hk_next(hk_next),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_ack(nv_ack),
        .nv_rdata(nv_rdata), .nv_fail(nv_fail));

    wire         m_valid, m_first, sg_start, sg_start_sl, sg_prepare, sg_keygen, sg_check;
    wire [7:0]   m_byte;
    wire         hk_valid, hk_first;    // a byte of a seed, or of what follows it in a key to be made
    wire [7:0]   hk_data;
    wire         sg_idle, sg_ready, sg_done;
    wire [1:0]   sg_status;
    wire [12:0]  sg_len;
    wire [31:0]  sg_elapsed;
    wire [12:0]  rd_addr;
    wire [7:0]   rd_data;

    // The key memory: fed by the store as it reads the non-volatile memory, by a
    // seed's bytes while a key is made, and by a request's message; read by the
    // signer while it works, and otherwise by the store (a key being stored) and
    // the page.
    wire         k_valid = sk_valid || hk_valid;
    wire [7:0]   shape, depth;
    wire [5:0]   km_raddr, km_waddr;
    wire [31:0]  kq, km_wdata;
    wire         km_we;
    key_mem u_km (
        .clk(clk), .k_valid(k_valid), .k_first(hk_valid ? hk_first : sk_first),
        .k_data(hk_valid ? hk_data : sk_data), .m_valid(m_valid), .m_first(m_first), .m_data(m_byte),
        .s_idle(sg_idle), .s_raddr(km_raddr), .s_we(km_we), .s_waddr(km_waddr), .s_wdata(km_wdata), .q(kq),
        .kr_at(kr_at), .kr_byte(kr_byte), .kr_word(kr_word), .shape(shape), .depth(depth));

    signer #(.XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT), .CORES(CORES)) u_signer (
        .clk(clk), .rst(rst), .k_valid(k_valid), .shape(shape), .depth(depth),
        .km_raddr(km_raddr), .kq(kq), .km_we(km_we), .km_waddr(km_waddr), .km_wdata(km_wdata),
        .keygen(sg_keygen), .prepare(sg_prepare), .start(sg_start), .start_sl(sg_start_sl || sg_check),
        .counter(st_counter[15:0]), .idle(sg_idle), .ready(sg_ready),
        .done(sg_done), .status(sg_status), .sig_len(sg_len), .elapsed(sg_elapsed),
        .rd_addr(rd_addr), .rd_data(rd_data));

    assign state_o   = st_state;
    assign mem_bad_o = st_bad;

    // ---- the four parts, each with one job ---------------------------------------
    wire         ctl_idle, rq_none, rq_done, rq_stateless, rs_go, rs_signed, rs_done, rq_begun, tree_bad;
    wire         km_done, km_reload, storing, si_busy;
    wire [7:0]   rq_key, rs_result;
    wire [31:0]  rs_counter, next_leaf, prep_clk, sign_clk, total_clk, gen_clk;
    wire         pg_fallback, mk_go, mk_export, seed_taken, wipe_go, si_valid, si_first, seed_open;
    wire [7:0]   key_depth;
    wire [31:0]  si_data;
    wire [6:0]   pg_at, kx;
    wire [3:0]   seed_n;
    wire [1:0]   mk_last;
    wire         sd_run, sd_valid, sd_bad, src_watch;
    wire [7:0]   sd_data;
    wire [31:0]  src_last;
    assign busy_o = !ctl_idle;

    // Records: a request in, its message to the key memory; its response out.
    // A request may come in when nothing is in hand and the page has not just
    // asked for something.
    rec_codec u_codec (
        .clk(clk), .rst(rst),
        .s_axis_tvalid(s_axis_tvalid), .s_axis_tready(s_axis_tready), .s_axis_tdata(s_axis_tdata),
        .s_axis_tlast(s_axis_tlast),
        .m_axis_tvalid(m_axis_tvalid), .m_axis_tready(m_axis_tready), .m_axis_tdata(m_axis_tdata),
        .m_axis_tlast(m_axis_tlast),
        .can_take(ctl_idle && !si_busy && !mk_go && !wipe_go), .rq_none(rq_none), .rq_done(rq_done),
        .rq_stateless(rq_stateless), .rq_key(rq_key),
        .m_valid(m_valid), .m_first(m_first), .m_byte(m_byte),
        .rs_go(rs_go), .rs_result(rs_result), .rs_signed(rs_signed), .rs_counter(rs_counter), .sg_len(sg_len),
        .rd_addr(rd_addr), .rd_data(rd_data), .rs_done(rs_done));

    // What is done, one thing at a time: the place that starts the signer.
    signer_ctl u_ctl (
        .clk(clk), .rst(rst),
        .rq_done(rq_done), .rq_stateless(rq_stateless), .rq_key(rq_key),
        .rs_go(rs_go), .rs_result(rs_result), .rs_signed(rs_signed), .rs_counter(rs_counter), .rs_done(rs_done),
        .fallback(pg_fallback), .wipe_go(wipe_go),
        .mk_go(mk_go), .km_done(km_done), .km_reload(km_reload), .rq_begun(rq_begun), .tree_bad(tree_bad),
        .cmd_load(cmd_load), .cmd_reserve(cmd_reserve), .cmd_wipe(cmd_wipe), .cmd_provision(cmd_provision),
        .st_done(st_done), .st_ok(st_ok), .st_bad(st_bad), .st_loaded(st_loaded), .st_state(st_state),
        .st_counter(st_counter[31:0]),
        .sg_start(sg_start), .sg_start_sl(sg_start_sl), .sg_prepare(sg_prepare), .sg_ready(sg_ready),
        .sg_done(sg_done), .sg_status(sg_status), .sg_elapsed(sg_elapsed),
        .idle(ctl_idle), .next_leaf(next_leaf), .prep_clk(prep_clk), .sign_clk(sign_clk), .total_clk(total_clk));

    // A key made, once: from the device's own seed.
    key_maker #(.TEST(TEST)) u_maker (
        .clk(clk), .rst(rst),
        .mk_go(mk_go), .mk_export(mk_export), .seed_taken(seed_taken), .key_depth(key_depth),
        .si_valid(si_valid), .si_first(si_first), .si_data(si_data), .si_next(seed_n), .si_busy(si_busy),
        .seed_open(seed_open), .mk_last(mk_last), .gen_clk(gen_clk),
        .rq_begun(rq_begun), .tree_bad(tree_bad), .km_done(km_done), .km_reload(km_reload),
        .sd_run(sd_run), .sd_valid(sd_valid), .sd_data(sd_data), .sd_bad(sd_bad),
        .hk_valid(hk_valid), .hk_first(hk_first), .hk_data(hk_data),
        .sg_keygen(sg_keygen), .sg_check(sg_check), .sg_idle(sg_idle), .sg_done(sg_done), .sg_status(sg_status), .sg_elapsed(sg_elapsed),
        .cmd_provision(cmd_provision), .st_done(st_done), .st_ok(st_ok), .sk_valid(sk_valid), .hk_next(hk_next),
        .storing(storing), .kx(kx));

    seed_source u_seed (
        .clk(clk), .rst(rst), .run(sd_run), .osc_en(osc_en), .osc_bit(osc_bit),
        .valid(sd_valid), .data(sd_data), .bad(sd_bad), .watch(src_watch), .last(src_last));

    // The page: what the device says of itself, two settings, and where a key is asked for.
    signer_page #(.CLK_HZ(CLK_HZ), .CORES(CORES), .XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT),
                  .TEST(TEST)) u_page (
        .clk(clk), .rst(rst),
        .s_axil_awaddr(s_axil_awaddr), .s_axil_awvalid(s_axil_awvalid), .s_axil_awready(s_axil_awready),
        .s_axil_wdata(s_axil_wdata), .s_axil_wstrb(s_axil_wstrb), .s_axil_wvalid(s_axil_wvalid),
        .s_axil_wready(s_axil_wready), .s_axil_bresp(s_axil_bresp), .s_axil_bvalid(s_axil_bvalid),
        .s_axil_bready(s_axil_bready), .s_axil_araddr(s_axil_araddr), .s_axil_arvalid(s_axil_arvalid),
        .s_axil_arready(s_axil_arready), .s_axil_rdata(s_axil_rdata), .s_axil_rresp(s_axil_rresp),
        .s_axil_rvalid(s_axil_rvalid), .s_axil_rready(s_axil_rready),
        .idle(ctl_idle && rq_none && !si_busy), .have_key(st_loaded), .key_state(st_state), .prepared(sg_ready),
        .mem_bad(st_bad), .seed_open(seed_open),
        .mk_last(mk_last), .counter(next_leaf),
        .clk_key(gen_clk), .clk_tree(prep_clk), .clk_sign(sign_clk), .clk_total(total_clk),
        .kr_at(pg_at), .kr_word(kr_word),
        .fallback(pg_fallback), .key_depth(key_depth), .mk_go(mk_go), .mk_export(mk_export),
        .seed_taken(seed_taken), .wipe_go(wipe_go),
        .si_valid(si_valid), .si_first(si_first), .si_next(seed_n), .si_data(si_data),
        .si_busy(si_busy), .src_watch(src_watch), .src_last(src_last));

    // Which byte of the key the signer is asked for: the one the store is
    // writing to the memory when a key is being stored, and otherwise
    // whatever the page reads.
    assign kr_at = storing ? kx : pg_at;

    wire unused = &{1'b0, st_idle, st_counter[63:32]};
endmodule
