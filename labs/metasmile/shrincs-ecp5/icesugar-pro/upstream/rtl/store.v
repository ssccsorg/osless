// store.v -- the signer's persistent state in a byte-addressed
// non-volatile memory: the key record and the two counter slots, and the
// only operations allowed on them. The rules and the layout are
// model/store.py; this does the same writes in the same order.
//
//    0x000  key record    "SHRK" | version 1 | the 82-byte secret key | CRC-32
//    0x080  counter slot  "C" | key id (4) | counter (8) | CRC-32
//    0x0A0  counter slot  the same
//
// One command at a time, each a one-clock pulse while `idle`; `done`
// answers it:
//
//   cmd_load       read the key and both slots. The key's bytes come out
//                  on k_valid / k_data as they are read (all 82, whether
//                  or not the record turns out to be good: `state` says),
//                  k_first with the first of them.
//
// The key record is read once and then held (`loaded`): until a reset, an
// install, a wipe or a memory that lets a command down, a command reads
// only the slots, and no key bytes come out. The slots are read for
// every command.
//
//   cmd_reserve    load, and if a counter is there to be had, write the
//                  next one to both slots, reading each back. `ok` with
//                  `counter` = the one to sign with. Nothing is to be
//                  signed without it.
//   cmd_provision  look, and if there is no readable key, install the one
//                  supplied (hk_byte: the first of its 82 bytes to begin
//                  with, the next one within two clocks of each
//                  hk_next), counter at zero. `ok` if it is there
//                  afterwards. The key supplied is held where the key
//                  bytes that come out of here go to, so the look
//                  before installing sends none out; the key's bytes
//                  come out when it is read back after being written.
//                  If the look finds a key after all, nothing is
//                  installed and that key is read once more, its bytes
//                  coming out.
//   cmd_wipe       destroy the key record, then the slots.
//
// state: 0 no key, 1 a key but no readable counter, 2 the key is used up
// (or has no stateful tree, or a tree shape the signer does not do),
// 3 ready. After a reserve that gave a counter it is the state that
// counter leaves behind (2 if it was the last). counter: after a load,
// the next unused leaf.
// nv_bad: the memory did not answer, or did not read back what was
// written. Then nothing is trusted: `ok` is low and `state` is 0.
//
// Memory port: nv_req is held with nv_we / nv_addr / nv_wdata until
// nv_ack, which brings nv_rdata (reads) and nv_fail.
module store (
    input  wire        clk,
    input  wire        rst,
    input  wire        cmd_load,
    input  wire        cmd_reserve,
    input  wire        cmd_provision,
    input  wire        cmd_wipe,
    output wire        idle,
    output reg         done,
    output reg         ok,
    output reg         nv_bad,
    output reg  [1:0]  state,
    output reg  [63:0] counter,
    output reg         loaded,
    output reg         k_valid,
    output reg         k_first,
    output reg  [7:0]  k_data,
    input  wire [7:0]  hk_byte,
    output reg         hk_next,
    output reg         nv_req,
    output reg         nv_we,
    output reg  [16:0] nv_addr,
    output reg  [7:0]  nv_wdata,
    input  wire        nv_ack,
    input  wire [7:0]  nv_rdata,
    input  wire        nv_fail
);
    localparam [1:0] NO_KEY = 2'd0, NO_COUNTER = 2'd1, USED_UP = 2'd2, READY = 2'd3;

    localparam [16:0] KEY_AT = 17'h000, SLOT0_AT = 17'h080, SLOT1_AT = 17'h0a0;
    localparam [6:0]  KEY_RECORD = 7'd91;                // 5 + 82 + 4
    localparam [4:0]  SLOT_SIZE  = 5'd17;                // 1 + 4 + 8 + 4
    localparam [39:0] KEY_MAGIC  = 40'h5348524b01;       // "SHRK", version 1
    localparam [7:0]  SLOT_MAGIC = 8'h43;                // "C"

    // CRC-32 (zlib's), one byte further. The register holds the complement of the CRC so far.
    function [31:0] crc_step;
        input [31:0] c;
        input [7:0]  b;
        integer      i;
        reg [31:0]   x;
        begin
            x = c ^ {24'd0, b};
            for (i = 0; i < 8; i = i + 1)
                x = x[0] ? ({1'b0, x[31:1]} ^ 32'hedb88320) : {1'b0, x[31:1]};
            crc_step = x;
        end
    endfunction

    localparam [4:0] S_IDLE = 5'd0,
                     S_LK = 5'd1, S_LK_GOT = 5'd2,       // load: the key record
                     S_LS = 5'd3, S_LS_GOT = 5'd4,       //       a slot
                     S_EVAL = 5'd5,
                     S_BUILD = 5'd6,                     // the new slot record, and its CRC
                     S_SW = 5'd7, S_SW_GOT = 5'd8,       // write it to a slot
                     S_SV = 5'd9, S_SV_GOT = 5'd10,      // read it back
                     S_PZ = 5'd11, S_PZ_GOT = 5'd12,     // provision: spoil the slots
                     S_PK = 5'd13, S_PK_GOT = 5'd14,     //            the key record, but for its first byte
                     S_PC = 5'd19, S_PC_GOT = 5'd20,     //            that byte, last of all
                     S_WZ = 5'd15, S_WZ_GOT = 5'd16,     // wipe
                     S_DONE = 5'd17, S_FAIL = 5'd18;

    localparam [1:0] C_LOAD = 2'd0, C_RESERVE = 2'd1, C_PROVISION = 2'd2, C_WIPE = 2'd3;

    reg [4:0]   st;
    reg [1:0]   cmd;
    reg         again;                  // this load is the one after the writes: report and finish
    reg         refused;                // provision: the look found a key; this load is to send its bytes out
    reg [6:0]   i;                      // byte within the record being read or written
    reg         which;                  // the slot being read or written
    reg         second;                 // it is the second of the two
    reg [31:0]  crc_k;                  // over the key alone: its id
    reg [31:0]  crc_r;                  // over the record being read or written
    reg         key_ok;
    reg [7:0]   shape, depth;
    reg [135:0] rec;                    // a slot record being read in (or passed through the CRC)
    reg [135:0] sh;                     // the slot record being written, first byte on top; rotates
    reg         v0, v1;                 // each slot: readable, and its counter
    reg [63:0]  c0, c1;
    reg [63:0]  best;

    assign idle = (st == S_IDLE);

    wire [31:0] key_id = ~crc_k;
    wire        h0_less = v1 && (!v0 || c0 < c1);        // slot 0 holds less than slot 1 (unreadable counts as less)
    wire [63:0] best_c  = (v1 && (!v0 || c1 > c0)) ? c1 : c0;
    wire        in_range = (shape == 8'd0) && (depth != 8'd0) && (best_c[63:8] == 56'd0) && (best_c[7:0] <= depth);
    wire [16:0] slot_at = which ? SLOT1_AT : SLOT0_AT;

    // The byte of the key record being written, by position.
    reg [7:0] pk_byte;
    always @* begin
        case (i)
            7'd0: pk_byte = KEY_MAGIC[39:32];
            7'd1: pk_byte = KEY_MAGIC[31:24];
            7'd2: pk_byte = KEY_MAGIC[23:16];
            7'd3: pk_byte = KEY_MAGIC[15:8];
            7'd4: pk_byte = KEY_MAGIC[7:0];
            7'd87: pk_byte = ~crc_r[31:24];
            7'd88: pk_byte = ~crc_r[23:16];
            7'd89: pk_byte = ~crc_r[15:8];
            7'd90: pk_byte = ~crc_r[7:0];
            default: pk_byte = hk_byte;
        endcase
    end

    // Where byte i of a wipe goes: the key record, then one slot, then the other.
    wire [6:0]  wz_s0 = i - 7'd91;
    wire [6:0]  wz_s1 = i - 7'd108;
    wire [16:0] wz_at = (i < 7'd91) ? (KEY_AT + {10'd0, i}) :
                        (i < 7'd108) ? (SLOT0_AT + {10'd0, wz_s0}) : (SLOT1_AT + {10'd0, wz_s1});

    always @(posedge clk) begin
        done    <= 1'b0;
        k_valid <= 1'b0;
        hk_next <= 1'b0;
        if (rst) begin
            st     <= S_IDLE;
            nv_req <= 1'b0;
            loaded <= 1'b0;
        end else begin
            if (nv_req && nv_ack) nv_req <= 1'b0;
            case (st)
                S_IDLE: begin
                    again   <= 1'b0;
                    refused <= 1'b0;
                    if (cmd_load || cmd_reserve || cmd_provision) begin
                        cmd   <= cmd_load ? C_LOAD : cmd_reserve ? C_RESERVE : C_PROVISION;
                        st    <= loaded ? S_LS : S_LK;   // the key record only if it is not held
                        i     <= 7'd0;
                        which <= 1'b0;
                    end else if (cmd_wipe) begin
                        cmd <= C_WIPE;
                        st  <= S_WZ;
                        i   <= 7'd0;
                    end
                    if (cmd_load || cmd_reserve || cmd_provision || cmd_wipe) begin
                        ok     <= 1'b0;
                        nv_bad <= 1'b0;
                    end
                end

                // ---- load: the key record ---------------------------------------------
                S_LK: begin
                    if (i == 7'd0) begin
                        crc_k  <= 32'hffff_ffff;
                        crc_r  <= 32'hffff_ffff;
                        key_ok <= 1'b1;
                    end
                    nv_req  <= 1'b1;
                    nv_we   <= 1'b0;
                    nv_addr <= KEY_AT + {10'd0, i};
                    st      <= S_LK_GOT;
                end
                S_LK_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else begin
                        if (i < 7'd87) crc_r <= crc_step(crc_r, nv_rdata);
                        if (i < 7'd5) begin
                            if ((i == 7'd0 && nv_rdata != KEY_MAGIC[39:32]) || (i == 7'd1 && nv_rdata != KEY_MAGIC[31:24])
                                || (i == 7'd2 && nv_rdata != KEY_MAGIC[23:16]) || (i == 7'd3 && nv_rdata != KEY_MAGIC[15:8])
                                || (i == 7'd4 && nv_rdata != KEY_MAGIC[7:0])) key_ok <= 1'b0;
                        end else if (i < 7'd87) begin
                            crc_k   <= crc_step(crc_k, nv_rdata);
                            k_valid <= !(cmd == C_PROVISION && !again);     // not the look before an install
                            k_first <= (i == 7'd5);
                            k_data  <= nv_rdata;
                            if (i == 7'd69) shape <= nv_rdata;           // byte 64 of the key
                            if (i == 7'd70) depth <= nv_rdata;           // byte 65
                        end else begin
                            if ((i == 7'd87 && nv_rdata != ~crc_r[31:24]) || (i == 7'd88 && nv_rdata != ~crc_r[23:16])
                                || (i == 7'd89 && nv_rdata != ~crc_r[15:8]) || (i == 7'd90 && nv_rdata != ~crc_r[7:0]))
                                key_ok <= 1'b0;
                        end
                        i <= i + 7'd1;
                        if (i == KEY_RECORD - 7'd1) begin
                            i     <= 7'd0;
                            which <= 1'b0;
                            st    <= S_LS;
                        end else begin
                            st <= S_LK;
                        end
                    end
                end

                // ---- load: a slot ---------------------------------------------------------
                S_LS: begin
                    if (i == 7'd0) crc_r <= 32'hffff_ffff;
                    nv_req  <= 1'b1;
                    nv_we   <= 1'b0;
                    nv_addr <= slot_at + {10'd0, i};
                    st      <= S_LS_GOT;
                end
                S_LS_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else begin
                        rec <= {rec[127:0], nv_rdata};
                        if (i < 7'd13) crc_r <= crc_step(crc_r, nv_rdata);
                        i <= i + 7'd1;
                        if (i == {2'd0, SLOT_SIZE} - 7'd1) begin
                            // All 17 bytes: the last is nv_rdata, the 16 before it are in rec[127:0].
                            if (rec[127:120] != SLOT_MAGIC || rec[119:88] != key_id
                                || {rec[23:0], nv_rdata} != ~crc_r) begin
                                if (which) v1 <= 1'b0; else v0 <= 1'b0;
                            end else begin
                                if (which) begin v1 <= 1'b1; c1 <= rec[87:24]; end
                                else       begin v0 <= 1'b1; c0 <= rec[87:24]; end
                            end
                            i     <= 7'd0;
                            which <= 1'b1;
                            st    <= which ? S_EVAL : S_LS;
                        end else begin
                            st <= S_LS;
                        end
                    end
                end

                // ---- what the memory says, and what to do about it ------------------
                S_EVAL: begin
                    loaded  <= key_ok;
                    best    <= best_c;
                    counter <= best_c;
                    state   <= !key_ok ? NO_KEY : (!v0 && !v1) ? NO_COUNTER : in_range ? READY : USED_UP;
                    st      <= S_DONE;
                    if (again) begin
                        // After a provision: it is there if the key reads back with its counter at zero.
                        if (cmd == C_PROVISION) ok <= !refused && key_ok && v0 && v1 && (c0 == 64'd0) && (c1 == 64'd0);
                        if (cmd == C_WIPE)      ok <= !key_ok;
                    end else if (cmd == C_RESERVE && key_ok && (v0 || v1) && in_range) begin
                        rec    <= {SLOT_MAGIC, key_id, best_c + 64'd1, 32'd0};
                        sh     <= {SLOT_MAGIC, key_id, best_c + 64'd1, 32'd0};
                        which  <= !h0_less;              // the slot that is behind goes first
                        second <= 1'b0;
                        i      <= 7'd0;
                        crc_r  <= 32'hffff_ffff;
                        st     <= S_BUILD;
                    end else if (cmd == C_PROVISION && key_ok) begin
                        again   <= 1'b1;                 // a key is there after all: its bytes out, and no more
                        refused <= 1'b1;
                        i       <= 7'd0;
                        st      <= S_LK;
                    end else if (cmd == C_PROVISION) begin
                        i     <= 7'd0;
                        which <= 1'b0;
                        st    <= S_PZ;
                    end
                end

                // ---- a slot record: CRC over its first 13 bytes, then write and read back ----
                S_BUILD: begin
                    rec   <= {rec[127:0], 8'd0};
                    crc_r <= crc_step(crc_r, rec[135:128]);
                    i     <= i + 7'd1;
                    if (i == 7'd13) begin                    // crc_r now covers the 13
                        sh <= {sh[135:32], ~crc_r};
                        i  <= 7'd0;
                        st <= S_SW;
                    end
                end
                S_SW: begin
                    nv_req   <= 1'b1;
                    nv_we    <= 1'b1;
                    nv_addr  <= slot_at + {10'd0, i};
                    nv_wdata <= sh[135:128];
                    st       <= S_SW_GOT;
                end
                S_SW_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else begin
                        sh <= {sh[127:0], sh[135:128]};      // after 17 it is back in place
                        i  <= i + 7'd1;
                        if (i == {2'd0, SLOT_SIZE} - 7'd1) begin
                            i  <= 7'd0;
                            st <= S_SV;
                        end else begin
                            st <= S_SW;
                        end
                    end
                end
                S_SV: begin
                    nv_req  <= 1'b1;
                    nv_we   <= 1'b0;
                    nv_addr <= slot_at + {10'd0, i};
                    st      <= S_SV_GOT;
                end
                S_SV_GOT: if (nv_ack) begin
                    if (nv_fail || nv_rdata != sh[135:128]) begin
                        st <= S_FAIL;
                    end else begin
                        sh <= {sh[127:0], sh[135:128]};
                        i  <= i + 7'd1;
                        if (i == {2'd0, SLOT_SIZE} - 7'd1) begin
                            i <= 7'd0;
                            if (!second) begin               // now the other slot
                                second <= 1'b1;
                                which  <= !which;
                                st     <= S_SW;
                            end else if (cmd == C_RESERVE) begin
                                ok      <= 1'b1;
                                counter <= best;             // the one to sign with
                                state   <= (best[7:0] == depth) ? USED_UP : READY;      // what is left after it
                                st      <= S_DONE;
                            end else begin                   // provision: now the key record's first byte
                                st <= S_PC;
                            end
                        end else begin
                            st <= S_SV;
                        end
                    end
                end

                // ---- provision: spoil the slots; the key record without its first byte, which
                // makes it no record; the slots; and then that byte. Until it is written there
                // is no key, so power lost on the way leaves none, and never one without a counter. ----
                S_PZ: begin
                    nv_req   <= 1'b1;
                    nv_we    <= 1'b1;
                    nv_addr  <= slot_at;
                    nv_wdata <= 8'd0;
                    st       <= S_PZ_GOT;
                end
                S_PZ_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else if (!which) begin
                        which <= 1'b1;
                        st    <= S_PZ;
                    end else begin
                        i     <= 7'd0;
                        crc_k <= 32'hffff_ffff;
                        crc_r <= 32'hffff_ffff;
                        st    <= S_PK;
                    end
                end
                S_PK: begin
                    nv_req   <= 1'b1;
                    nv_we    <= 1'b1;
                    nv_addr  <= KEY_AT + {10'd0, i};
                    nv_wdata <= (i == 7'd0) ? 8'd0 : pk_byte;        // (no record until its first byte is there)
                    hk_next  <= (i >= 7'd5 && i < 7'd87);    // that key byte is taken: the host's next one, please
                    st       <= S_PK_GOT;
                end
                S_PK_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else begin
                        if (i < 7'd87) crc_r <= crc_step(crc_r, (i == 7'd0) ? KEY_MAGIC[39:32] : nv_wdata);
                        if (i >= 7'd5 && i < 7'd87) crc_k <= crc_step(crc_k, nv_wdata);
                        i <= i + 7'd1;
                        if (i == KEY_RECORD - 7'd1) begin
                            // The slots: this key's id, counter zero. crc_k is complete (its last byte was 86).
                            rec    <= {SLOT_MAGIC, ~crc_k, 64'd0, 32'd0};
                            sh     <= {SLOT_MAGIC, ~crc_k, 64'd0, 32'd0};
                            which  <= 1'b0;
                            second <= 1'b0;
                            i      <= 7'd0;
                            crc_r  <= 32'hffff_ffff;
                            st     <= S_BUILD;
                        end else begin
                            st <= S_PK;
                        end
                    end
                end

                S_PC: begin
                    nv_req   <= 1'b1;
                    nv_we    <= 1'b1;
                    nv_addr  <= KEY_AT;
                    nv_wdata <= KEY_MAGIC[39:32];
                    st       <= S_PC_GOT;
                end
                S_PC_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else begin                           // and read it all back
                        again <= 1'b1;
                        st    <= S_LK;
                    end
                end

                // ---- wipe ---------------------------------------------------------------------
                S_WZ: begin
                    nv_req   <= 1'b1;
                    nv_we    <= 1'b1;
                    nv_addr  <= wz_at;
                    nv_wdata <= 8'd0;
                    st       <= S_WZ_GOT;
                end
                S_WZ_GOT: if (nv_ack) begin
                    if (nv_fail) begin
                        st <= S_FAIL;
                    end else begin
                        i <= i + 7'd1;
                        if (i == 7'd124) begin
                            again <= 1'b1;
                            i     <= 7'd0;
                            st    <= S_LK;
                        end else begin
                            st <= S_WZ;
                        end
                    end
                end

                S_FAIL: begin
                    ok     <= 1'b0;
                    nv_bad <= 1'b1;
                    loaded <= 1'b0;                      // nothing held is trusted either
                    state  <= NO_KEY;
                    done   <= 1'b1;
                    st     <= S_IDLE;
                end
                default: begin                           // S_DONE
                    done <= 1'b1;
                    st   <= S_IDLE;
                end
            endcase
        end
    end
endmodule
