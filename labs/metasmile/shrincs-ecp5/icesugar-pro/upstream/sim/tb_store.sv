// tb_store.sv -- drives store.v from a script, with the non-volatile
// memory here in the testbench so that it can be looked at, made to fail,
// and have its power cut.
//
// +in=<file>, one step per line:
//     I <512 hex digits>     set the memory's 256 bytes, and reset the store (the
//                            memory is only ever changed behind its back with the power off)
//     L | R | W              load, reserve, wipe
//     P <164 hex digits>     provision with this key
//     C <n> <debris>         cut the power in the next command: n writes are
//                            taken, the one after leaves `debris` in its byte
//                            (-1: nothing), and the store is reset
//     X <n>                  the memory does not answer its n-th access from now
//     B <n>                  the memory takes its n-th write from now with one bit wrong, and says nothing
// +out=<file> receives:
//     W <addr> <byte>        each write the memory took
//     K <hex>                the key bytes a command streamed out
//     D <cmd> <ok> <state> <counter> <nv_bad> <loaded>
//     CUT                    the command was cut short (and the store reset)
//     RESET                  the store was reset for an "I"
//     M <512 hex digits>     the memory, at the end
`timescale 1ns / 1ps
module tb_store;
    reg         clk = 1'b0;
    reg         rst = 1'b1;
    reg         cmd_load = 0, cmd_reserve = 0, cmd_provision = 0, cmd_wipe = 0;
    wire        idle, done, ok, nv_bad, loaded, k_valid, k_first, hk_next, nv_req, nv_we;
    wire [1:0]  state;
    wire [63:0] counter;
    wire [7:0]  k_data, nv_wdata;
    wire [16:0] nv_addr;
    reg         nv_ack = 1'b0, nv_fail = 1'b0;
    reg  [7:0]  nv_rdata;

    always #5 clk = ~clk;

    reg [7:0] hkey [0:81];
    integer   hidx = 0;

    store dut (.clk(clk), .rst(rst), .cmd_load(cmd_load), .cmd_reserve(cmd_reserve),
               .cmd_provision(cmd_provision), .cmd_wipe(cmd_wipe), .idle(idle), .done(done), .ok(ok),
               .nv_bad(nv_bad), .state(state), .counter(counter), .loaded(loaded), .k_valid(k_valid), .k_first(k_first), .k_data(k_data),
               .hk_byte(hkey[hidx % 82]), .hk_next(hk_next), .nv_req(nv_req), .nv_we(nv_we),
               .nv_addr(nv_addr), .nv_wdata(nv_wdata), .nv_ack(nv_ack), .nv_rdata(nv_rdata), .nv_fail(nv_fail));

    // ---- the memory ---------------------------------------------------------------
    reg [7:0] mem [0:255];
    integer   fout;
    integer   budget = -1;              // writes still to be taken before the power goes; -1: no cut armed
    integer   debris = -1;
    integer   fail_in = -1;             // accesses until one is not answered; -1: none
    integer   flip_in = -1;             // writes until one is taken wrongly; -1: none
    reg       cut = 1'b0;               // the power has gone: the command in hand is dead
    string    kline = "";

    always @(posedge clk) begin
        nv_ack  <= 1'b0;
        nv_fail <= 1'b0;
        if (hk_next) hidx <= hidx + 1;
        // The first byte of a key is marked, and only it: a line of key bytes says where each key began.
        if (k_valid) kline = {kline, k_first ? "^" : "", $sformatf("%02x", k_data)};
        if (nv_req && !nv_ack && !cut && !rst) begin
            if (nv_addr > 17'd255) $fatal(1, "access outside the memory: %0d", nv_addr);
            if (fail_in == 0) nv_fail <= 1'b1;
            if (fail_in >= 0) fail_in <= fail_in - 1;
            if (nv_we && fail_in != 0) begin
                if (budget == 0) begin
                    if (debris >= 0) mem[nv_addr[7:0]] <= debris[7:0];
                    cut <= 1'b1;
                end else begin
                    mem[nv_addr[7:0]] <= (flip_in == 0) ? (nv_wdata ^ 8'h04) : nv_wdata;
                    $fdisplay(fout, "W %0d %0d", nv_addr, nv_wdata);
                    if (budget > 0) budget <= budget - 1;
                    if (flip_in >= 0) flip_in <= flip_in - 1;
                end
            end
            nv_rdata <= mem[nv_addr[7:0]];
            nv_ack   <= 1'b1;
        end
    end

    // ---- the script ---------------------------------------------------------------
    string  path_in, path_out, op, arg;
    integer fin, got, i, a, b;

    task automatic run(input string name);
        begin
            kline = "";
            hidx  = 0;
            @(negedge clk);
            cmd_load = 0; cmd_reserve = 0; cmd_provision = 0; cmd_wipe = 0;
            while (!done && !cut) @(negedge clk);
            if (cut) begin
                $fdisplay(fout, "CUT");
                rst = 1'b1;
                repeat (3) @(negedge clk);
                cut    = 1'b0;
                budget = -1;
                rst    = 1'b0;
                @(negedge clk);
            end else begin
                if (kline.len() != 0) $fdisplay(fout, "K %s", kline);
                $fdisplay(fout, "D %s %0d %0d %0d %0d %0d", name, ok, state, counter, nv_bad, loaded);
                budget  = -1;
                fail_in = -1;
                flip_in = -1;
            end
        end
    endtask

    initial begin
        if (!$value$plusargs("in=%s", path_in)) $fatal(1, "no +in");
        if (!$value$plusargs("out=%s", path_out)) $fatal(1, "no +out");
        fin = $fopen(path_in, "r");
        fout = $fopen(path_out, "w");
        if (fin == 0) $fatal(1, "cannot open +in file '%s'", path_in);
        if (fout == 0) $fatal(1, "cannot open +out file '%s'", path_out);
        for (i = 0; i < 256; i = i + 1) mem[i] = 8'h00;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        forever begin
            got = $fscanf(fin, "%s", op);
            if (got != 1) begin
                $fwrite(fout, "M ");
                for (i = 0; i < 256; i = i + 1) $fwrite(fout, "%02x", mem[i]);
                $fwrite(fout, "\n");
                $fclose(fout);
                $finish;
            end
            while (!idle) @(negedge clk);
            if (op == "I") begin
                got = $fscanf(fin, "%s", arg);
                for (i = 0; i < 256; i = i + 1) mem[i] = arg.substr(2 * i, 2 * i + 1).atohex();
                rst = 1'b1;
                repeat (3) @(negedge clk);
                rst = 1'b0;
                $fdisplay(fout, "RESET");
                @(negedge clk);
            end else if (op == "C") begin
                got = $fscanf(fin, "%d %d", a, b);
                budget = a;
                debris = b;
            end else if (op == "X") begin
                got = $fscanf(fin, "%d", a);
                fail_in = a;
            end else if (op == "B") begin
                got = $fscanf(fin, "%d", a);
                flip_in = a;
            end else if (op == "L") begin
                cmd_load = 1; run("L");
            end else if (op == "R") begin
                cmd_reserve = 1; run("R");
            end else if (op == "W") begin
                cmd_wipe = 1; run("W");
            end else if (op == "P") begin
                got = $fscanf(fin, "%s", arg);
                for (i = 0; i < 82; i = i + 1) hkey[i] = arg.substr(2 * i, 2 * i + 1).atohex();
                cmd_provision = 1; run("P");
            end else $fatal(1, "bad step '%s'", op);
        end
    end

    initial begin
        repeat (50000000) @(posedge clk);
        $fatal(1, "timeout");
    end
endmodule
