`default_nettype none
// Byte-serial CRC32 (reflected, poly 0xEDB88320). One step per clock.
module w_crc32 (
    input  wire [31:0] crc_in,
    input  wire [7:0]  byte_in,
    output wire [31:0] crc_out
);
    function [31:0] step(input [31:0] c, input [7:0] b);
        integer i;
        reg [31:0] x;
        begin
            x = c ^ {24'h0, b};
            for (i = 0; i < 8; i = i + 1) begin
                x = x[0] ? ((x >> 1) ^ 32'hEDB8_8320) : (x >> 1);
            end
            step = x;
        end
    endfunction

    assign crc_out = step(crc_in, byte_in);
endmodule
`default_nettype wire
