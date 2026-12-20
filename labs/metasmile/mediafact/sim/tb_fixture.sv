// Emit the fixture loader's write stream for the normal and flipped images.
`timescale 1ns / 1ps
module tb_fixture;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1;

    wire we0, we1, done0, done1;
    wire [13:0] addr0, addr1;
    wire [15:0] data0, data1;

    fixture_loader #(.FLIP_ENABLE(0)) u0 (
        .clk(clk), .rst(rst), .we(we0), .waddr(addr0), .wdata(data0), .done(done0)
    );
    fixture_loader #(.FLIP_ENABLE(1)) u1 (
        .clk(clk), .rst(rst), .we(we1), .waddr(addr1), .wdata(data1), .done(done1)
    );

    string out0, out1;
    integer fd0, fd1;

    initial begin
        if (!$value$plusargs("out0=%s", out0)) $fatal(1, "missing +out0=");
        if (!$value$plusargs("out1=%s", out1)) $fatal(1, "missing +out1=");
        fd0 = $fopen(out0, "w");
        fd1 = $fopen(out1, "w");
        if (fd0 == 0 || fd1 == 0) $fatal(1, "cannot open output files");
        repeat (4) @(negedge clk);
        rst = 1'b0;
        while (!done0 || !done1) begin
            @(posedge clk);
            if (we0) $fwrite(fd0, "%0d %04x\n", addr0, data0);
            if (we1) $fwrite(fd1, "%0d %04x\n", addr1, data1);
        end
        $fclose(fd0);
        $fclose(fd1);
        $display("FIX ok");
        $finish;
    end
endmodule
