// tb_app.sv -- the signer as an application (signer_app) with the
// block-RAM stand-in for its memory: requests go in on its stream,
// responses are taken from its stream as fast or as slowly as told, and
// its page is read and written. Prints what comes out.
//
// +script=<file>, one step per line:
//     q <hex bytes>      put a frame in the queue of requests (its last byte is marked the last)
//     g <0|1>            the requests' bytes back to back, or with pauses between them
//     t <0|1|2|3>        responses are not taken, taken at once, taken now and then, or
//                        taken all but for the last byte of each
//     l <hex count>      wait until that many responses in all have come out
//     e <hex 0>          wait until the queue of requests is empty
//     i <hex 0>          wait until the device is doing nothing
//     w <hex count>      wait that many clocks
//     R <hex addr>       read a word of the page
//     W <hex addr> <hex data>   write one
//     r <hex count>      wait that many clocks, then reset the device (its memory keeps
//                        what it holds: power to the logic lost, not to the memory), and
//                        wait until it has done what it does at power-up
//     h <hex count>      the same, without that wait: for a second reset to fall into it
//     P <hex count>      wait until the device begins to store a key it has made, that many
//                        clocks more, then reset it as "r" does
//     x <hex aavv>       damage the memory: byte aa becomes vv
//     f <hex 0>          the memory fails to answer its next access
//     d <hex depth>      damage what the signer prepared: a bit of the leaf at that depth
//     o <0|1>            the oscillators the seed is made from run, or are stuck
// Prints:
//     A <hex bytes>              a response, whole
//     R <addr> <data> <resp>     a read's answer (resp 0 = OKAY, 2 = SLVERR)
//     W <addr> <resp>            a write's
//     #reset
`timescale 1ns / 1ps
module tb_app;
    parameter XMSS_HEIGHT = 9;
    parameter FORS_HEIGHT = 13;
    parameter CORES = 1;
    parameter TEST = 1;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    always #5 clk = ~clk;

    reg  [7:0]  awaddr = 0, araddr = 0;
    reg         awvalid = 0, wvalid = 0, bready = 0, arvalid = 0, rready = 0;
    reg  [31:0] wdata = 0;
    wire        awready, wready, bvalid, arready, rvalid;
    wire [1:0]  bresp, rresp;
    wire [31:0] rdata;

    reg         s_tvalid = 1'b0, s_tlast = 1'b0;
    reg  [7:0]  s_tdata = 8'd0;
    wire        s_tready;
    wire        m_tvalid, m_tlast;
    wire [7:0]  m_tdata;
    reg         m_tready = 1'b1;

    wire        busy;
    wire [1:0]  state;
    wire        nv_req, nv_we, nv_ack, nv_fail, nv_fail_ram;
    reg         fail_next = 1'b0;
    reg         bad_root = 1'b0;        // the next key made gets a wrong stateless root, just before it is checked
    wire [16:0] nv_addr;
    wire [7:0]  nv_wdata, nv_rdata;

    // ---- a stand-in for the oscillators the seed is made from: a bit that changes as a
    // shift register says while they are enabled, or does not change at all ("stuck") ----
    wire       osc_en;
    reg [30:0] osc = 31'h2f6e2b1;
    reg        osc_stuck = 1'b0;
    always @(posedge clk) if (osc_en && !osc_stuck) osc <= {osc[29:0], osc[30] ^ osc[27]};

    signer_app #(.CLK_HZ(100000000), .XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT), .CORES(CORES),
                 .TEST(TEST)) dut (
        .clk(clk), .rst(rst),
        .s_axil_awaddr(awaddr), .s_axil_awvalid(awvalid), .s_axil_awready(awready),
        .s_axil_wdata(wdata), .s_axil_wstrb(4'hf), .s_axil_wvalid(wvalid), .s_axil_wready(wready),
        .s_axil_bresp(bresp), .s_axil_bvalid(bvalid), .s_axil_bready(bready),
        .s_axil_araddr(araddr), .s_axil_arvalid(arvalid), .s_axil_arready(arready),
        .s_axil_rdata(rdata), .s_axil_rresp(rresp), .s_axil_rvalid(rvalid), .s_axil_rready(rready),
        .s_axis_tvalid(s_tvalid), .s_axis_tready(s_tready), .s_axis_tdata(s_tdata), .s_axis_tlast(s_tlast),
        .m_axis_tvalid(m_tvalid), .m_axis_tready(m_tready), .m_axis_tdata(m_tdata), .m_axis_tlast(m_tlast),
        .state_o(state), .busy_o(busy), .mem_bad_o(), .osc_en(osc_en), .osc_bit(osc[0]),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_ack(nv_ack),
        .nv_rdata(nv_rdata), .nv_fail(nv_fail));

    nv_ram u_nv (.clk(clk), .rst(rst), .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr),
                 .nv_wdata(nv_wdata), .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail_ram));
    assign nv_fail = nv_fail_ram || fail_next;
    always @(posedge clk) if (nv_ack) fail_next <= 1'b0;
    // (As if the hashing of the key's stateless root had gone wrong: the root is in the key
    // memory, and the key maker has not yet asked for the key to be checked.)
    always @(negedge clk) begin
        if (bad_root && dut.u_maker.k == 3'd5 && !dut.u_maker.asked) begin
            dut.u_km.g_km[3].u_lane.mem[12] = dut.u_km.g_km[3].u_lane.mem[12] ^ 8'd1;
            bad_root = 1'b0;
        end
    end

    // ---- the requests: a queue of bytes, fed to the stream as it takes them ----
    reg [8:0]  src [$];                 // the bytes waiting, bit 8 = the last of a frame
    reg        fired = 1'b0;
    integer    gaps = 0;
    reg [15:0] lfsr = 16'hace1;
    always @(posedge clk) begin
        fired <= s_tvalid && s_tready;
        lfsr  <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    end
    always @(negedge clk) begin
        if (fired) void'(src.pop_front());
        if (src.size() != 0 && !rst && (gaps == 0 || lfsr[1:0] == 2'd0 || (s_tvalid && !fired))) begin
            s_tvalid = 1'b1;
            s_tdata  = src[0][7:0];
            s_tlast  = src[0][8];
        end else begin
            s_tvalid = 1'b0;
        end
    end

    // ---- the responses: taken as told, printed whole --------------------------
    integer take = 1;                   // 0 never, 1 always, 2 now and then, 3 all but a response's last byte,
                                        // 4 a response's first thirty bytes and no more
    integer answers = 0;
    string  line = "";
    always @(negedge clk) m_tready = (take == 1) || (take == 2 && lfsr[4:2] == 3'd0) || (take == 3 && !m_tlast)
                                     || (take == 4 && line.len() < 60);
    always @(posedge clk) begin
        if (m_tvalid && m_tready && !rst) begin
            line = {line, $sformatf("%02x", m_tdata)};
            if (m_tlast) begin
                $display("A %s", line);
                line = "";
                answers = answers + 1;
            end
        end
    end

    // ---- the page -------------------------------------------------------------------
    task automatic page_write(input [7:0] addr, input [31:0] data);
        begin
            @(negedge clk);
            awaddr = addr; wdata = data; awvalid = 1'b1; wvalid = 1'b1;
            #1;
            while (!(awready && wready)) begin @(negedge clk); #1; end
            @(negedge clk);
            awvalid = 1'b0; wvalid = 1'b0; bready = 1'b1;
            while (!bvalid) @(negedge clk);
            $display("W %02x %0d", addr, bresp);
            @(negedge clk);
            bready = 1'b0;
        end
    endtask
    task automatic page_read(input [7:0] addr);
        begin
            @(negedge clk);
            araddr = addr; arvalid = 1'b1;
            #1;
            while (!arready) begin @(negedge clk); #1; end
            @(negedge clk);
            arvalid = 1'b0; rready = 1'b1;
            while (!rvalid) @(negedge clk);
            $display("R %02x %08x %0d", addr, rdata, rresp);
            @(negedge clk);
            rready = 1'b0;
        end
    endtask

    string  script, op, hex;
    integer fd, val, val2, i, got, waited;

    initial begin
        if (!$value$plusargs("script=%s", script)) $fatal(1, "no +script");
        fd = $fopen(script, "r");
        if (fd == 0) $fatal(1, "cannot open '%s'", script);
        // Memories hold anything at power-up: not the zeros a simulator gives
        // them, which would hide a read of something never written.
        for (i = 0; i < 8192; i = i + 1) dut.u_signer.u_signature.u_sig.mem[i] = 8'ha5 ^ i[7:0];
        for (i = 0; i < 256; i = i + 1) begin
            dut.u_signer.u_chains.u_val.mem[i] = 32'hdeadbeef ^ {i[7:0], i[7:0], i[7:0], i[7:0]};
            dut.u_signer.u_spine.u_tree.mem[i]        = 32'hc001d00d ^ {24'd0, i[7:0]};
            dut.u_signer.u_spine.u_tree.mem[1024 + i] = 32'hfeedface ^ {24'd0, i[7:0]};
            u_nv.u_mem.mem[i]                = 8'h3c ^ i[7:0];
            if (i < 64) begin
                dut.u_km.g_km[0].u_lane.mem[i] = 8'h5a ^ i[7:0];
                dut.u_km.g_km[1].u_lane.mem[i] = 8'h69 ^ i[7:0];
                dut.u_km.g_km[2].u_lane.mem[i] = 8'h96 ^ i[7:0];
                dut.u_km.g_km[3].u_lane.mem[i] = 8'hc3 ^ i[7:0];
            end
        end
        repeat (8) @(negedge clk);
        rst = 1'b0;
        while (busy) @(negedge clk);                 // it reads its memory first
        while ($fscanf(fd, "%s", op) == 1) begin
            if (op == "q") begin
                got = $fscanf(fd, "%s", hex);
                for (i = 0; i < hex.len() / 2; i = i + 1)
                    src.push_back({(i == hex.len() / 2 - 1), 8'(hex.substr(2 * i, 2 * i + 1).atohex())});
            end else if (op == "W") begin
                got = $fscanf(fd, "%h %h", val, val2);
                page_write(val[7:0], val2);
            end else begin
                got = $fscanf(fd, "%h", val);
                if (op == "g") gaps = val;
                else if (op == "t") take = val;
                else if (op == "l") begin
                    waited = 0;
                    while (answers < val) begin
                        @(negedge clk);
                        waited = waited + 1;
                        if (waited > 80000000) $fatal(1, "waited 80 million clocks for response %0d", val);
                    end
                end else if (op == "e") begin
                    waited = 0;
                    while (src.size() != 0 || s_tvalid) begin
                        @(negedge clk);
                        waited = waited + 1;
                        if (waited > 80000000) $fatal(1, "a request was not taken in 80 million clocks");
                    end
                end else if (op == "i") begin
                    @(negedge clk);
                    while (busy) @(negedge clk);
                end else if (op == "w") repeat (val) @(negedge clk);
                else if (op == "R") page_read(val[7:0]);
                else if (op == "r" || op == "h" || op == "P") begin
                    if (op == "P") begin
                        waited = 0;
                        while (!dut.cmd_provision) begin
                            @(negedge clk);
                            waited = waited + 1;
                            if (waited > 80000000) $fatal(1, "no key was stored in 80 million clocks");
                        end
                    end
                    repeat (val) @(negedge clk);
                    rst = 1'b1;
                    src.delete();
                    line = "";
                    repeat (4) @(negedge clk);
                    rst = 1'b0;
                    $display("#reset");
                    @(negedge clk);
                    if (op != "h") while (busy) @(negedge clk);
                end else if (op == "x") u_nv.u_mem.mem[val[15:8]] = val[7:0];
                else if (op == "f") fail_next = 1'b1;
                else if (op == "k") bad_root = 1'b1;
                else if (op == "o") osc_stuck = val[0];
                else if (op == "d")
                    dut.u_signer.u_spine.u_tree.mem[{1'b0, val[7:0], 2'd3}] = dut.u_signer.u_spine.u_tree.mem[{1'b0, val[7:0], 2'd3}] ^ 32'd1;
                else $fatal(1, "bad step '%s'", op);
            end
        end
        repeat (200) @(negedge clk);
        $finish;
    end

    // Nothing happening for a long time: something is stuck.
    integer quiet = 0;
    integer seen = 0;
    always @(posedge clk) begin
        quiet <= (answers != seen || !busy) ? 0 : quiet + 1;
        seen  <= answers;
        if (quiet > 60000000) $fatal(1, "busy for 60 million clocks, after %0d responses", answers);
    end
endmodule
