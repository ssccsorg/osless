// tb_pool.sv -- the pool of SHA-256 cores (sha_pool) by itself: request
// frames go in as fast or as slowly as told, response frames are taken
// as fast or as slowly as told, and what comes out is printed with the
// clock it finished on.
//
// +script=<file>, one step per line:
//     c <64 hex digits>   the client's state, written into every core
//     q <hex words>       a request frame: 8 hex digits a word, the header first
//     g <0|1>             requests' beats back to back, or with pauses
//     t <0|1|2>           responses not taken, taken at once, taken now and then
//     l <hex count>       wait until that many responses in all have come out
//     w <hex count>       wait that many clocks
// Prints:
//     A <clock> <hex words>   a response frame, whole, and the clock its last beat was taken
//     B <clock>               at the end: whether the pool says a frame was bad, and the clock
`timescale 1ns / 1ps
module tb_pool;
    parameter N = 2;

    reg          clk = 1'b0;
    reg          rst = 1'b1;
    always #5 clk = ~clk;
    longint      cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    reg  [255:0] ctx = 256'd0;
    reg          s_tvalid = 1'b0, s_tlast = 1'b0;
    reg  [31:0]  s_tdata = 32'd0;
    wire         s_tready;
    wire         m_tvalid, m_tlast, bad;
    wire [31:0]  m_tdata;
    reg          m_tready = 1'b1;

    reg          ctx_we = 1'b0;
    reg  [2:0]   ctx_at = 3'd0;
    sha_pool #(.N(N)) dut (
        .clk(clk), .rst(rst), .ctx_we(ctx_we), .ctx_at(ctx_at), .ctx_data(ctx[255:224]),
        .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tdata(s_tdata), .s_tlast(s_tlast),
        .m_tvalid(m_tvalid), .m_tready(m_tready), .m_tdata(m_tdata), .m_tlast(m_tlast), .bad(bad));

    // ---- requests: a queue of beats, fed as they are taken --------------------------
    reg [32:0]  src [$];                // bit 32 = the last of a frame
    reg         fired = 1'b0;
    integer     gaps = 0;
    reg [15:0]  lfsr = 16'hace1;
    always @(posedge clk) begin
        fired <= s_tvalid && s_tready;
        lfsr  <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    end
    always @(negedge clk) begin
        if (fired) void'(src.pop_front());
        if (src.size() != 0 && !rst && (gaps == 0 || lfsr[1:0] == 2'd0 || (s_tvalid && !fired))) begin
            s_tvalid = 1'b1;
            s_tdata  = src[0][31:0];
            s_tlast  = src[0][32];
        end else begin
            s_tvalid = 1'b0;
        end
    end

    // ---- responses -----------------------------------------------------------------------
    integer take = 1;
    integer answers = 0;
    string  line = "";
    always @(negedge clk) m_tready = (take == 1) || (take == 2 && lfsr[4:2] == 3'd0);
    always @(posedge clk) begin
        if (m_tvalid && m_tready && !rst) begin
            line = {line, $sformatf("%08x", m_tdata)};
            if (m_tlast) begin
                $display("A %0d %s", cyc, line);
                line = "";
                answers = answers + 1;
            end
        end
    end

    string  script, op, hex;
    integer fd, val, i, got, waited;

    initial begin
        if (!$value$plusargs("script=%s", script)) $fatal(1, "no +script");
        fd = $fopen(script, "r");
        if (fd == 0) $fatal(1, "cannot open '%s'", script);
        repeat (4) @(negedge clk);
        rst = 1'b0;
        while ($fscanf(fd, "%s", op) == 1) begin
            if (op == "q") begin
                got = $fscanf(fd, "%s", hex);
                for (i = 0; i < hex.len() / 8; i = i + 1)
                    src.push_back({(i == hex.len() / 8 - 1), 32'(hex.substr(8 * i, 8 * i + 7).atohex())});
            end else if (op == "c") begin
                got = $fscanf(fd, "%h", ctx);
                for (i = 0; i < 8; i = i + 1) begin
                    ctx_we = 1'b1;
                    ctx_at = i[2:0];
                    @(negedge clk);
                    ctx = {ctx[223:0], ctx[255:224]};
                end
                ctx_we = 1'b0;
            end else begin
                got = $fscanf(fd, "%h", val);
                if (op == "g") gaps = val;
                else if (op == "t") take = val;
                else if (op == "w") repeat (val) @(negedge clk);
                else if (op == "l") begin
                    waited = 0;
                    while (answers < val) begin
                        @(negedge clk);
                        waited = waited + 1;
                        if (waited > 4000000) $fatal(1, "waited four million clocks for response %0d", val);
                    end
                end else $fatal(1, "bad step '%s'", op);
            end
        end
        repeat (20) @(negedge clk);
        $display("B %0d %0d", bad, cyc);
        $finish;
    end
endmodule
