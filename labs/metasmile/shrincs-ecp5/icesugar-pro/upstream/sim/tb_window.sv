// tb_window.sv -- the record window (rec_window) by itself: its bus is
// written and read, responses are pushed into it as a stream, and the
// requests that come out of it are taken as fast or as slowly as told.
//
// +script=<file>, one step per line:
//     W <hex addr> <hex data>   write a word
//     R <hex addr>              read one
//     s <hex bytes>             a response for the window to take (its last byte is marked the last)
//     g <0|1>                   the responses' bytes back to back, or with pauses between them
//     t <0|1|2>                 requests out are not taken, taken at once, taken now and then
//     e <hex 0>                 wait until every response given has been taken by the window
//     w <hex count>             wait that many clocks
//     r <hex 0>                 reset
// Prints:
//     W <addr> <resp>           a write's answer (0 OKAY, 2 SLVERR)
//     R <addr> <data> <resp>    a read's
//     Q <hex bytes>             a request that came out, whole
//     #reset
`timescale 1ns / 1ps
module tb_window;
    parameter REQ_WORDS = 10;
    parameter QUEUE_AW = 5;
    parameter RSP_AW = 4;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    always #5 clk = ~clk;

    reg  [11:0] awaddr = 0, araddr = 0;
    reg         awvalid = 0, wvalid = 0, bready = 0, arvalid = 0, rready = 0;
    reg  [31:0] wdata = 0;
    wire        awready, wready, bvalid, arready, rvalid;
    wire [1:0]  bresp, rresp;
    wire [31:0] rdata;
    wire        q_tvalid, q_tlast;
    wire [7:0]  q_tdata;
    reg         q_tready = 1'b1;
    reg         s_tvalid = 1'b0, s_tlast = 1'b0;
    reg  [7:0]  s_tdata = 8'd0;
    wire        s_tready;

    rec_window #(.REQ_WORDS(REQ_WORDS), .QUEUE_AW(QUEUE_AW), .RSP_AW(RSP_AW)) dut (
        .clk(clk), .rst(rst),
        .s_axil_awaddr(awaddr), .s_axil_awvalid(awvalid), .s_axil_awready(awready),
        .s_axil_wdata(wdata), .s_axil_wstrb(4'hf), .s_axil_wvalid(wvalid), .s_axil_wready(wready),
        .s_axil_bresp(bresp), .s_axil_bvalid(bvalid), .s_axil_bready(bready),
        .s_axil_araddr(araddr), .s_axil_arvalid(arvalid), .s_axil_arready(arready),
        .s_axil_rdata(rdata), .s_axil_rresp(rresp), .s_axil_rvalid(rvalid), .s_axil_rready(rready),
        .m_axis_tvalid(q_tvalid), .m_axis_tready(q_tready), .m_axis_tdata(q_tdata), .m_axis_tlast(q_tlast),
        .s_axis_tvalid(s_tvalid), .s_axis_tready(s_tready), .s_axis_tdata(s_tdata), .s_axis_tlast(s_tlast));

    // ---- responses for the window: a queue of bytes, fed as it takes them ----
    reg [8:0]  src [$];                 // bit 8 = the last of a frame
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

    // ---- requests out of the window ----------------------------------------------
    integer take = 1;
    string  line = "";
    always @(negedge clk) q_tready = (take == 1) || (take == 2 && lfsr[4:2] == 3'd0);
    always @(posedge clk) begin
        if (q_tvalid && q_tready && !rst) begin
            line = {line, $sformatf("%02x", q_tdata)};
            if (q_tlast) begin
                $display("Q %s", line);
                line = "";
            end
        end
    end

    task automatic bus_write(input [11:0] addr, input [31:0] data);
        begin
            @(negedge clk);
            awaddr = addr; wdata = data; awvalid = 1'b1; wvalid = 1'b1;
            #1;
            while (!(awready && wready)) begin @(negedge clk); #1; end
            @(negedge clk);
            awvalid = 1'b0; wvalid = 1'b0; bready = 1'b1;
            while (!bvalid) @(negedge clk);
            $display("W %03x %0d", addr, bresp);
            @(negedge clk);
            bready = 1'b0;
        end
    endtask
    task automatic bus_read(input [11:0] addr);
        begin
            @(negedge clk);
            araddr = addr; arvalid = 1'b1;
            #1;
            while (!arready) begin @(negedge clk); #1; end
            @(negedge clk);
            arvalid = 1'b0; rready = 1'b1;
            while (!rvalid) @(negedge clk);
            $display("R %03x %08x %0d", addr, rdata, rresp);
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
        // Memories hold anything at power-up, not a simulator's zeros.
        for (i = 0; i < (1 << RSP_AW); i = i + 1) dut.u_response.mem[i] = 32'hbadc0de5 ^ i;
        for (i = 0; i < (1 << QUEUE_AW); i = i + 1) dut.u_queue.mem[i] = 32'h0ddba115 ^ i;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        while ($fscanf(fd, "%s", op) == 1) begin
            if (op == "s") begin
                got = $fscanf(fd, "%s", hex);
                for (i = 0; i < hex.len() / 2; i = i + 1)
                    src.push_back({(i == hex.len() / 2 - 1), 8'(hex.substr(2 * i, 2 * i + 1).atohex())});
            end else if (op == "W") begin
                got = $fscanf(fd, "%h %h", val, val2);
                bus_write(val[11:0], val2);
            end else begin
                got = $fscanf(fd, "%h", val);
                if (op == "g") gaps = val;
                else if (op == "t") take = val;
                else if (op == "R") bus_read(val[11:0]);
                else if (op == "w") repeat (val) @(negedge clk);
                else if (op == "e") begin
                    waited = 0;
                    while (src.size() != 0 || s_tvalid) begin
                        @(negedge clk);
                        waited = waited + 1;
                        if (waited > 1000000) $fatal(1, "a response was not taken in a million clocks");
                    end
                end else if (op == "r") begin
                    rst = 1'b1;
                    src.delete();
                    line = "";
                    repeat (4) @(negedge clk);
                    rst = 1'b0;
                    $display("#reset");
                end else $fatal(1, "bad step '%s'", op);
            end
        end
        repeat (400) @(negedge clk);
        $finish;
    end
endmodule
