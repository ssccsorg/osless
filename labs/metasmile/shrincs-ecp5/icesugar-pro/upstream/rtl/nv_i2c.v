// nv_i2c.v -- an I2C FRAM behind the store's memory port.
//
// The port asks for one byte at a time. On the bus, requests that follow
// one another through the memory, in the same direction and without a
// pause, are one transfer: the part's own address counter goes up by one
// after every byte.
//
//   write:  START  device+W  address high  address low  data ...  STOP
//   read:   START  device+W  address high  address low
//           START  device+R  data ...  STOP
//
// After each data byte the request is answered and the clock is held low
// for up to HOLD_CLOCKS clocks. If the next request is there by then and
// is for the next address in the same direction, the transfer goes on
// with it (a read: the byte just read is acknowledged first). If not,
// the transfer is ended, and a request that is waiting starts a new one.
//
// A FRAM takes a written byte as the transfer goes by: there is no page
// buffer and no write time to wait out, so a byte that was acknowledged
// is stored, whether or not the transfer goes on. `nv_fail` comes with
// `nv_ack` if the part did not acknowledge something it should have (not
// there, write protected, or someone else holding the bus), or if the
// address is outside SIZE.
//
// The store's addresses start at 0; BASE is added, so the store's records
// can sit anywhere in the part.
//
// The clock is symmetric: low for half a period. Fast-mode asks for
// 1.3 us low, which is 375 kHz; a part and a bus good for 1 MHz
// (Fast-mode Plus: 0.5 us) can be run faster. The divider rounds so that
// the bus is never faster than I2C_HZ.
//
// Open-drain: scl_oe / sda_oe pull the line low, and the lines are
// otherwise left to the bus's pull-ups. This is the only master it knows
// about: it does not arbitrate, and it does not wait for a slave holding
// the clock low (a FRAM does not).
//
// Before a START the data line must be high, and it is not if the part
// was left in the middle of sending a byte: by this logic losing its
// power or being loaded again while the part kept its own. The part then
// goes on with that byte at the next clock, a START is not seen, and
// what is read is whatever it was sending, with nothing to say so (a
// run of zeros looks like every acknowledge given). So if the data line
// is low where a START is to be made, the clock is pulsed, with the data
// line let go, until the part lets go too (it does at the end of its
// byte, finding the byte not acknowledged), up to CLEAR_PULSES times;
// then the START is made. A part left in the middle of TAKING a byte
// does not hold the line, and the START alone makes it start over;
// nothing is clocked into it.
module nv_i2c #(
    parameter CLK_HZ = 100000000,
    parameter I2C_HZ = 375000,
    parameter [6:0]  DEVICE = 7'h57,
    parameter [15:0] BASE   = 16'h0000,
    parameter [16:0] SIZE   = 17'd8192,
    parameter [3:0]  HOLD_CLOCKS = 4'd8,
    parameter [4:0]  CLEAR_PULSES = 5'd18
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        nv_req,          // with nv_we / nv_addr / nv_wdata; taken away in the clock after nv_ack
    input  wire        nv_we,
    input  wire [16:0] nv_addr,
    input  wire [7:0]  nv_wdata,
    output reg         nv_ack,
    output reg  [7:0]  nv_rdata,
    output reg         nv_fail,
    output reg         scl_oe,
    output reg         sda_oe,
    input  wire        sda_i
);
    localparam integer QUARTER = (CLK_HZ + 4 * I2C_HZ - 1) / (4 * I2C_HZ);

    // What is put on the bus, piece by piece.
    localparam [3:0] P_START = 4'd0, P_DEVW = 4'd1, P_AH = 4'd2, P_AL = 4'd3, P_WDATA = 4'd4,
                     P_RSTART = 4'd5, P_DEVR = 4'd6, P_RDATA = 4'd7, P_MACK = 4'd8, P_MNACK = 4'd9,
                     P_STOP = 4'd10, P_CLEAR = 4'd11;
    // The kinds of piece.
    localparam [2:0] I_START = 3'd0, I_TX = 3'd1, I_RSTART = 3'd2, I_RX = 3'd3, I_STOP = 3'd4, I_MACK = 3'd5,
                     I_CLEAR = 3'd6;

    localparam [1:0] S_IDLE = 2'd0, S_RUN = 2'd1, S_HOLD = 2'd2;

    reg [1:0]  st;
    reg        we;
    reg [15:0] addr;                    // of the byte in hand, in the part
    reg [7:0]  wdata;
    reg        owed;                    // the request in hand has not been answered yet
    reg [3:0]  item;
    reg [3:0]  bitn;                    // bit within a byte: 0..7 data, 8 acknowledge
    reg [1:0]  ph;                      // quarter of the clock period
    reg [15:0] div;
    reg [3:0]  hold;
    reg [7:0]  sh;
    reg        nack;
    reg [4:0]  clr;                     // clock pulses still allowed for getting the data line let go
    reg        sda_s1, sda_s;           // the data line, settled

    wire [16:0] where   = nv_addr + {1'b0, BASE};
    wire        outside = (nv_addr >= SIZE) || (where >= SIZE);
    wire        tick    = (div == 16'd0);
    wire        asked   = nv_req && !nv_ack;
    wire        next_up = asked && (nv_we == we) && !outside && (where[15:0] == addr + 16'd1);

    reg [2:0] kind;
    reg [7:0] txb;
    always @* begin
        txb = 8'd0;
        case (item)
            P_START:  kind = I_START;
            P_DEVW:   begin kind = I_TX; txb = {DEVICE, 1'b0}; end
            P_AH:     begin kind = I_TX; txb = addr[15:8]; end
            P_AL:     begin kind = I_TX; txb = addr[7:0]; end
            P_WDATA:  begin kind = I_TX; txb = wdata; end
            P_RSTART: kind = I_RSTART;
            P_DEVR:   begin kind = I_TX; txb = {DEVICE, 1'b1}; end
            P_RDATA:  kind = I_RX;
            P_MACK:   kind = I_MACK;
            P_MNACK:  kind = I_MACK;
            P_CLEAR:  kind = I_CLEAR;
            default:  kind = I_STOP;
        endcase
    end

    always @(posedge clk) begin
        nv_ack <= 1'b0;
        sda_s1 <= sda_i;
        sda_s  <= sda_s1;
        if (rst) begin
            st     <= S_IDLE;
            scl_oe <= 1'b0;
            sda_oe <= 1'b0;
        end else begin
            div <= tick ? (QUARTER[15:0] - 16'd1) : (div - 16'd1);
            case (st)
                S_IDLE: if (asked) begin
                    we    <= nv_we;
                    addr  <= where[15:0];
                    wdata <= nv_wdata;
                    item  <= P_START;
                    bitn  <= 4'd0;
                    ph    <= 2'd0;
                    nack  <= 1'b0;
                    clr   <= CLEAR_PULSES;
                    div   <= QUARTER[15:0] - 16'd1;
                    if (outside) begin
                        nv_fail <= 1'b1;
                        nv_ack  <= 1'b1;
                    end else begin
                        owed <= 1'b1;
                        st   <= S_RUN;
                    end
                end

                S_RUN: if (tick) begin
                    ph <= ph + 2'd1;
                    case (kind)
                        I_START: begin                   // both lines high for a while: data low, then clock low
                            if (ph == 2'd2) begin
                                if (!sda_s && clr != 5'd0) begin         // the part holds the data line: a pulse first
                                    clr  <= clr - 5'd1;
                                    item <= P_CLEAR;
                                    ph   <= 2'd0;
                                end else begin
                                    sda_oe <= 1'b1;
                                end
                            end
                            if (ph == 2'd3) begin scl_oe <= 1'b1; item <= P_DEVW; end
                        end
                        I_CLEAR: begin                   // one clock pulse, the data line let go; then look again
                            if (ph == 2'd0) scl_oe <= 1'b1;
                            if (ph == 2'd2) scl_oe <= 1'b0;
                            if (ph == 2'd3) item <= P_START;
                        end
                        I_RSTART: begin                  // clock low: data high, clock high, data low, clock low
                            if (ph == 2'd0) sda_oe <= 1'b0;
                            if (ph == 2'd1) scl_oe <= 1'b0;
                            if (ph == 2'd2) sda_oe <= 1'b1;
                            if (ph == 2'd3) begin scl_oe <= 1'b1; item <= P_DEVR; end
                        end
                        I_STOP: begin                    // clock low: data low, clock high, data high
                            if (ph == 2'd0) sda_oe <= 1'b1;
                            if (ph == 2'd1) scl_oe <= 1'b0;
                            if (ph == 2'd2) sda_oe <= 1'b0;
                            if (ph == 2'd3) begin
                                if (owed) begin          // it ends here because the part did not acknowledge
                                    nv_fail <= 1'b1;
                                    nv_ack  <= 1'b1;
                                    owed    <= 1'b0;
                                end
                                st <= S_IDLE;
                            end
                        end
                        I_MACK: begin                    // the acknowledge slot after a byte read: ours to give
                            if (ph == 2'd0) sda_oe <= (item == P_MACK);      // low: more, please
                            if (ph == 2'd1) scl_oe <= 1'b0;
                            if (ph == 2'd3) begin
                                scl_oe <= 1'b1;
                                item   <= (item == P_MACK) ? P_RDATA : P_STOP;
                            end
                        end
                        default: begin                   // I_TX, I_RX: a bit, or the acknowledge after eight sent
                            if (ph == 2'd0) begin        // clock is low: put the bit on the line
                                if (kind == I_TX) sda_oe <= (bitn == 4'd8) ? 1'b0 : !(bitn == 4'd0 ? txb[7] : sh[7]);
                                else              sda_oe <= 1'b0;
                                if (bitn == 4'd0) sh <= txb;
                            end
                            if (ph == 2'd1) scl_oe <= 1'b0;              // clock high
                            if (ph == 2'd2) begin                       // the middle of clock high: look
                                if (bitn == 4'd8) nack <= sda_s;
                                else              sh <= {sh[6:0], sda_s};
                            end
                            if (ph == 2'd3) begin
                                scl_oe <= 1'b1;                          // clock low
                                bitn   <= bitn + 4'd1;
                                if (kind == I_RX && bitn == 4'd7) begin  // a byte read: answer, and see what is next
                                    nv_rdata <= sh;
                                    nv_fail  <= 1'b0;
                                    nv_ack   <= 1'b1;
                                    owed     <= 1'b0;
                                    hold     <= HOLD_CLOCKS;
                                    st       <= S_HOLD;
                                end
                                if (kind == I_TX && bitn == 4'd8) begin
                                    bitn <= 4'd0;
                                    if (nack) begin                      // not acknowledged: give up and stop
                                        item <= P_STOP;
                                    end else if (item == P_WDATA) begin  // a byte written: answer, and see what is next
                                        nv_fail <= 1'b0;
                                        nv_ack  <= 1'b1;
                                        owed    <= 1'b0;
                                        hold    <= HOLD_CLOCKS;
                                        st      <= S_HOLD;
                                    end else begin
                                        item <= (item == P_AL) ? (we ? P_WDATA : P_RSTART) : (item + 4'd1);
                                    end
                                end
                            end
                        end
                    endcase
                end

                // The clock is low, a data byte is done. Go on with the next
                // byte if it is asked for in time; otherwise end the transfer.
                default: begin
                    hold <= hold - 4'd1;
                    if (asked || hold == 4'd0) begin
                        bitn <= 4'd0;
                        ph   <= 2'd0;
                        nack <= 1'b0;
                        div  <= QUARTER[15:0] - 16'd1;
                        st   <= S_RUN;
                        if (next_up) begin
                            addr  <= addr + 16'd1;
                            wdata <= nv_wdata;
                            owed  <= 1'b1;
                            item  <= we ? P_WDATA : P_MACK;
                        end else begin
                            item <= we ? P_STOP : P_MNACK;
                        end
                    end
                end
            endcase
        end
    end
endmodule
