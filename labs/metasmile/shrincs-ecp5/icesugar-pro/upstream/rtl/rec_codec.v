// rec_codec.v -- the signer's records on two byte streams: a request
// taken in and checked, a response put together and sent.
//
// The streams are AXI-Stream, 8 bits, the last byte of a record marked
// (TLAST). The records (host/regmap.py, docs/regmap.md):
//
//   request   message (32) | flags | key | tag (2) | 0 0 0 | crc8      40 bytes
//   response  tag (2) | result | 0 | counter (4) | length (2) | signature | crc8
//
// A request that is not 40 bytes with the right CRC is dropped whole and
// nothing is said. One that is right is announced (`rq_done`, in the
// clock its last byte is taken). Bytes are taken only while `can_take`
// is high and no byte of a response waits to be taken: whoever acts on
// a request holds `can_take` low from the clock after `rq_done` until
// its response has gone, so that one request is in hand at a time.
// Its message has by then gone to the signer's key memory, a byte at a
// time as it came; flags, key number and tag are kept here.
//
// The response is sent when asked for (`rs_go`, with the result byte and
// the counter; the tag is the request's): its ten bytes, the signature
// read out of the signer's memory if there is one (`rs_signed`), and
// the CRC. It goes out only as fast as it is taken, and nothing of it is
// ever dropped. `rs_done` in the clock its last byte is put out.
module rec_codec (
    input  wire        clk,
    input  wire        rst,
    // requests in
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire [7:0]  s_axis_tdata,
    input  wire        s_axis_tlast,
    // responses out
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg  [7:0]  m_axis_tdata,
    output reg         m_axis_tlast,
    // the request, for whoever acts on it
    input  wire        can_take,        // nothing else is in hand: a request may come in
    output wire        rq_none,         // none is half in
    output wire        rq_done,
    output wire        rq_stateless,    // its flag: sign stateless
    output reg  [7:0]  rq_key,
    // its message, to the key memory
    output reg         m_valid,
    output reg         m_first,
    output reg  [7:0]  m_byte,
    // the response
    input  wire        rs_go,
    input  wire [7:0]  rs_result,
    input  wire        rs_signed,       // a signature follows the response's ten bytes
    input  wire [31:0] rs_counter,
    input  wire [12:0] sg_len,          // its length
    output wire [12:0] rd_addr,         // the signature memory: a byte a clock after its address
    input  wire [7:0]  rd_data,
    output wire        rs_done
);
`include "signer_records.vh"

    // CRC-8, polynomial 0x07, high bit first: one byte further.
    function [7:0] crc8;
        input [7:0] c;
        input [7:0] b;
        integer     i;
        reg [7:0]   x;
        begin
            x = c ^ b;
            for (i = 0; i < 8; i = i + 1)
                x = x[7] ? ({x[6:0], 1'b0} ^ 8'h07) : {x[6:0], 1'b0};
            crc8 = x;
        end
    endfunction

    // ---- a request coming in ------------------------------------------------------
    reg [5:0]    rq_n;                  // bytes of it taken so far (it stops counting at 63, which is too many)
    reg [7:0]    rq_crc;
    reg [7:0]    rq_flags;
    reg [15:0]   rq_tag;
    wire [7:0]   rq_crc_in = (rq_n == 6'd0) ? CRC_REQUEST : rq_crc;
    wire         rq_good = (rq_n == REQUEST_LAST) && (s_axis_tdata == rq_crc);

    assign s_axis_tready = can_take && !m_axis_tvalid;
    wire         rq_take = s_axis_tvalid && s_axis_tready;
    assign rq_none      = (rq_n == 6'd0);
    assign rq_done      = rq_take && s_axis_tlast && rq_good;
    assign rq_stateless = rq_flags[0];

    // ---- a response going out -----------------------------------------------------
    reg          sending;
    reg [3:0]    hn;                    // the byte of the header that is next
    reg [12:0]   sn;                    // the byte of the signature that is next
    reg [7:0]    rs_crc;
    wire [15:0]  rs_len   = rs_signed ? {3'd0, sg_len} : 16'd0;
    wire         can_load = !m_axis_tvalid || m_axis_tready;
    wire         sig_step = sending && can_load && (hn == 4'd10);
    // The signature memory answers a clock after the address: while a byte
    // is being taken the address is already the next one's.
    assign rd_addr = sn + {12'd0, sig_step};
    assign rs_done = sig_step && ({3'd0, sn} == rs_len);
    reg [7:0] hbyte;
    always @* begin
        case (hn)
            4'd0:    hbyte = rq_tag[7:0];
            4'd1:    hbyte = rq_tag[15:8];
            4'd2:    hbyte = rs_result;
            4'd4:    hbyte = rs_counter[7:0];
            4'd5:    hbyte = rs_counter[15:8];
            4'd6:    hbyte = rs_counter[23:16];
            4'd7:    hbyte = rs_counter[31:24];
            4'd8:    hbyte = rs_len[7:0];
            4'd9:    hbyte = rs_len[15:8];
            default: hbyte = 8'd0;
        endcase
    end

    always @(posedge clk) begin
        m_valid <= 1'b0;
        if (rst) begin
            rq_n          <= 6'd0;
            sending       <= 1'b0;
            m_axis_tvalid <= 1'b0;
        end else begin
            if (m_axis_tvalid && m_axis_tready) m_axis_tvalid <= 1'b0;

            if (rq_take) begin
                // The message goes to the signer as it comes; the rest is kept here.
                if (rq_n < 6'd32) begin
                    m_valid <= 1'b1;
                    m_first <= (rq_n == 6'd0);
                    m_byte  <= s_axis_tdata;
                end
                if (rq_n == 6'd32) rq_flags      <= s_axis_tdata;
                if (rq_n == 6'd33) rq_key        <= s_axis_tdata;
                if (rq_n == 6'd34) rq_tag[7:0]   <= s_axis_tdata;
                if (rq_n == 6'd35) rq_tag[15:8]  <= s_axis_tdata;
                rq_crc <= crc8(rq_crc_in, s_axis_tdata);
                if (rq_n != 6'd63) rq_n <= rq_n + 6'd1;
                if (s_axis_tlast) rq_n <= 6'd0;          // (if it was not a good one it is dropped, and nothing is said)
            end

            // ---- the response: ten bytes, the signature if there is one, the CRC ----
            if (rs_go) begin
                hn      <= 4'd0;
                sn      <= 13'd0;
                rs_crc  <= CRC_RESPONSE;
                sending <= 1'b1;
            end else if (sending && can_load) begin
                m_axis_tvalid <= 1'b1;
                m_axis_tlast  <= 1'b0;
                if (hn != 4'd10) begin
                    m_axis_tdata <= hbyte;
                    rs_crc       <= crc8(rs_crc, hbyte);
                    hn           <= hn + 4'd1;
                end else if ({3'd0, sn} != rs_len) begin
                    m_axis_tdata <= rd_data;
                    rs_crc       <= crc8(rs_crc, rd_data);
                    sn           <= sn + 13'd1;
                end else begin
                    m_axis_tdata <= rs_crc;
                    m_axis_tlast <= 1'b1;
                    sending      <= 1'b0;
                end
            end
        end
    end

    wire unused = &{1'b0, rq_flags[7:1]};
endmodule
