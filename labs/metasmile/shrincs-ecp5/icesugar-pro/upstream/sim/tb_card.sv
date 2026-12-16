// tb_card.sv -- the signer as a card's image (signer_card) with the
// block-RAM stand-in for its memory, driven through its UART pins and
// nothing else. The testbench knows no protocol: it is told bytes to put
// on the line and prints the bytes that come back, so the host library
// that talks to a board talks to this the same way.
//
// Steps come in on standard input, one a line; every step is answered
// with one line on standard output:
//     T <hex bytes>      put the bytes on the line back to back; answered with
//                        "R <hex bytes>", what came back (nothing, if nothing
//                        came in WAIT clocks)
//     w <count>          wait that many clocks (decimal)
//     r                  reset the device (its memory keeps what it holds)
//     x <hex aavv>       damage the memory: byte aa becomes vv
//     f                  the memory fails to answer its next access
//     d <hex depth>      damage what the signer prepared: a bit of the leaf at that depth
//     o <0|1>            the oscillators the seed is made from run, or are stuck
//     q                  end
// Anything but T is answered with "." ("#reset" for r).
`timescale 1ns / 1ps
module tb_card;
    parameter XMSS_HEIGHT = 9;
    parameter FORS_HEIGHT = 13;
    parameter CORES = 1;
    parameter TEST = 1;
    parameter CLK_HZ = 100000000;
    parameter BAUD = 12500000;          // eight clocks to a bit: a simulation's line is as fast as the bridge allows
    parameter RSP_AW = 11;
    parameter WAIT = 40000;             // clocks without a first byte before a request counts as unanswered
    localparam integer CPB = CLK_HZ / BAUD;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    always #5 clk = ~clk;

    reg         rxd = 1'b1;
    wire        txd;
    wire        busy, nv_bad;
    wire [1:0]  state;
    wire        nv_req, nv_we, nv_ack, nv_fail, nv_fail_ram;
    reg         fail_next = 1'b0;
    wire [16:0] nv_addr;
    wire [7:0]  nv_wdata, nv_rdata;

    // ---- a stand-in for the oscillators the seed is made from: a bit that changes as a
    // shift register says while they are enabled, or does not change at all ("stuck") ----
    wire       osc_en;
    reg [30:0] osc = 31'h2f6e2b1;
    reg        osc_stuck = 1'b0;
    always @(posedge clk) if (osc_en && !osc_stuck) osc <= {osc[29:0], osc[30] ^ osc[27]};

    signer_card #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .XMSS_HEIGHT(XMSS_HEIGHT), .FORS_HEIGHT(FORS_HEIGHT),
                  .CORES(CORES), .TEST(TEST), .BUILD_HASH(64'h0123456789abcdef), .DIRTY(0),
                  .SUBSTRATE(8'd2), .FRAM_BYTES(8192), .RSP_AW(RSP_AW)) dut (
        .clk(clk), .rst(rst), .uart_rxd(rxd), .uart_txd(txd), .state_o(state), .busy_o(busy),
        .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_ack(nv_ack),
        .nv_rdata(nv_rdata), .nv_fail(nv_fail), .nv_bad(nv_bad), .osc_en(osc_en), .osc_bit(osc[0]));

    nv_ram u_nv (.clk(clk), .rst(rst), .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr),
                 .nv_wdata(nv_wdata), .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail_ram));
    assign nv_fail = nv_fail_ram || fail_next;
    always @(posedge clk) if (nv_ack) fail_next <= 1'b0;

    // ---- the line out of the device: bytes as they come ---------------------------
    reg [7:0] came [$];
    reg       coming = 1'b0;            // in the middle of a byte
    integer   since = 0;                // clocks since the last byte ended
    reg [7:0] sh;
    integer   k;
    always begin
        @(negedge txd);
        coming = 1'b1;
        repeat (CPB / 2) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin
            repeat (CPB) @(posedge clk);
            sh = {txd, sh[7:1]};
        end
        repeat (CPB) @(posedge clk);
        if (txd) came.push_back(sh);                    // a byte without its stop bit is not one
        coming = 1'b0;
        since = 0;
    end
    always @(posedge clk) if (!coming) since <= since + 1;

    // ---- the line into the device ------------------------------------------------------
    task automatic put_byte(input [7:0] b);
        integer n;
        begin
            @(negedge clk);
            rxd = 1'b0;
            repeat (CPB) @(negedge clk);
            for (n = 0; n < 8; n = n + 1) begin
                rxd = b[n];
                repeat (CPB) @(negedge clk);
            end
            rxd = 1'b1;
            repeat (CPB - 1) @(negedge clk);
        end
    endtask

    string  text, op, hex, out;
    integer val, i, got, waited;

    initial begin
        // Memories hold anything at power-up: not the zeros a simulator gives
        // them, which would hide a read of something never written.
        for (i = 0; i < 8192; i = i + 1) dut.u_app.u_signer.u_signature.u_sig.mem[i] = 8'ha5 ^ i[7:0];
        for (i = 0; i < 576; i = i + 1) begin
            dut.u_bridge.u_transport_rx.frame_buf[i] = 8'h77 ^ i[7:0];
            dut.u_bridge.u_transport_tx.frame_buf[i] = 8'h88 ^ i[7:0];
        end
        for (i = 0; i < (1 << RSP_AW); i = i + 1) dut.u_window.u_response.mem[i] = 32'hbadc0de5 ^ i;
        for (i = 0; i < 128; i = i + 1) dut.u_window.u_queue.mem[i] = 32'h0ddba115 ^ i;
        for (i = 0; i < 256; i = i + 1) begin
            dut.u_app.u_signer.u_chains.u_val.mem[i] = 32'hdeadbeef ^ {i[7:0], i[7:0], i[7:0], i[7:0]};
            dut.u_app.u_signer.u_spine.u_tree.mem[i]        = 32'hc001d00d ^ {24'd0, i[7:0]};
            dut.u_app.u_signer.u_spine.u_tree.mem[1024 + i] = 32'hfeedface ^ {24'd0, i[7:0]};
            u_nv.u_mem.mem[i]                      = 8'h3c ^ i[7:0];
            if (i < 64) begin
                dut.u_app.u_km.g_km[0].u_lane.mem[i] = 8'h5a ^ i[7:0];
                dut.u_app.u_km.g_km[1].u_lane.mem[i] = 8'h69 ^ i[7:0];
                dut.u_app.u_km.g_km[2].u_lane.mem[i] = 8'h96 ^ i[7:0];
                dut.u_app.u_km.g_km[3].u_lane.mem[i] = 8'hc3 ^ i[7:0];
            end
        end
        repeat (8) @(negedge clk);
        rst = 1'b0;
        forever begin
            if ($fgets(text, 32'h8000_0000) == 0) $finish;
            got = $sscanf(text, "%s", op);
            if (got != 1) continue;
            if (op == "T") begin
                got = $sscanf(text, "%s %s", op, hex);
                came.delete();
                for (i = 0; i < hex.len() / 2; i = i + 1) put_byte(8'(hex.substr(2 * i, 2 * i + 1).atohex()));
                waited = 0;
                // What comes back has ended when the line has been still for four bytes' time.
                while (!(came.size() != 0 && !coming && since > 40 * CPB)
                       && !(came.size() == 0 && !coming && waited > WAIT)) begin
                    @(negedge clk);
                    waited = waited + 1;
                end
                out = "";
                for (i = 0; i < came.size(); i = i + 1) out = {out, $sformatf("%02x", came[i])};
                $display("R %s", out);
            end else if (op == "w") begin
                got = $sscanf(text, "%s %d", op, val);
                repeat (val) @(negedge clk);
                $display(".");
            end else if (op == "r") begin
                rst = 1'b1;
                repeat (4) @(negedge clk);
                rst = 1'b0;
                $display("#reset");
            end else if (op == "x") begin
                got = $sscanf(text, "%s %h", op, val);
                u_nv.u_mem.mem[val[15:8]] = val[7:0];
                $display(".");
            end else if (op == "f") begin
                fail_next = 1'b1;
                $display(".");
            end else if (op == "d") begin
                got = $sscanf(text, "%s %h", op, val);
                dut.u_app.u_signer.u_spine.u_tree.mem[{1'b0, val[7:0], 2'd3}] = dut.u_app.u_signer.u_spine.u_tree.mem[{1'b0, val[7:0], 2'd3}] ^ 32'd1;
                $display(".");
            end else if (op == "o") begin
                got = $sscanf(text, "%s %d", op, val);
                osc_stuck = val[0];
                $display(".");
            end else if (op == "q") begin
                $finish;
            end else begin
                $fatal(1, "bad step '%s'", op);
            end
            $fflush();
        end
    end
endmodule
