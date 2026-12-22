// SPDX-License-Identifier: GPL-3.0-or-later
// S16: one cps_cache alone, driven like the 68000 after reset: the vector words 0..7, then code runs spread over the sets (some in the same set, so both ways are thrashed), answers with
// DDR2 latencies, a reset between the rounds. Runs on the RTL or on a Vivado netlist (no parameters there: the configuration comes from defines). No game data: the memory is a hash.
// defines: TB_AW TB_DW TB_SB TB_UPD (writes with byte enables, as the VRAM cache gets them); TB_RTL (instantiate with parameters; TB_OLD = the RAM_OLD form).
// plusargs: +ROUNDS=n +LATMIN=n +LATRND=n (clk cycles). Last line: "RESULT CLEAN ..." or "RESULT BROKEN ...".
`timescale 1ns / 1ps
module tb_cps_fsim;
    localparam AW = `TB_AW, DW = `TB_DW, SB = `TB_SB, UPD = `TB_UPD, LW = AW - 4;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg inval = 1'b1, cs = 1'b0, rq_ack = 1'b0, rq_hold = 1'b0, op_v = 1'b0, op_upd = 1'b0;
    reg [AW-1:0] addr = 0;
    reg [LW-1:0] op_line = 0;
    reg [1:0]    op_slot = 0;
    reg [127:0]  op_data = 0;
    reg [15:0]   op_be = 16'hFFFF;
    wire [DW-1:0] dout;
    wire ok, rq_v, rq_dem, op_rdy, pf_ack;
    wire [LW-1:0] rq_line;
    wire [1:0] rq_slot;
    wire [31:0] st_hit, st_miss, st_wait;
    wire [15:0] st_wmax;

`ifdef TB_RTL
    cps_cache #(.AW(AW), .DW(DW), .SB(SB), .FILL(2), .NP(`TB_NP), .UPD(UPD), .HASH(`TB_HASH), .PF(`TB_HASH), .RAM_OLD(`TB_OLD)) dut (
