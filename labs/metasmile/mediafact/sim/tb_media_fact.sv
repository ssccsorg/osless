// Exercise the whole fixture proof: framebuffer, LCD pixel tap, fact engine,
// expected-ROM comparison, and the binary UART report. The compiled image is
// compared against build/expected_good.hex, so FLIP_ENABLE=1 must refuse.
`timescale 1ns / 1ps
module tb_media_fact #(
    parameter integer FLIP_ENABLE = 0,
    parameter integer ORIGIN_SEL = 0
);
    localparam integer DIV = 25_000_000 / 115200;

    reg clk = 1'b0;
    always #20 clk = ~clk;

    wire uart_tx, led_g;
    wire lcd_rst_n, lcd_cs_n, lcd_dc, lcd_sck, lcd_mosi;

    media_fact_top #(
        .FLIP_ENABLE(FLIP_ENABLE),
        .ORIGIN_SEL(ORIGIN_SEL),
        .EXPECTED_FILE("build/expected_good.hex")
    ) dut (
        .clk(clk),
        .uart_tx(uart_tx),
        .led_g(led_g),
        .lcd_rst_n(lcd_rst_n),
        .lcd_cs_n(lcd_cs_n),
        .lcd_dc(lcd_dc),
        .lcd_sck(lcd_sck),
        .lcd_mosi(lcd_mosi)
    );

    reg [7:0] rx [0:106];
    integer rx_count = 0;

    initial begin : uart_receiver
        integer i;
        reg [7:0] b;
        wait (uart_tx == 1'b1);
        forever begin
            @(negedge uart_tx);
            repeat (DIV + DIV / 2) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                b[i] = uart_tx;
                repeat (DIV) @(posedge clk);
            end
            if (rx_count < 107) begin
                rx[rx_count] = b;
                rx_count = rx_count + 1;
            end
        end
    end

    reg [31:0] want [0:35];
    string expected_file;
    integer want_flags;
    integer timeout;
    integer k;
    reg [31:0] hash_word, id_word;
    reg [15:0] coord_word;

    initial begin
        if (!$value$plusargs("expected=%s", expected_file))
            $fatal(1, "missing +expected=");
        if (!$value$plusargs("flags=%d", want_flags))
            $fatal(1, "missing +flags=");
        $readmemh(expected_file, want);

        timeout = 0;
        while (rx_count < 107 && timeout < 25_000_000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (rx_count < 107)
            $fatal(1, "no complete report after %0d clocks; received %0d bytes", timeout, rx_count);
        if (rx[0] !== 8'hA5 || rx[1] !== 8'h01)
            $fatal(1, "bad report header %02x %02x", rx[0], rx[1]);
        if (rx[2] !== want_flags[7:0])
            $fatal(1, "flags %02x, expected %02x", rx[2], want_flags[7:0]);

        for (k = 0; k < 8; k = k + 1) begin
            hash_word = {rx[3 + 4*k], rx[4 + 4*k], rx[5 + 4*k], rx[6 + 4*k]};
            if (hash_word !== want[k])
                $fatal(1, "content hash word %0d is %08x, expected %08x", k, hash_word, want[k]);
            id_word = {rx[35 + 4*k], rx[36 + 4*k], rx[37 + 4*k], rx[38 + 4*k]};
            if (id_word !== want[8 + k])
                $fatal(1, "content id word %0d is %08x, expected %08x", k, id_word, want[8 + k]);
        end
        for (k = 0; k < 20; k = k + 1) begin
            coord_word = {rx[67 + 2*k], rx[68 + 2*k]};
            if (coord_word[13:0] !== want[16 + k][13:0])
                $fatal(1, "coordinate %0d is %0d, expected %0d", k, coord_word, want[16 + k]);
        end
        $display("TOP ok: report header, flags, hash, id, and coordinates agree");
        $finish;
    end
endmodule
