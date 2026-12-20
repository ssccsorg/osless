// Feed one file of bytes into sha256_stream and print its digest.
`timescale 1ns / 1ps
module tb_sha256;
    localparam integer MAX = 65536;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst = 1'b1;
    reg        start = 1'b0;
    reg [31:0] msg_len = 32'd0;
    reg        in_valid = 1'b0;
    reg [7:0]  in_data = 8'd0;
    wire       in_ready;
    wire       done;
    wire [255:0] digest;

    reg [7:0] mem [0:MAX-1];
    string infile;
    integer len, i;

    sha256_stream dut (
        .clk(clk), .rst(rst), .start(start), .msg_len(msg_len),
        .in_valid(in_valid), .in_data(in_data), .in_ready(in_ready),
        .done(done), .digest(digest)
    );

    initial begin
        if (!$value$plusargs("in=%s", infile)) $fatal(1, "missing +in=");
        if (!$value$plusargs("len=%d", len)) $fatal(1, "missing +len=");
        if (len > MAX) $fatal(1, "len too large");
        if (len > 0) $readmemh(infile, mem);

        repeat (4) @(negedge clk);
        rst = 1'b0;
        @(negedge clk);
        start = 1'b1;
        msg_len = len;
        @(negedge clk);
        start = 1'b0;

        i = 0;
        while (i < len) begin
            in_valid = 1'b1;
            in_data = mem[i];
            @(posedge clk);
            if (in_ready) begin
                i = i + 1;
                @(negedge clk);
            end
        end
        in_valid = 1'b0;

        wait (done);
        @(negedge clk);
        $display("D %064x", digest);
        $finish;
    end
endmodule
