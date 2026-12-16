// regio (UART <-> AXI4-Lite register bridge), brought in as source from the Blitz card's project
// (its rtl/regio/, 2026-12-07). Project code here: changes are made in this copy.
//-----------------------------------------------------------------------------
// regio_crc16.v
// CRC-16 calculator with configurable initial value and final XOR
// Polynomial: 0x8005 (reflected as 0xA001)
// Supports: CRC-16/MODBUS, CRC-16/USB, CRC-16/ARC, CRC-16/MAXIM-DOW
//-----------------------------------------------------------------------------

module regio_crc16 #(
    parameter INIT   = 16'hFFFF,  // Initial CRC value (0xFFFF for MODBUS/USB, 0x0000 for ARC/MAXIM)
    parameter XOROUT = 16'h0000   // Final XOR value (0x0000 for MODBUS/ARC, 0xFFFF for USB/MAXIM)
) (
    input  wire        clk,
    input  wire        rst,       // Synchronous reset CRC to INIT value
    input  wire        valid,     // Byte is valid this cycle
    input  wire [7:0]  data_in,   // Input byte
    output wire [15:0] crc_out    // Current CRC with XOROUT applied (combinatorial)
);

    reg [15:0] crc_reg;

    // Combinatorial CRC calculation for current byte
    // Reflected polynomial: 0xA001 (bit-reversed 0x8005)
    function [15:0] crc_next;
        input [15:0] crc;
        input [7:0] data;
        integer i;
        reg [15:0] c;
        begin
            c = crc ^ {8'b0, data};
            for (i = 0; i < 8; i = i + 1) begin
                if (c[0])
                    c = (c >> 1) ^ 16'hA001;
                else
                    c = c >> 1;
            end
            crc_next = c;
        end
    endfunction

    // Output is combinatorial with XOROUT applied
    // Shows what CRC would be after current byte (if valid) or current state
    assign crc_out = (valid ? crc_next(crc_reg, data_in) : crc_reg) ^ XOROUT;

    // Register updates on clock edge
    always @(posedge clk) begin
        if (rst) begin
            crc_reg <= INIT;
        end else if (valid) begin
            crc_reg <= crc_next(crc_reg, data_in);
        end
    end

endmodule
