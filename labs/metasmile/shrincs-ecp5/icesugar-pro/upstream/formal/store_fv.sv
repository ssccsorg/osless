// store_fv.sv -- the formal harness around rtl/store.v (unmodified): the
// non-volatile memory as the environment, the ghost state that remembers
// what has been handed out, the property, the invariants that make
// induction close, and the cover statements.
//
// Every input of this module is free: the checker chooses it anew at
// every clock, subject only to the `assume`s below. What they are, and
// which of them a real memory keeps, is listed in formal/README.md.
//
// Defines:
//   PROVE   the proof's scaffolding is there, and the run starts from any
//           memory and any record of what was handed out before that
//           satisfy `j2` (see there). Without it the run starts from any
//           memory with nothing handed out, and only the property itself
//           is asserted: that is the setting for the broken stores and
//           the cover statements, whose traces are then real ones from
//           power-up.
//   COVER   the cover statements.
//   NODAMAGE  no damage to a slot at rest (the environment is then only
//           the power and the memory's port).
//
// The proof is made in layers, each a run of its own (formal/store.sby):
// a run proves one group of invariants by induction (P_<group>) and takes
// as given (A_<group>) only groups that an earlier run has proved; the
// groups it does not need are left out altogether, which keeps the
// checksum logic out of the runs that do not reason about it. No run
// assumes what it, or a later run, is there to prove. The groups, in
// order: srel and rgrel (lemmas about the ghost checksums), seq, kid,
// load, best_small, rec, build, sh, other_holds, readback, first_written,
// and top (the property, j2, and the two invariants that need j2).
`ifdef P_seq
`define C_seq assert
`endif
`ifdef A_seq
`define C_seq assume
`endif
`ifdef P_kid
`define C_kid assert
`endif
`ifdef A_kid
`define C_kid assume
`endif
`ifdef P_load
`define C_load assert
`endif
`ifdef A_load
`define C_load assume
`endif
`ifdef P_best_small
`define C_best_small assert
`endif
`ifdef A_best_small
`define C_best_small assume
`endif
`ifdef P_rec
`define C_rec assert
`endif
`ifdef A_rec
`define C_rec assume
`endif
`ifdef P_build
`define C_build assert
`endif
`ifdef A_build
`define C_build assume
`endif
`ifdef P_sh
`define C_sh assert
`endif
`ifdef A_sh
`define C_sh assume
`endif
`ifdef P_other_holds
`define C_other_holds assert
`endif
`ifdef A_other_holds
`define C_other_holds assume
`endif
`ifdef P_readback
`define C_readback assert
`endif
`ifdef A_readback
`define C_readback assume
`endif
`ifdef P_first_written
`define C_first_written assert
`endif
`ifdef A_first_written
`define C_first_written assume
`endif
module store_fv (
    input wire         clk,
    input wire         rst,
    input wire         cmd_load,
    input wire         cmd_reserve,
    input wire         cmd_provision,
    input wire         cmd_wipe,
    input wire [7:0]   hk_byte,
    input wire         nv_ack,          // the memory answers when it likes
    input wire [7:0]   nv_rdata,
    input wire         nv_fail,         // and fails when it likes
    input wire         wr_hit,          // a write in hand changes its byte at this clock...
    input wire [7:0]   wr_val,          // ...to this
    input wire         dmg,             // a slot at rest is damaged at this clock...
    input wire         dmg_which,       // ...this one...
    input wire [135:0] dmg_val          // ...and is left holding this
);
    wire        idle, done, ok, nv_bad, loaded, k_valid, hk_next, nv_req, nv_we;
    wire [1:0]  state;
    wire [63:0] counter;
    wire [7:0]  k_data, nv_wdata;
    wire [16:0] nv_addr;
