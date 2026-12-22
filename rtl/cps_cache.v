// SPDX-License-Identifier: GPL-3.0-or-later
// S3: read cache for one jtframe "slot" bus of jtcps1 (cs / addr / ok / data), written for this project (TRX64U CPS-1 port); no upstream code.
//
// Machine side (one clock, clk48): the bus holds cs and a BYTE address `addr` (AW bits; the bridge builds it from the bus word address),
// the cache answers with `ok` and `dout` (DW = 8 / 16 / 32 bits, little-endian cut out of the 16-byte line). `ok` is 0 in the cycle the
// address changes (a_q != addr), 1 from the next cycle on when the line is there (hit latency: 1 clock), and then stays 1 while cs and
// the address stand (HOLD register: an install that blocks the lookup for two cycles does not drop ok or change the data).
// 2 ways, 2^SB sets, 16-byte lines, tags in block RAM (1 RAM per way), data in 4 banks x 32 bit per way, each a simple dual port RAM
// (S16; 8 RAMB18 per cache for SB <= 9), replacement: not the last hit way of the set (1 bit per set).
// Miss: FILL consecutive 16-byte lines of the aligned group are requested, the demanded one first (rq_*, the bridge arbiter acks one
// per clock); up to NP lines are pending. The answers come back as install operations (op_*): data of one line, 2 clocks in the
// port; an install of a line that is not pending (flushed meanwhile) or was poisoned is dropped.
// Coherence (UPD = 1, the VRAM caches): an update op (op_upd, 16 byte enables) rewrites the bytes of a cached line in place and
// poisons a pending fill of the same line (it may have been read before the write): the poisoned fill is dropped, the demand misses again.
// While rq_hold is high (posted writes not yet in the DDR2) no new line is requested.
// inval: level, clk domain; while high the cache is off (no hit, no request) and all tags are cleared (a sweep of 2^SB clocks, so hold
// it >= 2^SB + 2 clocks). The counters see accesses (a new address with cs): hit = served within 1 clock.
`timescale 1ns / 1ps
module cps_cache #(
    parameter AW   = 23,      // bits of the byte address
    parameter DW   = 32,      // 8, 16, 32
    parameter SB   = 8,       // log2 sets (2 ways x 16 bytes x 2^SB)
    parameter FILL = 4,       // lines of an aligned group requested on a miss (1, 2, 4, 8)
    parameter NP   = 4,       // pending lines (2^SL)
    parameter SL   = 2,       // log2 NP
    parameter UPD  = 0,       // update ops (write-through coherence)
    parameter STATS = 0,      // 1: the st_* counters run (bench / debug); 0: they stay 0 and cost nothing
    parameter HASH = 0,       // 1: set = line[SB-1:0] ^ line[..:SB] (spreads lines that lie 2^SB apart, e.g. the gfx of three layers)
    parameter PF   = 0,       // 1: the pf_* port (lines wanted ahead of time, from cps_scr_shadow)
    parameter RAM_OLD = 0     // 1: the data array of the builds up to S15 (comparison only, scripts/s16.sh funcsim)
) (
    input  wire              clk,
    input  wire              inval,
    // the bus
    input  wire              cs,
    input  wire [AW-1:0]     addr,
    output wire [DW-1:0]     dout,
    output wire              ok,
    // line requests (to the arbiter)
    output wire              rq_v,
    output wire              rq_dem,       // 1: the demanded line (first of the group), 0: a prefetch of the group
    output wire [AW-5:0]     rq_line,
    output wire [SL-1:0]     rq_slot,
    input  wire              rq_ack,
    input  wire              rq_hold,
    // install / update operations (from the bridge)
    output wire              op_rdy,
    input  wire              op_v,
    input  wire              op_upd,
    input  wire [AW-5:0]     op_line,
    input  wire [SL-1:0]     op_slot,
    input  wire [127:0]      op_data,
    input  wire [15:0]       op_be,
    // external prefetch (PF = 1): pf_v holds with pf_line until pf_ack; the line is looked up in the tags and the pending slots and, when
    // it is in neither, requested like a group's second line. Demands go first; one slot always stays free for them.
    input  wire              pf_v,
    input  wire [AW-5:0]     pf_line,
    output wire              pf_ack,
    // counters
    output reg  [31:0]       st_hit = 32'd0,
    output reg  [31:0]       st_miss = 32'd0,
    output reg  [31:0]       st_wait = 32'd0,      // sum of the clocks waited beyond the hit latency
    output reg  [15:0]       st_wmax = 16'd0       // longest access, clocks
);
    localparam SETS = 1 << SB;
    localparam LW   = AW - 4;
    localparam TW   = LW - SB;
    localparam [LW-1:0] FM = FILL - 1;
    localparam IW = (NP > 4) ? 3 : (NP > 2) ? 2 : 1;      // bits that index the NP pending lines (SL = slot field width of the ports, >= IW)

    integer i, b;
    // ------------------------------------------------------------------ tag sweep
    reg swept = 1'b0;
    reg [SB-1:0] swp = {SB{1'b0}};
    reg inv_d = 1'b0;
    always @(posedge clk) begin
        inv_d <= inval;
        if (inval && !inv_d) begin swept <= 1'b0; swp <= {SB{1'b0}}; end
        else if (!swept) begin
            swp <= swp + 1'b1;
            if (swp == SETS - 1) swept <= 1'b1;
        end
    end
    wire act = swept && !inval;

    // ------------------------------------------------------------------ operation port: ph 0 idle, 1 probe (read address = op set), 2 decide + write
    reg [1:0]    o_ph = 2'd0;
    reg          o_upd = 1'b0;
    reg [LW-1:0] o_line = {LW{1'b0}};
    reg [SL-1:0] o_slot = {SL{1'b0}};
    reg [127:0]  o_data = 128'd0;
    reg [15:0]   o_be = 16'd0;
    assign op_rdy = (o_ph == 2'd0) || (o_ph == 2'd2);
    // set of a line; the tag stays line[LW-1:SB], so (tag, set) still names the line when the set is hashed
    function [SB-1:0] set_of; input [LW-1:0] l; integer n; begin
        set_of = l[SB-1:0];
        if (HASH != 0) for (n = SB; n < LW; n = n + 1) if (n < 2 * SB) set_of[n - SB] = set_of[n - SB] ^ l[n];
    end endfunction
    wire [SB-1:0] o_set = set_of(o_line);
    wire [TW-1:0] o_tag = o_line[LW-1:SB];
    wire ph1 = (o_ph == 2'd1);
    wire ph2 = (o_ph == 2'd2);

    // ------------------------------------------------------------------ lookup
    wire [SB-1:0] a_set = set_of(addr[AW-1:4]);
    // prefetch lookup: it takes the tag read port for a clock in which the bus needs no new lookup (no cs, or the address has been looked up)
    reg pf_look = 1'b0;                                 // the tags on t0_q / t1_q are pf_line's set
    reg pf_want = 1'b0;                                 // looked up, not there: asking
    wire [SB-1:0] pf_set = set_of(pf_line);
    wire pf_probe = (PF != 0) && pf_v && !pf_look && !pf_want && act && o_ph == 2'd0 && !op_v && (!cs || (a_q == addr && aq_ok));
    wire [SB-1:0] rd_set = ph1 ? o_set : pf_probe ? pf_set : a_set;
    reg  [AW-1:0] a_q = {AW{1'b0}};
    reg           aq_ok = 1'b0;
    reg  [TW:0]   t0_q = {(TW+1){1'b0}}, t1_q = {(TW+1){1'b0}};
    wire [127:0]  d0_q, d1_q;
    wire [TW-1:0] q_tag = a_q[AW-1:SB+4];
    wire v0 = t0_q[TW], v1 = t1_q[TW];
    wire h0 = v0 && (t0_q[TW-1:0] == q_tag);
    wire h1 = v1 && (t1_q[TW-1:0] == q_tag);
    wire same = (a_q == addr);
    wire hit_l = aq_ok && act && (h0 || h1);
    wire ok_l = cs && same && hit_l;
    // the word is cut out of each way first, then the hit way is chosen (smaller than a 128-bit way mux)
    wire [31:0] w32_0 = d0_q[32 * a_q[3:2] +: 32];
    wire [31:0] w32_1 = d1_q[32 * a_q[3:2] +: 32];
    wire [31:0] live32_0 = (DW == 32) ? w32_0 : (DW == 16) ? {16'd0, w32_0[16 * a_q[1] +: 16]} : {24'd0, w32_0[8 * a_q[1:0] +: 8]};
    wire [31:0] live32_1 = (DW == 32) ? w32_1 : (DW == 16) ? {16'd0, w32_1[16 * a_q[1] +: 16]} : {24'd0, w32_1[8 * a_q[1:0] +: 8]};
    wire [DW-1:0] live = h0 ? live32_0[DW-1:0] : live32_1[DW-1:0];
    always @(posedge clk) begin
        a_q <= addr;
        aq_ok <= !(ph1 || ph2 || pf_probe);
    end

    // hold: ok stays up while cs and the address stand
    reg           hv = 1'b0;
    reg [DW-1:0]  hd = {DW{1'b0}};
    always @(posedge clk) begin
        if (ok_l) begin hv <= 1'b1; hd <= live; end
        else if (!cs || !same || !act) hv <= 1'b0;
    end
    // `same` (address of the last clock = address now) stands in for a held copy of the address: hv is cleared in the clock the address changes
    assign ok = ok_l || (hv && cs && same && act);
    assign dout = ok_l ? live : hd;

    // ------------------------------------------------------------------ pending lines, request sequence
    reg [NP-1:0]  pv = {NP{1'b0}};
    reg [NP-1:0]  pp = {NP{1'b0}};
    reg [LW-1:0]  pl [0:NP-1];
    // synthesis translate_off
    initial for (i = 0; i < NP; i = i + 1) pl[i] = {LW{1'b0}};
    // synthesis translate_on
    reg           sq_on = 1'b0;
    reg [LW-1:0]  sq_base = {LW{1'b0}}, sq_dem = {LW{1'b0}};
    reg [3:0]     sq_j = 4'd0;
    wire upd_cmp = (UPD != 0) && ph2 && o_upd;
    wire [LW-1:0] iline = sq_base | ((sq_dem + {{(LW-4){1'b0}}, sq_j}) & FM);
    wire [LW-1:0] cmp_line = upd_cmp ? o_line : (sq_on ? iline : addr[AW-1:4]);
    wire [NP-1:0] pm;
    genvar gi;
    generate for (gi = 0; gi < NP; gi = gi + 1) begin : g_pm
        assign pm[gi] = pv[gi] && (pl[gi] == cmp_line);
    end endgenerate
    wire pm_any = |pm;
    wire have_free = ~&pv;
    function [SL-1:0] ffs; input [NP-1:0] v; integer j; begin
        ffs = {SL{1'b0}};
        for (j = NP - 1; j >= 0; j = j - 1) if (!v[j]) ffs = j[SL-1:0];
    end endfunction
    wire [SL-1:0] fs = ffs(pv);
    wire [IW-1:0] fs_i = fs[IW-1:0];
    wire [IW-1:0] o_si = o_slot[IW-1:0];
    wire seq_step = sq_on && act && !upd_cmp;
    wire seq_rq = seq_step && !pm_any && have_free && !rq_hold;
    // the prefetch's request: only while no miss sequence runs, and only while two slots are free (one stays for a demand); it starts from the
    // registered pf_want, not from the tag compare, so the tag RAMs do not reach the port arbiter
    wire [NP-1:0] pfm;
    genvar pi;
    generate for (pi = 0; pi < NP; pi = pi + 1) begin : g_pfm
        assign pfm[pi] = pv[pi] && (pl[pi] == pf_line);
    end endgenerate
    wire two_free = |((~pv) & ((~pv) - 1'b1));
    wire pf_there = (v0 && t0_q[TW-1:0] == pf_line[LW-1:SB]) || (v1 && t1_q[TW-1:0] == pf_line[LW-1:SB]);
    wire pf_drop = (pf_look && pf_there) || ((pf_look || pf_want) && |pfm);
    wire pf_rq = (PF != 0) && pf_v && pf_want && !pf_drop && !sq_on && act && two_free && !rq_hold;
    assign rq_v = seq_rq || pf_rq;
    assign rq_line = pf_rq ? pf_line : iline;
    assign rq_dem = !pf_rq && (sq_j == 4'd0);
    assign rq_slot = fs;
    assign pf_ack = pf_drop || (pf_rq && rq_ack);
    wire skip = seq_step && pm_any;
    wire adv = (seq_rq && rq_ack) || skip;
    always @(posedge clk) begin
        pf_look <= pf_probe;
        pf_want <= (PF != 0) && pf_v && act && (pf_look || pf_want) && !pf_ack;
    end
    wire miss_det = cs && same && aq_ok && act && !(h0 || h1);
    // a new demand miss starts a sequence; during the prefetch part of a sequence it replaces it (the group left over is dropped), unless its line is the one already asked for
    reg dem_v = 1'b0;
    reg [LW-1:0] dem_line = {LW{1'b0}};
    wire addr_is_dem = dem_v && (dem_line == addr[AW-1:4]);
    wire start = miss_det && !upd_cmp && have_free && !rq_hold && ((!sq_on && !pm_any) || (sq_on && sq_j != 4'd0 && !addr_is_dem));

    // ------------------------------------------------------------------ decide (ph2): install / update
    wire m0 = v0 && (t0_q[TW-1:0] == o_tag);
    wire m1 = v1 && (t1_q[TW-1:0] == o_tag);
    reg lru [0:SETS-1];
    // synthesis translate_off
    initial for (i = 0; i < SETS; i = i + 1) lru[i] = 1'b0;
    // synthesis translate_on
    wire way_i = m0 ? 1'b0 : m1 ? 1'b1 : !v0 ? 1'b0 : !v1 ? 1'b1 : ~lru[o_set];
    // lru: one write port (a hit and an install never fall in the same clock: aq_ok is 0 while the op port works), so it is a distributed RAM
    wire        lru_we = ins_go || (ok_l && !upd_cmp);
    wire [SB-1:0] lru_wa = ins_go ? o_set : set_of(a_q[AW-1:4]);
    wire        lru_wd = ins_go ? way_i : (h1 && !h0);
    wire slot_ok = pv[o_si] && (pl[o_si] == o_line);
    wire ins_go = ph2 && !o_upd && slot_ok && !pp[o_si] && act;
    wire upd_go = (UPD != 0) && ph2 && o_upd && (m0 || m1) && act;
    wire way = o_upd ? !m0 : way_i;
    wire go = ins_go || upd_go;
    wire dw0 = go && !way, dw1 = go && way;
    wire [15:0] wbe = o_upd ? o_be : 16'hFFFF;
    wire sweep_w = !swept;
    wire tw0 = (ins_go && !way_i) || sweep_w;
    wire tw1 = (ins_go &&  way_i) || sweep_w;
    wire [SB-1:0] tw_set = sweep_w ? swp : o_set;
    wire [TW:0]   tw_d = sweep_w ? {(TW+1){1'b0}} : {1'b1, o_tag};
    wire [SB-1:0] ta0 = tw0 ? tw_set : rd_set;
    wire [SB-1:0] ta1 = tw1 ? tw_set : rd_set;

    reg [TW:0] tm0 [0:SETS-1];
    reg [TW:0] tm1 [0:SETS-1];
    always @(posedge clk) begin
        if (tw0) tm0[ta0] <= tw_d;
        t0_q <= tm0[ta0];
    end
    always @(posedge clk) begin
        if (tw1) tm1[ta1] <= tw_d;
        t1_q <= tm1[ta1];
    end

    // S16: one memory per way and bank (module cps_dram below): one write port (installs / updates, address o_set), one registered read port (rd_set), Vivado's simple dual port template.
    // A read of the set being written (ph2) is never used (aq_ok is 0 in the clock after), so its value does not matter.
    // RAM_OLD = 1 is the form of the builds up to S15 (one array per bank, two read / write ports, the way as the constant top address bit), kept for scripts/s16.sh funcsim only.
    genvar k;
    generate if (RAM_OLD == 0) begin : g_sdp
    for (k = 0; k < 4; k = k + 1) begin : g_bank
        cps_dram #(.AB(SB), .BYTES(UPD)) u_w0 (.clk(clk), .we(dw0), .be(wbe[4*k +: 4]), .wa(o_set), .wd(o_data[32*k +: 32]), .ra(rd_set), .q(d0_q[32*k +: 32]));
        cps_dram #(.AB(SB), .BYTES(UPD)) u_w1 (.clk(clk), .we(dw1), .be(wbe[4*k +: 4]), .wa(o_set), .wd(o_data[32*k +: 32]), .ra(rd_set), .q(d1_q[32*k +: 32]));
    end
    end else begin : g_old
        for (k = 0; k < 4; k = k + 1) begin : g_bank
            reg [31:0] dm [0:2*SETS-1];
            reg [31:0] r0 = 32'd0, r1 = 32'd0;
            wire [SB:0] a0 = {1'b0, dw0 ? o_set : rd_set};
            wire [SB:0] a1 = {1'b1, dw1 ? o_set : rd_set};
            if (UPD == 0) begin : g_full
                always @(posedge clk) begin
                    if (dw0) dm[a0] <= o_data[32*k +: 32];
                    r0 <= dm[a0];
                end
                always @(posedge clk) begin
                    if (dw1) dm[a1] <= o_data[32*k +: 32];
                    r1 <= dm[a1];
                end
            end else begin : g_byte
                always @(posedge clk) begin
                    for (b = 0; b < 4; b = b + 1) if (dw0 && wbe[4*k+b]) dm[a0][8*b +: 8] <= o_data[32*k+8*b +: 8];
                    r0 <= dm[a0];
                end
                always @(posedge clk) begin
                    for (b = 0; b < 4; b = b + 1) if (dw1 && wbe[4*k+b]) dm[a1][8*b +: 8] <= o_data[32*k+8*b +: 8];
                    r1 <= dm[a1];
                end
            end
            assign d0_q[32*k +: 32] = r0;
            assign d1_q[32*k +: 32] = r1;
        end
    end endgenerate

    // ------------------------------------------------------------------ state updates
    always @(posedge clk) begin
        if (op_v && op_rdy) begin
            o_upd <= op_upd; o_line <= op_line; o_slot <= op_slot; o_data <= op_data; o_be <= op_be; o_ph <= 2'd1;
        end else if (ph1) o_ph <= 2'd2;
        else o_ph <= 2'd0;
        if (op_v && op_rdy) o_ph <= 2'd1;

        if (lru_we) lru[lru_wa] <= lru_wd;

        if (inval) begin
            pv <= {NP{1'b0}}; pp <= {NP{1'b0}}; sq_on <= 1'b0; dem_v <= 1'b0;
        end else begin
            if (ph2 && !o_upd && slot_ok) pv[o_si] <= 1'b0;
            if (upd_cmp) pp <= pp | pm;
            if (rq_v && rq_ack) begin pv[fs_i] <= 1'b1; pp[fs_i] <= 1'b0; pl[fs_i] <= rq_line; end
            if (ph2 && !o_upd && o_line == dem_line) dem_v <= 1'b0;
            if (start) begin
                sq_on <= 1'b1; sq_j <= 4'd0; dem_v <= 1'b1; dem_line <= addr[AW-1:4];
                sq_base <= addr[AW-1:4] & ~FM;
                sq_dem  <= addr[AW-1:4] & FM;
            end else if (sq_on && adv) begin
                if (sq_j == FILL - 1) sq_on <= 1'b0; else sq_j <= sq_j + 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------ counters: an access = a new address with cs (STATS = 1)
    generate if (STATS != 0) begin : g_stats
    reg cs_d = 1'b0;
    reg [AW-1:0] ad_d = {AW{1'b0}};
    reg [15:0] wc = 16'd0;
    reg dn = 1'b1;
    reg act_d = 1'b0;
    wire new_acc = cs && act && (!cs_d || ad_d != addr || !act_d);
    wire [15:0] lat = new_acc ? 16'd0 : wc;
    always @(posedge clk) begin
        cs_d <= cs; ad_d <= addr; act_d <= act;
        if (!act) dn <= 1'b1;
        if (new_acc) begin wc <= 16'd1; dn <= 1'b0; end
        else if (cs && !dn && wc != 16'hFFFF) wc <= wc + 1'b1;
        if (cs && ok && (new_acc || !dn)) begin
            dn <= 1'b1;
            if (lat <= 16'd1) st_hit <= st_hit + 1'd1; else st_miss <= st_miss + 1'd1;
            if (lat > 16'd1) st_wait <= st_wait + {16'd0, lat - 16'd1};
            if (lat > st_wmax) st_wmax <= lat;
        end
    end
    end endgenerate
endmodule

// S16: a 32 bit simple dual port block RAM in Vivado's template form (UG901): one write port, one registered read port, one clock. BYTES != 0: a write enable per byte.
// CPS_RAM_COLLIDE (simulation only): a read of the address being written returns garbage, to show that no such read is ever used.
module cps_dram #(
    parameter AB    = 8,
    parameter BYTES = 0
) (
    input  wire          clk,
    input  wire          we,
    input  wire [3:0]    be,
    input  wire [AB-1:0] wa,
    input  wire [31:0]   wd,
    input  wire [AB-1:0] ra,
    output reg  [31:0]   q = 32'd0
);
    (* ram_style = "block" *) reg [31:0] m [0:(1<<AB)-1];
    generate if (BYTES == 0) begin : g_word
        always @(posedge clk) if (we) m[wa] <= wd;
    end else begin : g_byte
        always @(posedge clk) begin
            if (we && be[0]) m[wa][7:0]   <= wd[7:0];
            if (we && be[1]) m[wa][15:8]  <= wd[15:8];
            if (we && be[2]) m[wa][23:16] <= wd[23:16];
            if (we && be[3]) m[wa][31:24] <= wd[31:24];
        end
    end endgenerate
    always @(posedge clk) begin
`ifdef CPS_RAM_COLLIDE
        q <= (we && wa == ra) ? ~m[ra] : m[ra];
