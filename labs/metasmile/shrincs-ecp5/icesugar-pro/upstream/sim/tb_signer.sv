// tb_signer.sv -- has signer prepare keys and make signatures, and
// writes down what it did.
//
// +in=<file>, one step per line:
//     K <secret key, 164 hex digits>      shift a key in
//     P                                   prepare
//     G                                   make a key of what was shifted in (a seed, and the tree's shape and depth)
//     O                                   read the key out, as whoever stores it does
//     S <message, 64 hex digits> <state counter, decimal>
//     T <message, 64 hex digits>          a stateless signature
//     M <hex>                             shift in the beginning of a message and stop there
//     D <L or S> <depth, decimal>         flip a bit of a node `prepare` made:
//                                         the leaf, or the spine node, at that depth
//     F <which> <clocks, decimal>         in the next operation, that many clocks in or later, make an
//                                         answer's header not the one owed. `s` and `l`: the engine
//                                         loses count of what it was asked, or of what it has
//                                         answered (the engine's own check sees it). `m`, `c`, `p`,
//                                         `k`: one bit of the header of an answer on its way back to
//                                         the message's hashes, the chains, the spine or the key's
//                                         box is flipped, which the engine's count does not see and
//                                         only that box's own check can
// +nolines=1 leaves the compressions out of what is written (a stateless
// signature of the draft's size is 1.7 million of them).
// +patience=<clocks> is how long an operation is waited for (400 million
// if not given). One that does not end is written down as "X", and that
// is the end of the run.
// +out=<file> receives:
//     C <chaining value in> <block> <chaining value out>     one per compression of any of the pool's
//                                                            cores, as they finish
//     P <status> <ready> <clocks> <elapsed>                   after a prepare
//     G <status> <ready> <clocks> <elapsed> <shape, depth, pk_seed, sl_root, sf_root: 100 hex digits>
//     O <ready afterwards> <the 82 bytes read out, hex>
//     R <status> <signature length> <clocks> <elapsed>       after a signature
//     U <status> <signature length> <clocks> <elapsed>       after a stateless signature
//     S <the signature, hex>                                  (if it reported one)
`timescale 1ns / 1ps
module tb_signer;
    parameter XMSS_HEIGHT = 9;
    parameter FORS_HEIGHT = 13;
    parameter CORES = 1;

    reg          clk = 1'b0;
    reg          rst = 1'b1;
    reg          k_valid = 1'b0, k_first = 1'b0, m_valid = 1'b0, m_first = 1'b0, start = 1'b0, prepare = 1'b0, keygen = 1'b0, start_sl = 1'b0;
    reg  [7:0]   k_data, m_data;
    reg  [15:0]  counter = 16'd0;
    wire         idle, ready, done;
    wire [1:0]   status;
    wire [12:0]  sig_len;
    wire [31:0]  elapsed;
    reg  [12:0]  rd_addr = 13'd0;
    wire [7:0]   rd_data, kr_byte;
    wire [31:0]  kr_word;
    reg  [6:0]   kr_at = 7'd0;

    always #5 clk = ~clk;

    // The key memory beside it, as in the device.
    wire [7:0]   shape, depth;
    wire [5:0]   km_raddr, km_waddr;
    wire [31:0]  kq, km_wdata;
    wire         km_we;
    key_mem u_km (
        .clk(clk), .k_valid(k_valid), .k_first(k_first), .k_data(k_data), .m_valid(m_valid), .m_first(m_first),
        .m_data(m_data), .s_idle(idle), .s_raddr(km_raddr), .s_we(km_we), .s_waddr(km_waddr), .s_wdata(km_wdata),
        .q(kq), .kr_at(kr_at), .kr_byte(kr_byte), .kr_word(kr_word), .shape(shape), .depth(depth));

    signer #(.XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT), .CORES(CORES)) dut (
                   .clk(clk), .rst(rst), .k_valid(k_valid), .shape(shape), .depth(depth),
                   .km_raddr(km_raddr), .kq(kq), .km_we(km_we), .km_waddr(km_waddr), .km_wdata(km_wdata),
                   .keygen(keygen), .prepare(prepare), .start(start), .start_sl(start_sl), .counter(counter), .idle(idle),
                   .ready(ready), .done(done), .status(status), .sig_len(sig_len), .elapsed(elapsed),
                   .rd_addr(rd_addr), .rd_data(rd_data));

    string  path_in, path_out, op, key, msg, which, kout;
    integer fin, fout, got, i, ctr;
    longint cyc = 0, t0, took;
    integer nolines = 0;
    longint patience = 400000000;
    integer f_which = 0;
    logic [2:0] f_client = 3'd0;
    longint f_after = 0;

    always @(posedge clk) cyc <= cyc + 1;

    // Every compression any core of the pool does: the state it starts from
    // (as it is loaded, a pair of words a clock), the block (as the rounds
    // take its words), and the state it ends with (as the sums are written).
    genvar gi;
    generate
        for (gi = 0; gi < CORES; gi = gi + 1) begin : g_mon
            reg [255:0] c_init, c_sum;
            reg [511:0] c_block;
            always @(posedge clk) begin
                if (dut.u_engine.u_pool.g_core[gi].u_core.ld_v) begin
                    c_init[255 - 32 * dut.u_engine.u_pool.g_core[gi].u_core.f_idx -: 32] = dut.u_engine.u_pool.g_core[gi].u_core.st_a;
                    c_init[127 - 32 * dut.u_engine.u_pool.g_core[gi].u_core.f_idx -: 32] = dut.u_engine.u_pool.g_core[gi].u_core.st_e;
                end
                if (dut.u_engine.u_pool.g_core[gi].u_core.step && dut.u_engine.u_pool.g_core[gi].u_core.t < 6'd16)
                    c_block = {c_block[479:0], dut.u_engine.u_pool.g_core[gi].u_core.wt};
                if (dut.u_engine.u_pool.g_core[gi].u_core.sm_v) begin
                    c_sum[255 - 32 * dut.u_engine.u_pool.g_core[gi].u_core.f_idx -: 32] = dut.u_engine.u_pool.g_core[gi].u_core.sum_a;
                    c_sum[127 - 32 * dut.u_engine.u_pool.g_core[gi].u_core.f_idx -: 32] = dut.u_engine.u_pool.g_core[gi].u_core.sum_e;
                    if (dut.u_engine.u_pool.g_core[gi].u_core.f_idx == 2'd0 && nolines == 0)
                        $fdisplay(fout, "C %064x %0128x %064x", c_init, c_block, c_sum);
                end
            end
        end
    endgenerate

    task automatic run_one(input int what);            // 0 sign, 1 prepare, 2 keygen, 3 stateless sign
        while (!idle) @(negedge clk);
        if (what == 3)      start_sl = 1'b1;
        else if (what == 2) keygen  = 1'b1;
        else if (what == 1) prepare = 1'b1;
        else                start   = 1'b1;
        t0 = cyc;
        @(negedge clk);
        keygen   = 1'b0;
        prepare  = 1'b0;
        start    = 1'b0;
        start_sl = 1'b0;
        while (!done) begin
            @(negedge clk);
            if (cyc - t0 > patience) begin
                $fdisplay(fout, "X");
                $fclose(fout);
                $finish;
            end
            // A fault: the engine loses count of what it was asked (1), or of what it has answered (2).
            if (f_which == 1 && cyc - t0 >= f_after && dut.u_msg.state == 4'd2 && dut.u_msg.hsent) begin
                dut.u_engine.sent = dut.u_engine.sent ^ 8'h10;
                f_which = 0;
            end
            if (f_which == 2 && cyc - t0 >= f_after && !dut.u_chains.idle) begin
                dut.u_engine.back = dut.u_engine.back ^ 8'h10;
                f_which = 0;
            end
            // A fault: a bit of a box's answer's header flipped on its way back. (The answer is in
            // the register before the engine's way out; the bit is one of those the box sent and
            // the engine does not number: for the spine, which holds only the header's top bits
            // against what it sent, the top one.)
            if (f_which == 3 && cyc - t0 >= f_after && dut.u_engine.u_reg.vq && !dut.u_engine.mid
                    && dut.u_engine.u_reg.dq[28:26] == f_client) begin
                if (f_client == 3'd3) dut.u_engine.u_reg.dq[31] = !dut.u_engine.u_reg.dq[31];
                else                  dut.u_engine.u_reg.dq[8]  = !dut.u_engine.u_reg.dq[8];
                f_which = 0;
            end
        end
    endtask

    initial begin
        if (!$value$plusargs("in=%s", path_in)) $fatal(1, "no +in");
        if (!$value$plusargs("out=%s", path_out)) $fatal(1, "no +out");
        if (!$value$plusargs("nolines=%d", nolines)) nolines = 0;
        if (!$value$plusargs("patience=%d", patience)) patience = 400000000;
        fin = $fopen(path_in, "r");
        fout = $fopen(path_out, "w");
        if (fin == 0) $fatal(1, "cannot open +in file '%s'", path_in);
        if (fout == 0) $fatal(1, "cannot open +out file '%s'", path_out);
        // A memory holds anything at power-up. The simulator would make it
        // all zeros, which is the one content that hides a read of something
        // never written: so every memory starts full of something else.
        for (i = 0; i < 8192; i = i + 1) dut.u_signature.u_sig.mem[i] = 8'ha5 ^ i[7:0];
        for (i = 0; i < 256; i = i + 1) begin
            dut.u_chains.u_val.mem[i] = 32'hdeadbeef ^ {i[7:0], i[7:0], i[7:0], i[7:0]};
            dut.u_tree.u_nodes.mem[i]  = 32'h0badcafe ^ {i[7:0], i[7:0], i[7:0], i[7:0]};
        end
        for (i = 0; i < 2048; i = i + 1) dut.u_spine.u_tree.mem[i] = 32'hc001d00d ^ {21'd0, i[10:0]};
        for (i = 0; i < 4; i = i + 1) dut.u_engine.u_former.u_seed.mem[i] = 32'h5eed5eed ^ {30'd0, i[1:0]};
        for (i = 0; i < 64; i = i + 1) begin
            u_km.g_km[0].u_lane.mem[i] = 8'h5a ^ i[7:0];
            u_km.g_km[1].u_lane.mem[i] = 8'h69 ^ i[7:0];
            u_km.g_km[2].u_lane.mem[i] = 8'h96 ^ i[7:0];
            u_km.g_km[3].u_lane.mem[i] = 8'hc3 ^ i[7:0];
        end
        repeat (4) @(negedge clk);
        rst = 1'b0;
        forever begin
            got = $fscanf(fin, "%s", op);
            if (got != 1) begin
                $fclose(fout);
                $finish;
            end
            if (op == "K") begin
                got = $fscanf(fin, "%s", key);
                for (i = 0; i < key.len() / 2; i = i + 1) begin
                    k_data  = key.substr(2 * i, 2 * i + 1).atohex();
                    k_valid = 1'b1;
                    k_first = (i == 0);
                    @(negedge clk);
                end
                k_valid = 1'b0;
            end else if (op == "P") begin
                run_one(1);
                @(negedge clk);
                $fdisplay(fout, "P %0d %0d %0d %0d", status, ready, cyc - t0, elapsed);
            end else if (op == "G") begin
                run_one(2);
                @(negedge clk);
                // The public part, read out of the key: shape and depth, pk_seed and sl_root, sf_root.
                took = cyc - t0;
                kout = "";
                for (i = 0; i < 50; i = i + 1) begin
                    kr_at = (i < 2) ? (7'd64 + i[6:0]) : (i < 34) ? (7'd30 + i[6:0]) : (7'd32 + i[6:0]);
                    @(negedge clk);
                    kout = {kout, $sformatf("%02x", kr_byte)};
                end
                $fdisplay(fout, "G %0d %0d %0d %0d %s", status, ready, took, elapsed, kout);
            end else if (op == "M") begin
                got = $fscanf(fin, "%s", msg);
                for (i = 0; i < msg.len() / 2; i = i + 1) begin
                    m_data  = msg.substr(2 * i, 2 * i + 1).atohex();
                    m_valid = 1'b1;
                    m_first = (i == 0);
                    @(negedge clk);
                end
                m_valid = 1'b0;
            end else if (op == "O") begin
                kout = "";
                for (i = 0; i < 82; i = i + 1) begin
                    kr_at = i[6:0];
                    @(negedge clk);
                    kout = {kout, $sformatf("%02x", kr_byte)};
                end
                $fdisplay(fout, "O %0d %s", ready, kout);
            end else if (op == "S" || op == "T") begin
                if (op == "S") got = $fscanf(fin, "%s %d", msg, ctr);
                else           got = $fscanf(fin, "%s", msg);
                for (i = 0; i < msg.len() / 2; i = i + 1) begin
                    m_data  = msg.substr(2 * i, 2 * i + 1).atohex();
                    m_valid = 1'b1;
                    m_first = (i == 0);
                    @(negedge clk);
                end
                m_valid = 1'b0;
                counter = ctr[15:0];
                run_one((op == "T") ? 3 : 0);
                $fdisplay(fout, "%s %0d %0d %0d %0d", (op == "T") ? "U" : "R", status,
                          (status == 2'd1) ? sig_len : 13'd0, cyc - t0, elapsed);
                if (status == 2'd1) begin
                    $fwrite(fout, "S ");
                    for (i = 0; i < sig_len; i = i + 1) begin
                        rd_addr = i[12:0];
                        @(negedge clk);
                        @(negedge clk);
                        $fwrite(fout, "%02x", rd_data);
                    end
                    $fwrite(fout, "\n");
                end
            end else if (op == "F") begin
                got = $fscanf(fin, "%s %d", which, ctr);
                f_which  = (which == "s") ? 1 : (which == "l") ? 2 : 3;
                f_client = (which == "m") ? 3'd0 : (which == "c") ? 3'd1 : (which == "p") ? 3'd3 : 3'd4;
                f_after = ctr;
            end else if (op == "D") begin
                got = $fscanf(fin, "%s %d", which, ctr);
                // The leaves are the lower half of the tree's memory, the spine the upper.
                dut.u_spine.u_tree.mem[{which != "L", ctr[7:0], 2'd3}] = dut.u_spine.u_tree.mem[{which != "L", ctr[7:0], 2'd3}] ^ 32'd1;
            end else begin
                $fatal(1, "unknown step '%s'", op);
            end
            @(negedge clk);
        end
    end
endmodule