`ifdef PROVE
    wire [4:0]   st;
    wire [1:0]   cmd;
    wire         again;
    wire [6:0]   i;
    wire         which;
    wire         second;
    wire [31:0]  crc_k;
    wire [31:0]  crc_r;
    wire [135:0] rec;
    wire [135:0] sh;
    wire         v0;
    wire         v1;
    wire [63:0]  c0;
    wire [63:0]  c1;
    wire [63:0]  best;
`endif

    store dut (
        .clk(clk), .rst(rst), .cmd_load(cmd_load), .cmd_reserve(cmd_reserve), .cmd_provision(cmd_provision),
        .cmd_wipe(cmd_wipe), .idle(idle), .done(done), .ok(ok), .nv_bad(nv_bad), .state(state), .counter(counter),
        .loaded(loaded), .k_valid(k_valid), .k_data(k_data), .hk_byte(hk_byte), .hk_next(hk_next),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata),
        .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail)
`ifdef PROVE
        // The store's own registers, for the invariants. rtl/store.v has no
        // such ports: formal/store.sby adds them to the module as it is read
        // (yosys `expose`, which makes outputs of the named registers and
        // changes nothing else).
        , .st(st), .cmd(cmd), .again(again), .i(i), .which(which), .second(second), .crc_k(crc_k),
        .crc_r(crc_r), .rec(rec), .sh(sh), .v0(v0), .v1(v1), .c0(c0), .c1(c1), .best(best)
`endif
        );

    // ---- the first clock ----------------------------------------------------------
    // Power comes up with every register of the store holding anything. The
    // first clock is a reset; `live` is low for that clock only.
    reg live = 1'b0;
    always @(posedge clk) live <= 1'b1;
    always @(*) if (!live) assume (rst);

    // ---- the memory -----------------------------------------------------------------
    // The 125 bytes the layout uses, first byte on top: the key record at
    // 0x000, the slots at 0x080 and 0x0a0. They start holding anything.
    (* anyconst *) reg [727:0] keyrec;   // any value, the same at every clock: see a_key_untouched
    reg [135:0] s0, s1;

    wire        in_key = (nv_addr < 17'd91);
    wire        in_s0  = (nv_addr >= 17'h080) && (nv_addr < 17'h091);
    wire        in_s1  = (nv_addr >= 17'h0a0) && (nv_addr < 17'h0b1);
    wire [4:0]  off0   = nv_addr[4:0];                 // 0x80 + k: the low five bits are k
    wire [4:0]  off1   = nv_addr[4:0];                 // 0xa0 + k: the same
    wire [9:0]  kofs   = 10'd720 - {nv_addr[6:0], 3'b000};

    function automatic [7:0] sbyte(input [135:0] x, input [4:0] k);
        integer n;
        begin
            sbyte = 8'd0;
            for (n = 0; n < 17; n = n + 1) if (k == n) sbyte = x[135 - 8 * n -: 8];
        end
    endfunction

    wire [7:0] rd_byte = in_key ? keyrec[kofs +: 8] : in_s0 ? sbyte(s0, off0) : sbyte(s1, off1);

    // A read that is answered without nv_fail brings the byte the memory holds.
    // (Outside the three records nothing is modelled: a read there brings
    // anything, and the PROVE run shows the store never goes there.)
    always @(*)
        if (nv_req && !nv_we && nv_ack && !nv_fail && (in_key || in_s0 || in_s1)) assume (nv_rdata == rd_byte);

    // A write: at any clock at which the store holds a write request, the byte
    // it addresses may become anything (wr_hit, wr_val), and no other byte
    // changes. That is a write that works, a write that stores the wrong
    // thing and says nothing, a write that reports failure, and a write cut
    // short by a reset (the reset clock itself is such a clock). Requests on
    // the power-up clock, when nv_req is whatever the register woke up
    // with, are not acted on.
    wire wr_pend = live && nv_req && nv_we;
    wire wr_fire = wr_pend && wr_hit;

    // Damage at rest: while the store is idle, one whole slot may become
    // anything, but only if nothing has happened to the slots since the
    // last counter was handed out (`hurt`): no damage, and no write.
