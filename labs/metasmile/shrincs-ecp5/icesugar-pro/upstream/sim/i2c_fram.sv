// i2c_fram.sv -- a model of an I2C FRAM with a two-byte address (the
// MB85RC64 kind), for simulation only.
//
// It acknowledges its device address, takes two address bytes, then
// stores bytes written or sends bytes read, the address going up by one
// each time. `present` low: it answers nothing. `wp` high: it does not
// acknowledge written data bytes and does not store them, as the part
// does with its write-protect pin held high.
`timescale 1ns / 1ps
module i2c_fram #(
    parameter [6:0] DEVICE = 7'h57,
    parameter AW = 13
) (
    input  wire scl,
    input  wire sda,
    output reg  sda_oe = 1'b0,          // pulls the data line low
    input  wire present,
    input  wire wp
);
    reg [7:0] mem [0:(1 << AW) - 1];

    reg        active = 1'b0;           // between a START and a STOP, and addressed to this part
    reg        reading = 1'b0;          // the bytes now go from here to the master
    integer    cnt = 0;                 // rising clock edges seen in this byte: 8 bits, then the ninth
    integer    nbyte = 0;               // whole bytes received since the START
    reg [7:0]  sh = 8'd0;
    reg [7:0]  out = 8'd0;
    reg [15:0] ptr = 16'd0;
    reg        ack;
    reg        master_acked = 1'b0;

    always @(negedge sda) if (scl) begin                 // START (or a repeated one)
        active  <= 1'b1;
        reading <= 1'b0;
        cnt     <= 0;
        nbyte   <= 0;
        sda_oe  <= 1'b0;
    end
    always @(posedge sda) if (scl) active <= 1'b0;       // STOP

    always @(posedge scl) if (active) begin
        if (cnt < 8) sh <= {sh[6:0], sda};
        else         master_acked <= !sda;
        cnt <= cnt + 1;
    end

    always @(negedge scl) if (active) begin
        if (cnt == 8) begin                              // a byte has gone by: the acknowledge slot is next
            if (reading) begin
                sda_oe <= 1'b0;                          // the master's to give
            end else begin
                if (nbyte == 0) begin
                    ack = present && (sh[7:1] == DEVICE);
                    if (ack && sh[0]) reading <= 1'b1;
                    if (!ack) active <= 1'b0;
                end else if (nbyte == 1) begin
                    ptr[15:8] <= sh;
                    ack = 1'b1;
                end else if (nbyte == 2) begin
                    ptr[7:0] <= sh;
                    ack = 1'b1;
                end else begin
                    ack = !wp;
                    if (!wp) begin
                        mem[ptr[AW-1:0]] <= sh;
                        ptr <= ptr + 16'd1;
                    end
                end
                sda_oe <= ack;
                nbyte  <= nbyte + 1;
            end
        end else if (cnt == 9) begin                     // the slot is over
            cnt <= 0;
            if (reading && (nbyte == 1 || master_acked)) begin
                out    <= mem[ptr[AW-1:0]];              // the next byte to send
                sda_oe <= !mem[ptr[AW-1:0]][7];
                ptr    <= ptr + 16'd1;
                nbyte  <= nbyte + 1;
            end else begin
                sda_oe <= 1'b0;
                if (reading) active <= 1'b0;             // not acknowledged: the master is finished
            end
        end else if (reading && cnt >= 1) begin          // sending: the next bit
            sda_oe <= !out[7 - cnt];
        end
    end
endmodule
