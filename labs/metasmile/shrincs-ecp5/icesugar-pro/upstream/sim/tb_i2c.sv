// tb_i2c.sv -- nv_i2c against the FRAM model.
//
// +in=<file>, one step per line:
//     w <hex addr> <hex byte>     write
//     r <hex addr> 0              read
//     m <mode> 0                  the part from now on: 0 normal, 1 absent, 2 write-protected
//     p <hex addr> 0              look straight into the part's memory, not through the bus
//     g <hex clocks> 0            from now on, leave this many clocks between an answer and the next request
//     t 0 0                       let the bus come to rest, then report it
//     k <hex clocks> 0            that many clocks from now, the logic is reset (the part is not): it
//                                 lets go of the bus wherever it is. The request then in hand is
//                                 answered "K" and not otherwise, and reads and writes after it are
//                                 not made (each is answered "S") until:
//     c 0 0                       carry on (and a reset still to come is called off)
// Prints, for each read or write:  A <fail> <byte read>   for each look:  P <byte>
// and for each "t":  T <STARTs> <STOPs> <shortest clock low> <shortest clock high> <shortest bus-free time>
// (counts since the last "t"; times in clocks, since the beginning).
`timescale 1ns / 1ps
module tb_i2c;
    parameter [15:0] BASE = 16'h0000;

    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg         nv_req = 1'b0, nv_we = 1'b0;
    reg  [16:0] nv_addr = 17'd0;
    reg  [7:0]  nv_wdata = 8'd0;
    wire        nv_ack, nv_fail, scl_oe, sda_oe, fram_oe;
    wire [7:0]  nv_rdata;
    reg         present = 1'b1, wp = 1'b0;

    always #5 clk = ~clk;

    // The bus: pulled up, pulled down by whoever drives.
    wire scl = !scl_oe;
    wire sda = !sda_oe && !fram_oe;

    nv_i2c #(.CLK_HZ(4000000), .I2C_HZ(100000), .BASE(BASE)) dut (
        .clk(clk), .rst(rst), .nv_req(nv_req), .nv_we(nv_we), .nv_addr(nv_addr), .nv_wdata(nv_wdata),
        .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail), .scl_oe(scl_oe), .sda_oe(sda_oe), .sda_i(sda));

    i2c_fram fram (.scl(scl), .sda(sda), .sda_oe(fram_oe), .present(present), .wp(wp));

    // ---- watching the bus ---------------------------------------------------------
    longint cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;
    integer starts = 0, stops = 0;
    longint t_fall = -1, t_rise = -1, t_stop = -1;
    longint min_low = 1000000, min_high = 1000000, min_free = 1000000;
    always @(negedge sda) if (scl) begin
        starts = starts + 1;
        if (t_stop >= 0 && cyc - t_stop < min_free) min_free = cyc - t_stop;
        t_stop = -1;
    end
    always @(posedge sda) if (scl) begin
        stops  = stops + 1;
        t_stop = cyc;
    end
    always @(negedge scl) begin
        if (t_rise >= 0 && cyc - t_rise < min_high) min_high = cyc - t_rise;
        t_fall = cyc;
    end
    always @(posedge scl) begin
        if (t_fall >= 0 && cyc - t_fall < min_low) min_low = cyc - t_fall;
        t_rise = cyc;
    end

    string  path, op;
    integer fd, a, b, got;
    integer gap = 3;
    longint kill_at = -1;
    reg     killed = 1'b0;
    reg     skipping = 1'b0;
    always @(negedge clk) if (kill_at >= 0 && cyc >= kill_at) begin
        kill_at = -1;
        killed  = 1'b1;
        rst     = 1'b1;
        repeat (4) @(negedge clk);
        rst     = 1'b0;
    end

    initial begin
        if (!$value$plusargs("in=%s", path)) $fatal(1, "no +in");
        fd = $fopen(path, "r");
        if (fd == 0) $fatal(1, "cannot open '%s'", path);
        repeat (4) @(negedge clk);
        rst = 1'b0;
        forever begin
            got = $fscanf(fd, "%s %h %h", op, a, b);
            if (got != 3) $finish;
            if (op == "m") begin
                present = (a != 1);
                wp      = (a == 2);
            end else if (op == "p") begin
                $display("P %02x", fram.mem[a[12:0]]);
            end else if (op == "g") begin
                gap = a;
            end else if (op == "k") begin
                kill_at = cyc + a;
            end else if (op == "c") begin
                skipping = 1'b0;
                kill_at  = -1;                           // (one that has not come yet does not come)
            end else if (skipping) begin
                $display("S");
            end else if (op == "t") begin
                repeat (200) @(negedge clk);
                if (!scl || !sda) $fatal(1, "the bus is not at rest");
                $display("T %0d %0d %0d %0d %0d", starts, stops, min_low, min_high, min_free);
                starts = 0;
                stops  = 0;
            end else begin
                nv_we    = (op == "w");
                nv_addr  = a[16:0];
                nv_wdata = b[7:0];
                nv_req   = 1'b1;
                while (!nv_ack && !killed) @(negedge clk);
                if (killed) begin
                    $display("K");
                    nv_req   = 1'b0;
                    killed   = 1'b0;
                    skipping = 1'b1;
                    repeat (8) @(negedge clk);
                end else begin
                    $display("A %0d %02x", nv_fail, nv_rdata);
                    nv_req = 1'b0;
                    repeat (gap) @(negedge clk);
                end
            end
        end
    end

    initial begin
        repeat (40000000) @(posedge clk);
        $fatal(1, "timeout");
    end
endmodule
