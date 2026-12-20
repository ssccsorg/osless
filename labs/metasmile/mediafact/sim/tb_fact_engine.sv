// Feed a payload file into fact_engine and print the hash, id digest, and
// twenty coordinate indices. The expected hex file is not involved here.
`timescale 1ns / 1ps
module tb_fact_engine #(parameter integer ORIGIN_SEL = 0);
    localparam integer MAX = 65536;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst = 1'b1;
    reg        start = 1'b0;
    reg [31:0] payload_len = 32'd0;
    reg        payload_valid = 1'b0;
    reg [7:0]  payload_data = 8'd0;
    wire       payload_ready;
    wire       busy, done;
    wire [255:0] result_hash, result_id;
    wire [279:0] result_coords;
    reg [7:0] mem [0:MAX-1];
    string infile;
    integer len, i;

    fact_engine #(.ORIGIN_SEL(ORIGIN_SEL)) dut (
        .clk(clk), .rst(rst), .start(start), .payload_len(payload_len),
        .payload_valid(payload_valid), .payload_data(payload_data),
        .payload_ready(payload_ready), .busy(busy), .done(done),
        .result_hash(result_hash), .result_id(result_id), .result_coords(result_coords)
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
        payload_len = len;
        @(negedge clk);
        start = 1'b0;

        i = 0;
        while (i < len) begin
            payload_valid = 1'b1;
            payload_data = mem[i];
            @(posedge clk);
            if (payload_ready) begin
                i = i + 1;
                @(negedge clk);
            end
        end
        payload_valid = 1'b0;

        wait (done);
        @(negedge clk);
        $display("H %064x", result_hash);
        $display("I %064x", result_id);
        for (i = 0; i < 20; i = i + 1)
            $display("C %0d %0d", i, result_coords[279 - i*14 -: 14]);
        $finish;
    end
endmodule
