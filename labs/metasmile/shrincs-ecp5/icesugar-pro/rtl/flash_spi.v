// flash_spi.v -- byte-level SPI master for the W25Q256JV configuration flash.
// The flash clock pin is the ECP5 configuration clock; user logic reaches it
// through USRMCLK, which needs MASTER_SPI_PORT disabled in the bitstream.
// Mode 0, 6.25 MHz from the 25 MHz board clock (four clocks per bit).
module flash_spi (
    input  wire       clk,
    input  wire       rst,
    input  wire       sel,       // active high: flash selected, /CS low
    input  wire       start,     // one-clock pulse when not busy
    input  wire [7:0] tx_data,
    output reg        busy,
    output reg        done,
    output reg  [7:0] rx_data,
    input  wire       miso,
    output reg        cs_n,
    output reg        mosi
);
    reg       sck;
    reg [1:0] phase;
    reg [2:0] bitcnt;
    reg [7:0] tx_sh;
    reg [6:0] rx_sh;

    USRMCLK u_mclk (.USRMCLKI(sck), .USRMCLKTS(cs_n));

    always @(posedge clk) begin
        done <= 1'b0;
        cs_n <= !sel;
        if (rst) begin
            busy   <= 1'b0;
            sck    <= 1'b0;
            mosi   <= 1'b0;
            phase  <= 2'd0;
            bitcnt <= 3'd0;
            rx_sh  <= 7'd0;
        end else if (!busy) begin
            sck <= 1'b0;
            if (start) begin
                busy   <= 1'b1;
                tx_sh  <= tx_data;
                rx_sh  <= 7'd0;
                bitcnt <= 3'd0;
                phase  <= 2'd0;
            end
        end else begin
            case (phase)
                2'd0: begin
                    sck   <= 1'b0;
                    mosi  <= tx_sh[7];
                    phase <= 2'd1;
                end
                2'd1: phase <= 2'd2;
                2'd2: begin
                    sck   <= 1'b1;
                    phase <= 2'd3;
                end
                default: begin
                    sck   <= 1'b0;
                    rx_sh <= {rx_sh[5:0], miso};
                    tx_sh <= {tx_sh[6:0], 1'b0};
                    if (bitcnt == 3'd7) begin
                        busy    <= 1'b0;
                        done    <= 1'b1;
                        rx_data <= {rx_sh, miso};
                    end else begin
                        bitcnt <= bitcnt + 3'd1;
                        phase  <= 2'd0;
                    end
                end
            endcase
        end
    end
endmodule
