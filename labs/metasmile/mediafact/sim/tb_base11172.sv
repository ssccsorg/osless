// Convert one 256-bit digest (eight 32-bit big-endian words in a file) and
// print the twenty base-11172 digits.
`timescale 1ns / 1ps
module tb_base11172;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst = 1'b1;
    reg        start = 1'b0;
    wire       busy, done;
    wire [279:0] coords;
    reg [31:0] words [0:7];
    reg [255:0] digest;
    string infile;
    integer i;

    base11172 dut (
        .clk(clk), .rst(rst), .start(start), .digest(digest),
        .busy(busy), .done(done), .coords(coords)
    );

    initial begin
        if (!$value$plusargs("in=%s", infile)) $fatal(1, "missing +in=");
        $readmemh(infile, words);
        digest = {words[0], words[1], words[2], words[3],
                  words[4], words[5], words[6], words[7]};

        repeat (4) @(negedge clk);
        rst = 1'b0;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        @(negedge clk);
        for (i = 0; i < 20; i = i + 1)
            $display("C %0d %0d", i, coords[279 - i*14 -: 14]);
        $finish;
    end
endmodule