`ifdef NODAMAGE
    wire dmg_fire = 1'b0;
`else
    wire dmg_fire = live && dmg && idle && !hurt;
`endif

    function automatic [135:0] slot_put(input [135:0] x, input [4:0] at, input [7:0] b);
        integer n;
        begin
            slot_put = x;
            for (n = 0; n < 17; n = n + 1) if (at == n) slot_put[135 - 8 * n -: 8] = b;
        end
    endfunction
    wire [135:0] s0_n = (dmg_fire && !dmg_which) ? dmg_val : (wr_fire && in_s0) ? slot_put(s0, off0, wr_val) : s0;
    wire [135:0] s1_n = (dmg_fire && dmg_which)  ? dmg_val : (wr_fire && in_s1) ? slot_put(s1, off1, wr_val) : s1;
    wire s0_chg  = (wr_fire && in_s0) || (dmg_fire && !dmg_which);
    wire s1_chg  = (wr_fire && in_s1) || (dmg_fire && dmg_which);
    always @(posedge clk) begin
        s0     <= s0_n;
        s1     <= s1_n;
    end

    // The key record is modelled as never changing. That is exact as long as
    // the store never asks for a write there, which is asserted (and, in the
    // PROVE run, proved).
`ifndef PROVE
    always @(*) if (wr_pend) a_key_untouched: assert (!in_key);
`endif
`ifdef C_seq
    always @(*) if (wr_pend) a_key_untouched: `C_seq (!in_key);
`endif

    // ---- guides, for the runs that look for a trace (never for the proof) ---
    // A counterexample or a cover trace found with the environment
    // narrowed is still a trace of the full environment; narrowing it only
    // makes the search short. G_ACK: the memory answers at once and does
    // not fail, and no load is asked for. G_RES: a reservation is asked for
    // whenever the store is idle. G_NORST: no reset after power-up.
    // G_HONEST: every write stores what was to be written. G_NODMG: no
    // damage at rest. G_ONCE: a reservation is asked for at every clock but
    // the one on which the last is reported (which leaves one idle clock
    // for damage). G_DMG0: damage leaves zeros. G_CUT (with the cover
    // statements): one reset, with the first write in hand after the first
    // counter has been handed out; G_CUT0: one reset, with the very first
    // write in hand. G_HONEST_BUT_CUT: G_HONEST except at a
    // reset, where the byte in hand is left holding anything.
`ifdef G_ACK
    always @(*) assume (nv_ack && !nv_fail && !cmd_load);
`endif
`ifdef G_RES
    always @(*) assume (cmd_reserve);
`endif
`ifdef G_ONCE
    always @(*) assume (cmd_reserve == !done);
`endif
`ifdef G_DMG0
    always @(*) assume (dmg_val == 136'd0);
`endif
`ifdef G_NORST
    always @(*) if (live) assume (!rst);
`endif
`ifdef G_HONEST
    always @(*) assume (wr_hit && wr_val == nv_wdata);
`endif
`ifdef G_HONEST_BUT_CUT
    always @(*) assume (rst || (wr_hit && wr_val == nv_wdata));
`endif
`ifdef G_NODMG
    always @(*) assume (!dmg);
`endif

    // ---- one key: nothing is installed and nothing wiped -------------------
    always @(*) assume (!cmd_provision && !cmd_wipe);

    // ---- the ghost state: it is not reset ---------------------------------------
    reg        handed;                  // a counter has been handed out
    reg [63:0] gmax;                    // the largest (which is the last)
    reg        hurt;                    // a slot has been written to or damaged since
    reg        g_res;                   // the command in hand, or the last one, is a reservation

    // A counter is handed out: the store reports a reservation done and ok.
    // (Not counted on the power-up clock, when `done` is whatever the
    // register woke up with.)
    wire handout = live && done && ok && g_res;

    always @(posedge clk) begin
        if (handout) begin
            handed <= 1'b1;
            gmax   <= counter;
        end
        if (dmg_fire || wr_pend) hurt <= 1'b1;
        else if (handout)        hurt <= 1'b0;
        if (!rst && idle && (cmd_load || cmd_reserve || cmd_provision || cmd_wipe))
            g_res <= cmd_reserve && !cmd_load;
    end

    // ---- THE PROPERTY ---------------------------------------------------------------