`else
    cps_cache dut (
`endif
        .clk(clk), .inval(inval), .cs(cs), .addr(addr), .dout(dout), .ok(ok),
        .rq_v(rq_v), .rq_dem(rq_dem), .rq_line(rq_line), .rq_slot(rq_slot), .rq_ack(rq_ack), .rq_hold(rq_hold),
        .op_rdy(op_rdy), .op_v(op_v), .op_upd(op_upd), .op_line(op_line), .op_slot(op_slot), .op_data(op_data), .op_be(op_be),
        .pf_v(1'b0), .pf_line({LW{1'b0}}), .pf_ack(pf_ack),
        .st_hit(st_hit), .st_miss(st_miss), .st_wait(st_wait), .st_wmax(st_wmax));

    // ---- memory: line l = a hash of l, or what was written there (UPD)
    function [127:0] hline; input [31:0] l; integer k; reg [31:0] y; begin
        for (k = 0; k < 4; k = k + 1) begin
            y = (l * 4 + k + 1) * 32'h9E3779B1; y = y ^ (y >> 16); y = y * 32'h85EBCA6B; y = y ^ (y >> 13);
            hline[32*k +: 32] = y;
        end
    end endfunction
    reg [127:0] wmem [0:(1<<14)-1];
    reg         wdone [0:(1<<14)-1];
    function [127:0] mline; input [LW-1:0] l; begin
        if (UPD != 0 && l < (1 << 14) && wdone[l]) mline = wmem[l]; else mline = hline(l);
    end endfunction
    function [DW-1:0] cut; input [127:0] d; input [3:0] b; begin cut = d >> (8 * b); end endfunction

    // ---- request queue, answers in order
    integer LATMIN = 15, LATRND = 25, ROUNDS = 40;
    reg [LW-1:0] q_l [0:15]; reg [1:0] q_s [0:15]; reg [127:0] q_d [0:15]; integer q_t [0:15];
    integer qw = 0, qr = 0, cyc = 0, wr_wait = 0;
    reg wr_req = 1'b0; reg [LW-1:0] wr_line = 0; reg [15:0] wr_be = 0; reg [127:0] wr_data = 0;
    integer k;
    // everything is driven on the falling edge and sampled 1 ns later
    task tick; begin
        @(negedge clk);
        cyc = cyc + 1;
        op_v = 1'b0; op_upd = 1'b0; rq_ack = ($urandom % 4) != 0;
        if (wr_req) begin op_v = 1'b1; op_upd = 1'b1; op_line = wr_line; op_be = wr_be; op_data = wr_data; end
        else if (qr != qw && cyc >= q_t[qr % 16]) begin op_v = 1'b1; op_line = q_l[qr % 16]; op_slot = q_s[qr % 16]; op_data = q_d[qr % 16]; op_be = 16'hFFFF; end
    end endtask
    task tock; begin
        #1;
        if (op_v && op_rdy === 1'b1) begin
            if (op_upd) wr_req = 1'b0; else qr = qr + 1;
        end
        if (rq_v === 1'b1 && rq_ack) begin
            q_l[qw % 16] = rq_line; q_s[qw % 16] = rq_slot; q_d[qw % 16] = mline(rq_line);
            q_t[qw % 16] = cyc + LATMIN + ($urandom % (LATRND + 1)); qw = qw + 1;
        end
    end endtask

    integer n_rd = 0, n_bad = 0, n_to = 0;
    reg [31:0] u;
    // one bus access as jtframe does it: cs and address stand until ok, the data is taken for a few clocks
    task rd; input [AW-1:0] a; integer t, h, hold; reg [DW-1:0] e; reg got; begin
        tick; cs = 1'b1; addr = a; tock;
        got = 1'b0; hold = $urandom % 4;
        e = cut(mline(a[AW-1:4]), a[3:0]);
        for (t = 0; t < 600 && !got; t = t + 1) begin
            tick;
            // a write to a neighbouring line while this one is being read (poisons a pending fill, rewrites a cached line)
            if (UPD != 0 && !wr_req && ($urandom % 20) == 0) begin
                wr_line = a[AW-1:4] ^ (1 << ($urandom % 3));
                wr_be = 16'h3 << (2 * ($urandom % 8)); if (($urandom % 4) == 0) wr_be = 16'h1 << ($urandom % 16);
                u = $urandom; wr_data = {8{u[15:0]}};
                if (!wdone[wr_line]) wmem[wr_line] = hline(wr_line);
                for (k = 0; k < 16; k = k + 1) if (wr_be[k]) wmem[wr_line][8*k +: 8] = wr_data[8*k +: 8];
                wdone[wr_line] = 1'b1; wr_req = 1'b1;
            end
            tock;
            if (ok === 1'b1) got = 1'b1;
        end
        n_rd = n_rd + 1;
        if (!got) begin n_to = n_to + 1; if (n_to <= 3) $display("  timeout at byte %h", a); end
        else begin
            for (h = 0; h <= hold; h = h + 1) begin
                if (ok !== 1'b1 || dout !== e) begin
                    n_bad = n_bad + 1; if (n_bad <= 6) $display("  wrong: byte %h read %h (ok %b), memory %h", a, dout, ok, e);
                    h = hold;
                end
                if (h < hold) begin tick; tock; end
            end
        end
        if ($urandom % 2) begin tick; cs = 1'b0; tock; end
    end endtask

    task reset; integer t; begin
        tick; cs = 1'b0; inval = 1'b1; tock;
        for (t = 0; t < (1 << SB) + 8 || qr != qw || wr_req; t = t + 1) begin tick; tock; end
        tick; inval = 1'b0; tock;
        for (t = 0; t < 4; t = t + 1) begin tick; tock; end
    end endtask

    integer r, i, j, n, step;
    reg [AW-1:0] base;
    initial begin
        for (i = 0; i < (1 << 14); i = i + 1) wdone[i] = 1'b0;
        if ($value$plusargs("ROUNDS=%d", ROUNDS)) begin end
        if ($value$plusargs("LATMIN=%d", LATMIN)) begin end
        if ($value$plusargs("LATRND=%d", LATRND)) begin end
        step = DW / 8;
        #300;                                                   // past the netlist's global set / reset
        for (r = 0; r < ROUNDS && n_to < 5 && n_bad < 50; r = r + 1) begin
            reset;
            for (i = 0; i < 8 * 2 / step; i = i + 1) rd(i * step);                                   // the vectors: bytes 0..15
            for (j = 0; j < 14; j = j + 1) begin
                case (j % 5)
                    0: base = 'h084E & ~(step - 1);
                    1: base = 'h61F2C;                                                               // the restart entry's target
                    2: base = ($urandom % 4) * (16 << SB) + ($urandom % 4) * 16;                     // same sets, other tags
                    3: base = ($urandom % (1 << SB)) * 16;
                    default: base = $urandom & ~(step - 1);
                endcase
                n = 4 + $urandom % 20;
                for (i = 0; i < n; i = i + 1) rd(base + i * step);
                for (i = 0; i < 4; i = i + 1) rd(i * step);                                          // back to line 0
            end
        end
        if (n_bad == 0 && n_to == 0) $display("RESULT CLEAN  %0d reads in %0d rounds", n_rd, ROUNDS);
        else $display("RESULT BROKEN %0d wrong, %0d timeouts of %0d reads", n_bad, n_to, n_rd);
        $finish;
    end
endmodule
