// uart_report.v -- send the fixed binary proof report:
//   0xA5, 0x01, flags, content_hash[32], content_id[32], 20 x u16 big-endian coords
// Total 107 bytes.
`default_nettype none
module uart_report (
    input  wire         clk,
    input  wire         rst,
    input  wire         start,
    input  wire [7:0]   flags,
    input  wire [255:0] content_hash,
    input  wire [255:0] content_id,
    input  wire [279:0] coords,
    output reg          active,
    output reg          done,
    output wire         tx
);
    reg [7:0]   idx;
    reg         coord_phase;
    reg [7:0]   flags_l;
    reg [255:0] hash_sh;
    reg [255:0] id_sh;
    reg [279:0] coord_sh;

    reg [7:0] cur_byte;
    always @* begin
        if (idx == 8'd0) cur_byte = 8'hA5;
        else if (idx == 8'd1) cur_byte = 8'h01;
        else if (idx == 8'd2) cur_byte = flags_l;
        else if (idx < 8'd35) cur_byte = hash_sh[255:248];
        else if (idx < 8'd67) cur_byte = id_sh[255:248];
        else if (coord_phase == 1'b0) cur_byte = {2'b00, coord_sh[279:274]};
        else cur_byte = coord_sh[273:266];
    end

    wire tx_ready;
    uart_tx #(.CLK_HZ(25_000_000), .BAUD(115200)) u_tx (
        .clk(clk), .rst(rst), .valid(active), .data(cur_byte), .ready(tx_ready), .tx(tx)
    );

    always @(posedge clk) begin
        if (rst) begin
            active <= 1'b0; done <= 1'b0; idx <= 8'd0; coord_phase <= 1'b0;
            flags_l <= 8'd0; hash_sh <= 256'd0; id_sh <= 256'd0; coord_sh <= 280'd0;
        end else begin
            done <= 1'b0;
            if (!active) begin
                if (start) begin
                    active <= 1'b1;
                    idx <= 8'd0;
                    coord_phase <= 1'b0;
                    flags_l <= flags;
                    hash_sh <= content_hash;
                    id_sh <= content_id;
                    coord_sh <= coords;
                end
            end else if (tx_ready) begin
                if (idx == 8'd106) begin
                    active <= 1'b0;
                    done <= 1'b1;
                end else begin
                    idx <= idx + 8'd1;
                    if (idx >= 8'd3 && idx < 8'd35)
                        hash_sh <= {hash_sh[247:0], 8'h00};
                    if (idx >= 8'd35 && idx < 8'd67)
                        id_sh <= {id_sh[247:0], 8'h00};
                    if (idx >= 8'd67) begin
                        if (coord_phase == 1'b1) begin
                            coord_sh <= {coord_sh[265:0], 14'd0};
                            coord_phase <= 1'b0;
                        end else begin
                            coord_phase <= 1'b1;
                        end
                    end
                end
            end
        end
    end
endmodule
`default_nettype wire