`ifndef PROVE
`define CHECK_P
`endif
`ifdef P_top
`define CHECK_P
`endif
`ifdef CHECK_P
    always @(*)
        if (handout) p_fresh: assert (!handed || counter > gmax);
`endif

`ifndef PROVE
    always @(*) if (!live) assume (!handed);
    // For the bounded runs on the broken stores: the property was violated
    // at some clock up to this one. Checked at the last clock of the run
    // only (`skip` in formal/store.sby), which makes one question of "is
    // there a violation within the bound" instead of one for every clock.
    reg bad = 1'b0;
    always @(posedge clk) if (handout && handed && !(counter > gmax)) bad <= 1'b1;
    always @(*) p_never: assert (!bad);
`else
    // =====================================================================
    // What follows is the proof's scaffolding: what "a slot holds a readable
    // counter" means as a function of the memory's bytes, the invariant `j2`
    // that ties the memory to the ghost state, and one invariant per state
    // of the store's sequencer.
    //
    // The checksums are kept as ghost registers: for the key, and for each
    // slot, the CRC register after each byte. They are recomputed whenever
    // the bytes they cover change, and the assertions a_key_rel, a_pg0_rel
    // and a_pg1_rel say at every clock that each is one CRC step on from
    // the one before. Nothing below then needs more than one CRC step at a
    // time, which is what lets the solver finish. No property of the CRC
    // is used anywhere: only that it is the same function of the same
    // bytes each time.
    // =====================================================================
    function automatic [31:0] crc_step(input [31:0] c, input [7:0] b);
        integer    n;
        reg [31:0] x;
        begin
            x = c ^ {24'd0, b};
            for (n = 0; n < 8; n = n + 1)
                x = x[0] ? ({1'b0, x[31:1]} ^ 32'hedb88320) : {1'b0, x[31:1]};
            crc_step = x;
        end
    endfunction

    // The CRC register after each of the 13 bytes a slot's checksum covers:
    // after byte n (from 0) in bits [32n +: 32].
    function automatic [415:0] prefixes(input [103:0] body);
        integer    n;
        reg [31:0] c;
        begin
            c = 32'hffff_ffff;
            for (n = 0; n < 13; n = n + 1) begin
                c = crc_step(c, body[103 - 8 * n -: 8]);
                prefixes[32 * n +: 32] = c;
            end
        end
    endfunction
    // `v` is that, for `body`: each entry one step on from the one before.
    function automatic pre_rel(input [415:0] v, input [103:0] body);
        integer n;
        begin
            pre_rel = (v[31:0] == crc_step(32'hffff_ffff, body[103:96]));
            for (n = 1; n < 13; n = n + 1)
                if (v[32 * n +: 32] != crc_step(v[32 * (n - 1) +: 32], body[103 - 8 * n -: 8])) pre_rel = 1'b0;
        end
    endfunction
    // The CRC register after `cnt` bytes (0 to 13).
    function automatic [31:0] pgat(input [415:0] v, input [3:0] cnt);
        integer n;
        begin
            pgat = 32'hffff_ffff;
            for (n = 1; n < 14; n = n + 1) if (cnt == n) pgat = v[32 * (n - 1) +: 32];
        end
    endfunction
    // Two such agree up to `cnt` bytes.
    function automatic pg_eq(input [415:0] a, input [415:0] b, input [3:0] cnt);
        integer n;
        begin
            pg_eq = 1'b1;
            for (n = 1; n < 14; n = n + 1)
                if (n <= cnt && a[32 * (n - 1) +: 32] != b[32 * (n - 1) +: 32]) pg_eq = 1'b0;
        end
    endfunction

    // The same for the 82 bytes of the key, whose CRC is the key's id.
    function automatic kpre_rel(input [2623:0] v, input [655:0] kb);
        integer n;
        begin
            kpre_rel = (v[31:0] == crc_step(32'hffff_ffff, kb[655:648]));
            for (n = 1; n < 82; n = n + 1)
                if (v[32 * n +: 32] != crc_step(v[32 * (n - 1) +: 32], kb[655 - 8 * n -: 8])) kpre_rel = 1'b0;
        end
    endfunction
    function automatic [31:0] kat(input [2623:0] v, input [6:0] cnt);
        integer n;
        begin
            kat = 32'hffff_ffff;
            for (n = 1; n < 83; n = n + 1) if (cnt == n) kat = v[32 * (n - 1) +: 32];
        end
    endfunction

    // The first `cnt` bytes of two records are the same.
    function automatic pre_eq(input [135:0] a, input [135:0] b, input [4:0] cnt);
        integer n;
        begin
            pre_eq = 1'b1;
            for (n = 0; n < 17; n = n + 1)
                if (n < cnt && a[135 - 8 * n -: 8] != b[135 - 8 * n -: 8]) pre_eq = 1'b0;
        end
    endfunction

    (* anyconst *) reg [2623:0] ckg;    // the key's CRC, byte by byte: a constant, defined by the assumption below
    reg [415:0]  pg0, pg1;              // each slot's
    reg [415:0]  rg;                    // the same for the record a reservation writes...
    reg [135:0]  grec;                  // ...which is this
    always @(posedge clk) begin
        if (s0_chg)  pg0 <= prefixes(s0_n[135:32]);
        if (s1_chg)  pg1 <= prefixes(s1_n[135:32]);
    end
    // The key's is a constant, since the key record is: it is defined by
    // this assumption (for any key record there is exactly one such value).
`ifdef A_krel
    always @(*) assume (kpre_rel(ckg, keyrec[687:32]));
`endif
    // The slots' are registers, recomputed above when a slot changes; the
    // record's (rg, with the record itself in grec) are set below when the
    // store decides to write. That they always hold what they are defined
    // to hold is a lemma with a run of its own (P_srel, P_rgrel: asserted,
    // starting from the definition at power-up, and proved by induction
    // with nothing assumed about the store). Later runs take it as given.
    wire srel  = pre_rel(pg0, s0[135:32]) && pre_rel(pg1, s1[135:32]);
    wire rgrel = pre_rel(rg, grec[135:32]) && (grec[31:0] == ~rg[32 * 12 +: 32]);
`ifdef P_srel
    always @(*) if (!live) assume (srel);
    always @(*) a_srel: assert (srel);
`endif
`ifdef A_srel
    always @(*) assume (srel);
`endif
`ifdef P_rgrel
    always @(*) if (!live) assume (rgrel);
    always @(*) a_rgrel: assert (rgrel);
`endif
`ifdef A_rgrel
    always @(*) assume (rgrel);
`endif

    wire [31:0] ck82 = ckg[32 * 81 +: 32];
    wire [31:0] kid  = ~ck82;

    // A slot holds a readable counter: its mark, the key's id, its checksum.
    wire valid0 = (s0[135:128] == 8'h43) && (s0[127:96] == kid) && (s0[31:0] == ~pg0[32 * 12 +: 32]);
    wire valid1 = (s1[135:128] == 8'h43) && (s1[127:96] == kid) && (s1[31:0] == ~pg1[32 * 12 +: 32]);
    wire [63:0] ctr0 = s0[95:32];
    wire [63:0] ctr1 = s1[95:32];
    wire hi0 = valid0 && (ctr0 > gmax);
    wire hi1 = valid1 && (ctr1 > gmax);

    // THE INVARIANT between the memory and what has been handed out. Once a
    // counter has been handed out, both slots hold a readable counter above
    // it; or something has happened to a slot since (a write, or damage)
    // and at least one does.
    wire j2 = !handed || (hi0 && hi1) || (hurt && (hi0 || hi1));

    // The run starts from any memory and any ghost state that satisfy it.
    // Every state the power can be cut in satisfies it (it is asserted at
    // every clock), so a run that starts here is also a run that starts
    // after a power cut, with the store's registers holding anything.
`ifdef P_top
    always @(*) if (!live) assume (j2);
    always @(*) a_j2: assert (j2);
`endif

    // ---- the store's internals ---------------------------------------------------
    localparam [4:0] S_IDLE = 5'd0, S_LK = 5'd1, S_LK_GOT = 5'd2, S_LS = 5'd3, S_LS_GOT = 5'd4, S_EVAL = 5'd5,
                     S_BUILD = 5'd6, S_SW = 5'd7, S_SW_GOT = 5'd8, S_SV = 5'd9, S_SV_GOT = 5'd10,
                     S_DONE = 5'd17, S_FAIL = 5'd18;
    localparam [1:0] C_LOAD = 2'd0, C_RESERVE = 2'd1;

    wire in_lk  = (st == S_LK) || (st == S_LK_GOT);
    wire in_ls  = (st == S_LS) || (st == S_LS_GOT);
    wire in_wr  = (st == S_SW) || (st == S_SW_GOT) || (st == S_SV) || (st == S_SV_GOT);
    wire in_res = (st == S_BUILD) || in_wr;

    wire [135:0] ssel    = which ? s1 : s0;              // the slot being read or written
    wire [135:0] soth    = which ? s0 : s1;              // the other one
    wire [415:0] pgsel   = which ? pg1 : pg0;
    wire [415:0] pgoth   = which ? pg0 : pg1;
    wire [16:0]  slot_at = which ? 17'h0a0 : 17'h080;
    wire [6:0]   kidx    = (i < 7'd5) ? 7'd0 : (i >= 7'd87) ? 7'd82 : (i - 7'd5);
    wire [3:0]   i13     = (i > 7'd13) ? 4'd13 : i[3:0];
    wire [7:0]   lsh     = 8'd136 - {i[4:0], 3'b000};    // rec holds i bytes at its bottom: bring them to the top
    wire [135:0] rec_top = rec << lsh;
    wire [135:0] sh_shl  = sh << {i[4:0], 3'b000};

    // The record a reservation writes, as the store will have it: its
    // counter is one more than the larger of the two it has read. Taken
    // when the store decides (S_EVAL lasts one clock), kept until the next.
    wire [63:0]  bc      = (v1 && (!v0 || c1 > c0)) ? c1 : c0;
    wire [103:0] newbody = {8'h43, ~crc_k, bc + 64'd1};
    wire [415:0] newpre  = prefixes(newbody);
    always @(posedge clk)
        if (st == S_EVAL) begin
            rg   <= newpre;
            grec <= {newbody, ~newpre[32 * 12 +: 32]};
        end

    // grec rotated left by i bytes: where the store's rotating copy is after i bytes.
    wire [136 * 17 - 1:0] grot;
    assign grot[135:0] = grec;
    genvar g;
    generate
        for (g = 1; g < 17; g = g + 1) begin : rot
            assign grot[136 * g +: 136] = {grec[135 - 8 * g:0], grec[135:136 - 8 * g]};
        end
    endgenerate
    function automatic [135:0] pick17(input [136 * 17 - 1:0] v, input [4:0] at);
        integer n;
        begin
            pick17 = v[135:0];
            for (n = 1; n < 17; n = n + 1) if (at == n) pick17 = v[136 * n +: 136];
        end
    endfunction
    wire [135:0] grec_rot = pick17(grot, i[4:0]);

    always @(*) if (live) begin
`ifdef C_seq
        // The sequencer is in a state the two commands use, and a command in
        // hand is one of the two.
        a_st: `C_seq (st == S_IDLE || in_lk || in_ls || st == S_EVAL || in_res || st == S_DONE || st == S_FAIL);
        if (st != S_IDLE) a_cmd: `C_seq ((cmd == C_LOAD || cmd == C_RESERVE) && !again);
        if (in_res) a_cmd_res: `C_seq (cmd == C_RESERVE);
        if (st != S_IDLE || done) a_gres: `C_seq (g_res == (cmd == C_RESERVE));
        if (done) a_done_idle: `C_seq (st == S_IDLE);
        if (st != S_IDLE && st != S_DONE) a_ok_low: `C_seq (!ok);

        // The memory port: a request is out exactly in the waiting states, and
        // it is the one the state says.
        a_req: `C_seq (nv_req == (st == S_LK_GOT || st == S_LS_GOT || st == S_SW_GOT || st == S_SV_GOT));
        if (st == S_LK_GOT) a_port_lk: `C_seq (!nv_we && nv_addr == {10'd0, i});
        if (st == S_LS_GOT) a_port_ls: `C_seq (!nv_we && nv_addr == slot_at + {10'd0, i});
        if (st == S_SW_GOT) a_port_sw: `C_seq (nv_we && nv_addr == slot_at + {10'd0, i});
        if (st == S_SV_GOT) a_port_sv: `C_seq (!nv_we && nv_addr == slot_at + {10'd0, i});
        if (nv_req) a_inside: `C_seq (in_key || in_s0 || in_s1);
        if (in_lk) a_i_lk: `C_seq (i < 7'd91);
        if (in_ls || in_wr) a_i_slot: `C_seq (i < 7'd17);
        if (st == S_BUILD) a_i_build: `C_seq (i <= 7'd13);
        if (in_lk) a_lk_unloaded: `C_seq (!loaded);
`endif
`ifdef C_kid
        // The key's id the store works with is the memory's.
        if (loaded) a_kid_held: `C_kid (crc_k == ck82);
        if (st == S_LK_GOT || (st == S_LK && i != 7'd0)) a_kid_part: `C_kid (crc_k == kat(ckg, kidx));
        if (in_ls || st == S_EVAL || in_res) a_kid: `C_kid (crc_k == ck82);
`endif
`ifdef C_load
        // Reading a slot: what has been read is what the memory holds, and a
        // slot already judged was judged as the memory would be.
        if (in_ls) begin
            a_ls_bytes: `C_load (pre_eq(rec_top, ssel, i[4:0]));
            if (st == S_LS_GOT || i != 7'd0) a_ls_crc: `C_load (crc_r == pgat(pgsel, i13));
            if (which) a_ls_first: `C_load (v0 == valid0 && (!v0 || c0 == ctr0));
        end
        if (st == S_EVAL)
            a_eval: `C_load (v0 == valid0 && (!v0 || c0 == ctr0) && v1 == valid1 && (!v1 || c1 == ctr1));
`endif
        // A reservation's writes. The record is this key's, with the counter
        // after the one to be handed out; the store's rotating copy of it is
        // where it should be.
`ifdef C_best_small
        if (in_res) a_best_small: `C_best_small (best[63:8] == 56'd0);
`endif
`ifdef C_rec
        if (in_res) a_rec: `C_rec (grec[135:128] == 8'h43 && grec[127:96] == kid && grec[95:32] == best + 64'd1);
`endif
`ifdef C_build
        if (st == S_BUILD)
            a_build: `C_build (!second && sh[135:32] == grec[135:32] && rec == sh_shl && crc_r == pgat(rg, i[3:0]));
`endif
`ifdef C_sh
        if (in_wr) a_sh: `C_sh (sh == grec_rot);
`endif
        // Until the first slot has been written and read back, the other slot
        // holds the counter to be handed out; after that, the first slot
        // holds the record. What has been read back is in the memory.
`ifdef C_other_holds
        if (in_res && !second) a_other_holds: `C_other_holds ((which ? valid0 : valid1) && soth[95:32] == best);
`endif
`ifdef C_readback
        if (st == S_SV || st == S_SV_GOT) a_readback: `C_readback (pre_eq(ssel, grec, i[4:0]) && pg_eq(pgsel, rg, i13));
`endif
`ifdef C_first_written
        if (in_res && second) a_first_written: `C_first_written (soth == grec && pgoth == rg);
`endif
`ifdef P_top
        // The counter to be handed out is above everything handed out before.
        if (in_res) a_best_new: assert (!handed || best > gmax);
        // A reservation that ends ok leaves both slots holding the counter
        // after the one it hands out.
        if ((st == S_DONE || done) && ok)
            a_given: assert (cmd == C_RESERVE && counter[63:8] == 56'd0 && (!handed || counter > gmax)
                             && valid0 && valid1 && ctr0 == counter + 64'd1 && ctr1 == counter + 64'd1);
`endif
    end
`endif

`ifdef COVER
    // ---- the cover statements: the environment allows the things that matter ----
    reg       c_clean = 1'b0;           // a counter was handed out, and no reset since
    reg [1:0] c_cut   = 2'd0;           // 1: a counter handed out; 2: then a reset with a reservation's write in hand
    reg       c_fail  = 1'b0;           // the memory failed an access of the command in hand
    reg [1:0] c_dmg   = 2'd0;           // 1: a counter handed out; 2: then a slot damaged at rest
    always @(posedge clk) begin
        if (rst) c_clean <= 1'b0;
        else if (handout) c_clean <= 1'b1;
        if (handout && c_cut == 2'd0) c_cut <= 2'd1;
        if (c_cut == 2'd1 && live && rst && nv_req && nv_we && g_res) c_cut <= 2'd2;
        if (!rst && idle && (cmd_load || cmd_reserve)) c_fail <= 1'b0;
        else if (live && !rst && nv_req && nv_ack && nv_fail) c_fail <= 1'b1;
        if (handout && c_dmg == 2'd0) c_dmg <= 2'd1;
        if (c_dmg == 2'd1 && dmg_fire) c_dmg <= 2'd2;
    end
    // Each is remembered once seen, and looked for at the last clock of its
    // run only, for the same reason as `bad` above.
    reg c_two_seen = 1'b0, c_cut_seen = 1'b0, c_dmg_seen = 1'b0, c_cut0_seen = 1'b0;
    reg c_cut0 = 1'b0;                  // a reset has come with a reservation's write in hand
    always @(posedge clk) begin
        if (handout && c_clean && !rst) c_two_seen <= 1'b1;
        if (handout && c_cut == 2'd2)   c_cut_seen <= 1'b1;
        if (handout && c_dmg == 2'd2)   c_dmg_seen <= 1'b1;
        if (live && rst && nv_req && nv_we && g_res) c_cut0 <= 1'b1;
        if (handout && c_cut0)          c_cut0_seen <= 1'b1;
    end
`ifdef G_CUT
    always @(*) if (live) assume (rst == (c_cut == 2'd1 && nv_req && nv_we));
`endif
`ifdef G_CUT0
    always @(*) if (live) assume (rst == (!c_cut0 && nv_req && nv_we));
`endif
`ifdef COVER_CUT0
    always @(*) c_cut_first_then_good: cover (c_cut0_seen);
`endif
`ifdef COVER_TWO
    always @(*) c_two_in_a_row: cover (c_two_seen);
`endif
`ifdef COVER_CUT
    always @(*) c_cut_then_good: cover (c_cut_seen);
`endif
`ifdef COVER_FAIL
    always @(*) c_refused_nvfail: cover (live && done && !ok && nv_bad && g_res && c_fail);
`endif
`ifdef COVER_DMG
    always @(*) c_damage_then_good: cover (c_dmg_seen);
`endif
`endif
endmodule
