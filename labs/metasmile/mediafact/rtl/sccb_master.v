// sccb_master.v -- OV2640 SCCB master, copied from the pmod-test board bring-up.
`default_nettype none

module sccb_master #(
    parameter CLK_HZ = 24_000_000,
    parameter BIT_HZ = 50_000,
    parameter ADDR8  = 1

)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire        start,
    input  wire        is_read,
    input  wire [15:0] reg_addr,
    input  wire [7:0]  wr_data,
    input  wire [7:0]  slave_addr,
    input  wire        probe_only,
    input  wire        read_stop_start,
    output wire        busy,
    output reg         done,
    output reg  [7:0]  rd_data,
    output reg         ack_err,
    output reg  [15:0] ack_ok_cnt,
    output reg  [15:0] ack_chk_cnt,
    output reg  [15:0] ack_fail_cnt,
    output reg         sda_idle,
    output reg         scl_idle,

    output reg  [31:0] cam_drive_cnt,
    output reg  [31:0] scl_mismatch_cnt,
    output reg         sda_pin_ok,
    output reg         scl_pin_ok,

    output reg         scl_low,
    output reg         sda_low,
    input  wire        sda_in,
    input  wire        scl_in
);

    localparam HALF = CLK_HZ / (BIT_HZ * 2);
    localparam HALF_MID = HALF / 2;

    localparam [4:0] ST_IDLE   = 0,
                     ST_BT0    = 1,
                     ST_BT1    = 2,
                     ST_BT2    = 3,
                     ST_START1 = 4,
                     ST_START2 = 5,
                     ST_START3 = 6,
                     ST_TX     = 7,
                     ST_TXACK  = 8,
                     ST_RX     = 9,
                     ST_RXACK  = 10,
                     ST_STOP1  = 11,
                     ST_STOP2  = 12,
                     ST_STOP3  = 13,
                     ST_FIN    = 14,

                     ST_RST1   = 15,
                     ST_RST2   = 16,
                     ST_RST3   = 17,
                     ST_RST4   = 18;

    reg [4:0]  st;
    reg [15:0] cnt;
    reg        phase;
    reg [7:0]  sh;
    reg [7:0]  rx;
    reg [3:0]  bitn;
    reg [2:0]  bi;
    reg [15:0] ra;
    reg [7:0]  wd;
    reg        is_rd;
    reg        probe_r;
    reg        ss_r;
    reg [1:0]  rdst;
    reg        bt_done;

    wire tick = (cnt >= HALF-1);

    assign busy = (st != ST_IDLE);

    always @(posedge clk) begin
        if (!rst_n) begin
            cam_drive_cnt <= 32'd0;
        end else begin
            if (!sda_low && !sda_in) cam_drive_cnt <= cam_drive_cnt + 1'b1;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= ST_IDLE; cnt <= 0; phase <= 0;
            sh <= 8'h60; rx <= 0; bitn <= 0; bi <= 0;
            scl_low <= 1'b0; sda_low <= 1'b0;
            done <= 1'b0; rd_data <= 0; ack_err <= 1'b0;
            rdst <= 2'd0;
            ack_ok_cnt <= 16'd0; sda_idle <= 1'b1; scl_idle <= 1'b1;
            ack_chk_cnt <= 16'd0; ack_fail_cnt <= 16'd0;
            is_rd <= 1'b0; probe_r <= 1'b0; ss_r <= 1'b0; bt_done <= 1'b0;
            scl_mismatch_cnt <= 32'd0;
            sda_pin_ok <= 1'b0; scl_pin_ok <= 1'b0;
        end else begin
            done <= 1'b0;
            case (st)

            ST_IDLE: begin
                scl_low <= 1'b0; sda_low <= 1'b0;
                sda_idle <= sda_in;
                scl_idle <= scl_in;
                if (!bt_done) begin
                    st   <= ST_BT0;
                    cnt  <= 16'd0;
                end else if (start) begin
                    ra       <= reg_addr;
                    wd       <= wr_data;
                    is_rd    <= is_read;
                    probe_r  <= probe_only;
                    ss_r     <= read_stop_start;
                    bi       <= 3'd0;

                    sh       <= slave_addr;
                    bitn     <= 4'd0;
                    ack_err  <= 1'b0;
                    rdst     <= 2'd0;
                    phase    <= 1'b0;
                    st       <= ST_START1;
                    cnt      <= 16'd0;
                end
            end

            ST_BT0: begin
                scl_low <= 1'b1; sda_low <= 1'b1;
                if (tick) begin st <= ST_BT1; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_BT1: begin
                scl_low <= 1'b1; sda_low <= 1'b0;
                if (tick) begin
                    sda_pin_ok <= sda_in;
                    st   <= ST_BT2;
                    cnt  <= 0;
                end else cnt <= cnt+1;
            end
            ST_BT2: begin
                scl_low <= 1'b0; sda_low <= 1'b0;
                if (tick) begin
                    scl_pin_ok <= scl_in;
                    bt_done <= 1'b1;
                    st   <= ST_IDLE;
                    cnt  <= 0;
                end else cnt <= cnt+1;
            end

            ST_START1: begin
                scl_low <= 1'b0; sda_low <= 1'b0;
                if (tick) begin st <= ST_START2; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_START2: begin
                sda_low <= 1'b1;
                if (tick) begin st <= ST_START3; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_START3: begin
                scl_low <= 1'b1;
                if (tick) begin st <= ST_TX; cnt <= 0; phase <= 1'b0; end else cnt <= cnt+1;
            end

            ST_RST1: begin
                scl_low <= 1'b1; sda_low <= 1'b0;
                if (tick) begin st <= ST_RST2; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_RST2: begin
                scl_low <= 1'b0; sda_low <= 1'b0;
                if (tick) begin st <= ST_RST3; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_RST3: begin
                scl_low <= 1'b0; sda_low <= 1'b1;
                if (tick) begin st <= ST_RST4; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_RST4: begin
                scl_low <= 1'b1; sda_low <= 1'b0;
                if (tick) begin st <= ST_TX; cnt <= 0; phase <= 1'b0; end else cnt <= cnt+1;
            end

            ST_TX: begin
                if (!phase) begin
                    scl_low <= 1'b1;
                    sda_low <= sh[7] ? 1'b0 : 1'b1;
                    if (tick) begin
                        phase <= 1'b1;
                        cnt   <= 16'd0;
                    end else cnt <= cnt+1'b1;
                end else begin
                    scl_low <= 1'b0;
                    if (tick) begin
                        phase <= 1'b0;
                        cnt   <= 16'd0;
                        sh    <= {sh[6:0], 1'b1};
                        if (bitn == 4'd7) begin
                            bitn <= 4'd0;
                            st   <= ST_TXACK;
                        end else begin
                            bitn <= bitn + 1'b1;
                        end
                    end else cnt <= cnt+1;
                end
            end

            ST_TXACK: begin
                if (!phase) begin
                    scl_low <= 1'b1;
                    sda_low <= 1'b0;
                    if (tick) begin
                        phase <= 1'b1; cnt <= 16'd0;
                    end else cnt <= cnt+1'b1;
                end else begin
                    scl_low <= 1'b0;

                    if (cnt == HALF_MID) begin
                        ack_chk_cnt <= ack_chk_cnt + 1'b1;
                        if (sda_in) begin
                            ack_err     <= 1'b1;
                            ack_fail_cnt <= ack_fail_cnt + 1'b1;
                        end else begin
                            ack_ok_cnt <= ack_ok_cnt + 1'b1;
                        end

                        if (scl_in == 1'b0) begin
                            scl_pin_ok       <= 1'b0;
                            scl_mismatch_cnt <= scl_mismatch_cnt + 1'b1;
                        end
                    end
                    if (tick) begin
                        phase <= 1'b0; cnt <= 16'd0;
                        if (rdst == 2'd1) begin
                            st   <= ST_RX;
                            bitn <= 4'd0;
                            rx   <= 8'h00;
                        end else if (probe_r && bi == 3'd0) begin
                            st <= ST_STOP1;
                        end else if (!is_rd && (bi == (ADDR8 ? 3'd2 : 3'd3))) begin
                            st <= ST_STOP1;
                        end else if (is_rd && (bi == (ADDR8 ? 3'd1 : 3'd2))) begin

                            rdst <= 2'd1;
                            sh   <= (slave_addr | 8'h01);
                            bitn <= 4'd0;
                            bi   <= 3'd0;
                            cnt  <= 16'd0;
                            if (ss_r) st <= ST_STOP1;
                            else    st <= ST_RST1;
                        end else begin

                            case (bi)
                            3'd0: sh <= ADDR8 ? ra[7:0] : ra[15:8];
                            3'd1: sh <= ADDR8 ? wd : ra[7:0];
                            3'd2: sh <= (is_rd ? (slave_addr | 8'h01) : wd);
                            default: sh <= slave_addr;
                            endcase
                            bi    <= bi + 1'b1;
                            st    <= ST_TX;
                            phase <= 1'b0;
                        end
                    end else cnt <= cnt+1;
                end
            end

            ST_RX: begin
                if (!phase) begin
                    scl_low <= 1'b1;
                    sda_low <= 1'b0;
                    if (tick) begin
                        phase <= 1'b1; cnt <= 16'd0;
                    end else cnt <= cnt+1'b1;
                end else begin
                    scl_low <= 1'b0;
                    if (tick) begin
                        phase <= 1'b0; cnt <= 16'd0;
                        rx    <= {rx[6:0], sda_in};
                        if (bitn == 4'd7) begin
                            bitn <= 4'd0;
                            st   <= ST_RXACK;
                        end else bitn <= bitn + 1'b1;
                    end else cnt <= cnt+1;
                end
            end

            ST_RXACK: begin
                if (!phase) begin
                    scl_low <= 1'b1;
                    sda_low <= 1'b0;
                    if (tick) begin
                        phase <= 1'b1; cnt <= 16'd0;
                    end else cnt <= cnt+1'b1;
                end else begin
                    scl_low <= 1'b0;
                    if (tick) begin
                        phase <= 1'b0; cnt <= 16'd0;
                        rd_data <= rx;
                        rdst    <= 2'd2;
                        st     <= ST_STOP1;
                    end else cnt <= cnt+1;
                end
            end

            ST_STOP1: begin
                scl_low <= 1'b1; sda_low <= 1'b1;
                if (tick) begin st <= ST_STOP2; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_STOP2: begin
                scl_low <= 1'b0; sda_low <= 1'b1;
                if (tick) begin st <= ST_STOP3; cnt <= 0; end else cnt <= cnt+1;
            end
            ST_STOP3: begin
                scl_low <= 1'b0; sda_low <= 1'b0;
                if (tick) begin
                    cnt <= 0;

                    if (rdst == 2'd1) st <= ST_START1;
                    else             st <= ST_FIN;
                end else cnt <= cnt+1;
            end
            ST_FIN: begin
                if (tick) begin
                    st   <= ST_IDLE;
                    done <= 1'b1;
                end else cnt <= cnt+1;
            end
            default: st <= ST_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