`else
        q <= m[ra];
`endif
    end
endmodule

// One-line variant of cps_cache (same ports) for the low-rate buses: Z80 program, OKI samples, starfield, CPU reads of VRAM. One 16-byte line, one
// pending fill, hit = same cycle (no lookup latency). UPD = 1: an update op rewrites the bytes of the line and poisons a pending fill of it.
// inval clears the line and the pending fill. op_data is used in the cycle the op is accepted (op_rdy is always 1).
module cps_line #(
    parameter AW   = 19,
    parameter DW   = 8,
    parameter SL   = 2,
    parameter UPD  = 0,
    parameter STATS = 0
) (
    input  wire              clk,
    input  wire              inval,
    input  wire              cs,
    input  wire [AW-1:0]     addr,
    output wire [DW-1:0]     dout,
    output wire              ok,
    output wire              rq_v,
    output wire              rq_dem,
    output wire [AW-5:0]     rq_line,
    output wire [SL-1:0]     rq_slot,
    input  wire              rq_ack,
    input  wire              rq_hold,
    output wire              op_rdy,
    input  wire              op_v,
    input  wire              op_upd,
    input  wire [AW-5:0]     op_line,
    input  wire [SL-1:0]     op_slot,
    input  wire [127:0]      op_data,
    input  wire [15:0]       op_be,
    output reg  [31:0]       st_hit = 32'd0,
    output reg  [31:0]       st_miss = 32'd0,
    output reg  [31:0]       st_wait = 32'd0,
    output reg  [15:0]       st_wmax = 16'd0
);
    localparam LW = AW - 4;
    reg          v = 1'b0, pv = 1'b0, pp = 1'b0;
    reg [LW-1:0] tag = {LW{1'b0}}, pl = {LW{1'b0}};
    reg [127:0]  ln = 128'd0;
    wire hit = v && (tag == addr[AW-1:4]) && !inval;
    assign ok = cs && hit;
    wire [31:0] w32 = ln[32 * addr[3:2] +: 32];
    wire [15:0] w16 = w32[16 * addr[1] +: 16];
    wire [7:0]  w8  = w32[8 * addr[1:0] +: 8];
    wire [31:0] live32 = (DW == 32) ? w32 : (DW == 16) ? {16'd0, w16} : {24'd0, w8};
    assign dout = live32[DW-1:0];
    assign rq_v = cs && !hit && !pv && !rq_hold && !inval;
    assign rq_dem = 1'b1;
    assign rq_line = addr[AW-1:4];
    assign rq_slot = {SL{1'b0}};
    assign op_rdy = 1'b1;
    integer b;
    always @(posedge clk) begin
        if (inval) begin v <= 1'b0; pv <= 1'b0; end
        else begin
            if (rq_v && rq_ack) begin pv <= 1'b1; pl <= addr[AW-1:4]; pp <= 1'b0; end
            if (op_v) begin
                if (!op_upd) begin
                    if (pv && pl == op_line) begin
                        pv <= 1'b0;
                        if (!pp) begin ln <= op_data; tag <= op_line; v <= 1'b1; end
                    end
                end else if (UPD != 0) begin
                    if (v && tag == op_line) for (b = 0; b < 16; b = b + 1) if (op_be[b]) ln[8*b +: 8] <= op_data[8*b +: 8];
                    if (pv && pl == op_line) pp <= 1'b1;
                end
            end
        end
    end
    // counters (STATS = 1)
    generate if (STATS != 0) begin : g_stats
    reg cs_d = 1'b0, dn = 1'b1;
    reg [AW-1:0] ad_d = {AW{1'b0}};
    reg [15:0] wc = 16'd0;
    wire new_acc = cs && !inval && (!cs_d || ad_d != addr);
    wire [15:0] lat = new_acc ? 16'd0 : wc;
    always @(posedge clk) begin
        cs_d <= cs; ad_d <= addr;
        if (inval) dn <= 1'b1;
        if (new_acc) begin wc <= 16'd1; dn <= 1'b0; end
        else if (cs && !dn && wc != 16'hFFFF) wc <= wc + 1'b1;
        if (cs && ok && (new_acc || !dn)) begin
            dn <= 1'b1;
            if (lat <= 16'd1) st_hit <= st_hit + 1'd1; else st_miss <= st_miss + 1'd1;
            if (lat > 16'd1) st_wait <= st_wait + {16'd0, lat - 16'd1};
            if (lat > st_wmax) st_wmax <= lat;
        end
    end
    end endgenerate
endmodule
