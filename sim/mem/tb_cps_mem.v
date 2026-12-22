// SPDX-License-Identifier: GPL-3.0-or-later
// S3 bench: cps_mem against the host's two-port DDR2 model (cores/neogeo/sim/neo_ddr2.v), with traffic generators that reproduce the
// bus patterns of jtcps1 (docs/S0-analysis.md section c): scroll engine (3 layers, ~174 serial reads per line, one open), sprite engine
// (2 words per active sprite, line+1), video DMA (~280 sequential VRAM words in the line-end window, the CPU stopped), 68000 (program
// fetch runs with branches, work RAM, VRAM writes and reads), Z80 and OKI trickles. Every read is checked against the backing image
// (pseudo-random words, no game data) or the reference model of the writable RAMs. Parameters (iverilog -P): MULT (1 = 48 MHz, 2 = 96 MHz
// clock for bridge and generators; the line is 3072*MULT clocks, the engines' own gaps stay the same number of clocks), FILL (lines per miss).
// Plusargs: LATMIN LATRND FAST (the DDR2 model), +FRAMES=n +WARM=n +POOL=n (tile pool scale) +OBJN=n.
`timescale 1ns / 1ps
module tb_cps_mem;
    parameter MULT = 1;
    parameter FILL = 2;
    parameter FILL_S = 4;
    parameter PF_MAX = 2;
    parameter SB_SCR = 9;
    parameter SB_OBJ = 8;
    parameter SB_VRAM = 8;
    parameter SB_MAIN = 7;
    parameter NP_V = 2;
    parameter STATS = 1;
    parameter CDC = 1;                          // cps_mem's CDC_EXTRA: 0 = the crossing of builds up to b0519771
    localparam real HP = 10.4166667 / MULT;
    localparam LINE = 3072 * MULT;
    localparam WIN  = 768 * MULT;               // video DMA window: the blanking at the end of the line
    localparam NLINES = 262;
    localparam G = 4;                           // an engine's own clocks between two reads
    localparam [31:0] B = 32'h0100_0000;        // DDR2 model base
    localparam [31:0] MAIN_O = 32'h000000, SND_O = 32'h200000, PCM_O = 32'h280000, GFX_O = 32'h300000, VRAM_O = 32'hB00000;
    localparam [31:0] GFX_O_OBJ = 32'h300000, GFX_O_STAR = 32'h280000;
    integer FRAMES = 3, WARM = 1, POOL = 1, OBJN = 320;

    reg clk = 1'b0, ui = 1'b0, ui_rst = 1'b1, inval = 1'b1;
    always #(HP) clk = ~clk;
    always #(3.3333) ui = ~ui;

    // ---- DDR2
    wire [26:0] c_addr, e_addr; wire [2:0] c_cmd, e_cmd; wire c_en, e_en, c_rdy, e_rdy;
    wire [127:0] c_wdf_data, e_wdf_data, rd_data; wire [15:0] c_wdf_mask, e_wdf_mask; wire c_wdf_wren, e_wdf_wren, c_rd_valid, e_rd_valid;
    neo_ddr2 #(.BASE(B)) ddr (.ui_clk(ui), .c_addr(c_addr), .c_cmd(c_cmd), .c_en(c_en), .c_rdy(c_rdy), .c_wdf_data(c_wdf_data),
        .c_wdf_mask(c_wdf_mask), .c_wdf_wren(c_wdf_wren), .c_rd_valid(c_rd_valid), .e_addr(e_addr), .e_cmd(e_cmd), .e_en(e_en), .e_rdy(e_rdy),
        .e_wdf_data(e_wdf_data), .e_wdf_mask(e_wdf_mask), .e_wdf_wren(e_wdf_wren), .e_rd_valid(e_rd_valid), .rd_data(rd_data));

    // ---- the image: word i of the backing store is h32(i)
    function [31:0] h32; input [31:0] x; reg [31:0] y; begin y = x * 32'h9E3779B1; y = y ^ (y >> 16); y = y * 32'h85EBCA6B; y = y ^ (y >> 13); h32 = y; end endfunction
    function [31:0] w32f; input [31:0] pa; begin w32f = h32({2'b00, pa[31:2]}); end endfunction
    function [15:0] w16f; input [31:0] pa; reg [31:0] w; begin w = w32f(pa); w16f = pa[1] ? w[31:16] : w[15:0]; end endfunction
    function [7:0]  w8f;  input [31:0] pa; reg [31:0] w; begin w = w32f(pa); w8f = w >> (8 * pa[1:0]); end endfunction

    // ---- the DUT
    reg  [20:1] ram_addr = 0; reg ram_cs = 0, ram_we = 0; reg [15:0] ram_din = 0; reg [1:0] ram_dsn = 2'b11; wire [15:0] ram_data; wire ram_ok;
    reg  [17:1] vram_addr = 0; reg vram_cs = 0; wire [15:0] vram_data; wire vram_ok;
    reg  [21:1] main_addr = 0; reg main_cs = 0; wire [15:0] main_data; wire main_ok;
    reg  [18:0] snd_addr = 0; reg snd_cs = 0; wire [7:0] snd_data; wire snd_ok;
    reg  [17:0] pcm_addr = 0; reg pcm_cs = 0; wire [7:0] pcm_data; wire pcm_ok;
    reg  [22:2] obj_addr = 0; wire [31:0] obj_data; wire obj_ok;
    reg  [22:2] scr_addr = 0; reg scr_cs = 0; wire [31:0] scr_data; wire scr_ok;
    reg  [22:2] star0_addr = 0; reg star0_cs = 0; wire [31:0] star0_data; wire star0_ok;
    wire [31:0] star1_data; wire star1_ok;
    wire [9*32-1:0] st_hit, st_miss, st_wait; wire [9*16-1:0] st_wmax;
    wire [31:0] st_wr_posted, st_wr_stall, st_c_cmds, st_e_cmds; wire [7:0] st_c_lat_max;
    cps_mem #(.FILL_G(FILL), .FILL_S(FILL_S), .PF_MAX(PF_MAX), .SB_SCR(SB_SCR), .SB_OBJ(SB_OBJ), .SB_VRAM(SB_VRAM), .SB_MAIN(SB_MAIN), .NP_V(NP_V), .STATS(STATS), .CDC_EXTRA(CDC)) dut (
        .pr(),
        .clk(clk), .ui_clk(ui), .ui_rst(ui_rst), .inval(inval),
        .rom_base(B + MAIN_O), .snd_off(SND_O), .pcm_off(PCM_O), .gfx_off(GFX_O), .vram_base(B + VRAM_O),
        .ram_cs(ram_cs), .ram_addr(ram_addr), .ram_we(ram_we), .ram_din(ram_din), .ram_dsn(ram_dsn), .ram_data(ram_data), .ram_ok(ram_ok),
        .vram_cs(vram_cs), .vram_addr(vram_addr), .vram_data(vram_data), .vram_ok(vram_ok),
        .main_cs(main_cs), .main_addr(main_addr), .main_data(main_data), .main_ok(main_ok),
        .snd_cs(snd_cs), .snd_addr(snd_addr), .snd_data(snd_data), .snd_ok(snd_ok),
        .pcm_cs(pcm_cs), .pcm_addr(pcm_addr), .pcm_data(pcm_data), .pcm_ok(pcm_ok),
        .obj_addr(obj_addr), .obj_data(obj_data), .obj_ok(obj_ok),
        .scr_cs(scr_cs), .scr_addr(scr_addr), .scr_data(scr_data), .scr_ok(scr_ok),
        .star0_cs(star0_cs), .star0_addr(star0_addr), .star0_data(star0_data), .star0_ok(star0_ok),
        .star1_cs(1'b0), .star1_addr(21'd0), .star1_data(star1_data), .star1_ok(star1_ok),
        .pw_en(1'b0), .pw_addr(27'd0), .pw_data(128'd0), .pw_rdy(),
        .c_addr_o(c_addr), .c_cmd(c_cmd), .c_en(c_en), .c_rdy(c_rdy), .c_wdf_data(c_wdf_data), .c_wdf_mask(c_wdf_mask), .c_wdf_wren(c_wdf_wren),
        .c_rd_data(rd_data), .c_rd_valid(c_rd_valid),
        .e_addr(e_addr), .e_cmd(e_cmd), .e_en(e_en), .e_rdy(e_rdy), .e_wdf_data(e_wdf_data), .e_wdf_mask(e_wdf_mask), .e_wdf_wren(e_wdf_wren),
        .e_rd_valid(e_rd_valid),
        .st_hit(st_hit), .st_miss(st_miss), .st_wait(st_wait), .st_wmax(st_wmax),
        .st_wr_posted(st_wr_posted), .st_wr_stall(st_wr_stall), .st_c_cmds(st_c_cmds), .st_e_cmds(st_e_cmds), .st_c_lat_max(st_c_lat_max));

    // ---- frame / line clock
    reg run = 1'b0;
    integer lclk = 0, line = 0, frame = 0;
    reg meas = 1'b0;
    always @(posedge clk) if (run) begin
        lclk <= lclk + 1;
        if (lclk == LINE - 1) begin
            lclk <= 0; line <= (line == NLINES - 1) ? 0 : line + 1;
            if (line == NLINES - 1) frame <= frame + 1;
        end
    end

    // ---- reference models and counters
    reg [15:0] wref [0:32767];
    reg [15:0] refv [0:131071];
    integer errs = 0, n;
    integer sc_late = 0, sc_reads = 0, sc_latelines = 0, ob_late = 0, ob_reads = 0, ob_latelines = 0;
    integer sc_wait = 0, ob_wait = 0, cpu_run_clk = 0;
    integer cpu_acc = 0, cpu_wait = 0, cpu_waitmax = 0, cpu_ideal_clk = 0, cpu_clk = 0, cpu_vw = 0, cpu_vr = 0, snd_acc = 0, pcm_acc = 0;
    integer seed = 12345;
    function integer rnd; input integer m; begin rnd = {$random(seed)} % m; end endfunction

    // ================================================================ scroll engine
    integer sc_ptr = 0, sc_gap = 0, sc_t0 = 0, sc_lcur = 0;
    reg sc_act = 1'b0, sc_ok2 = 1'b0;
    function [22:0] sc_ba; input integer r; input integer ln; input integer fr;
        integer lay, t, ti, size, pool, vl, trow, col, code, h;
        begin
            h = r & 1; t = r >> 1;
            if (t < 49) begin lay = 0; ti = t; size = 8; pool = 512; end
            else if (t < 74) begin lay = 1; ti = t - 49; size = 16; pool = 256; end
            else begin lay = 2; ti = t - 74; size = 32; pool = 128; end
            vl = ln + (fr * (lay + 1)) / 3;                    // slow vertical scroll
            trow = vl / size; col = ti + (fr * (3 - lay)) / 4;  // slow horizontal scroll
            code = h32(lay * 1000003 + col * 131 + trow * 977) % (pool * POOL);
            sc_ba = lay * 32'h100000 + code * size * 8 + (vl % size) * 8 + h * 4;
        end
    endfunction
    always @(posedge clk) begin
        sc_ok2 <= scr_ok;
        if (run) begin
            if (lclk == 0) begin
                sc_ptr <= 0; sc_act <= 1'b1; sc_gap <= 0; sc_t0 <= 0; scr_cs <= 1'b0;
            end else if (lclk == LINE - 1) begin
                if (sc_act && meas) begin sc_late <= sc_late + (174 - sc_ptr); sc_latelines <= sc_latelines + 1; end
                sc_act <= 1'b0; scr_cs <= 1'b0;
            end else if (sc_act) begin
                if (sc_gap > 0) sc_gap <= sc_gap - 1;
                else if (!scr_cs) begin scr_cs <= 1'b1; scr_addr <= sc_ba(sc_ptr, line, frame) >> 2; sc_t0 <= 0; end
                else begin
                    sc_t0 <= sc_t0 + 1;
                    if (scr_ok && sc_ok2) begin
                        if (scr_data !== w32f(GFX_O + {sc_ba(sc_ptr, line, frame)})) begin errs = errs + 1; if (errs < 10) $display("ERR scr %h got %h", sc_ba(sc_ptr, line, frame), scr_data); end
                        scr_cs <= 1'b0; sc_gap <= G; sc_ptr <= sc_ptr + 1;
                        if (meas) begin sc_reads <= sc_reads + 1; sc_wait <= sc_wait + sc_t0; end
                        if (sc_ptr == 173) sc_act <= 1'b0;
                    end
                end
            end
        end
    end

    // ================================================================ sprite engine
    reg [8:0] spr_y [0:511]; reg [15:0] spr_c [0:511];
    integer ob_tmp = 0, ob_k = 0, ob_h = 0, ob_gap = 0, ob_t0 = 0, ob_n = 0, k;
    reg ob_act = 1'b0, ob_ok2 = 1'b0, ob_wc = 1'b0;
    function [22:0] ob_ba; input integer s; input integer ln; input integer half;
        begin ob_ba = 32'h000000 + spr_c[s] * 128 + ((ln + 1 - spr_y[s]) % 16) * 8 + half * 4; end
    endfunction
    function act_spr; input integer s; input integer ln; begin act_spr = (spr_y[s] <= ln + 1) && (ln + 1 < spr_y[s] + 16); end endfunction
    always @(posedge clk) begin
        ob_ok2 <= obj_ok; ob_wc <= 1'b0;
        if (run) begin
            if (lclk == 0) begin
                if (line == 0) for (k = 0; k < OBJN; k = k + 1) begin           // a new frame's sprite list
                    spr_y[k] = (spr_y[k] + 240 + rnd(5) - 2) % 240; if (rnd(20) == 0) spr_c[k] = rnd(1024);
                end
                ob_k <= 0; ob_h <= 0; ob_act <= 1'b1; ob_gap <= 0; ob_n <= 0; ob_t0 <= 0;
            end else if (lclk == LINE - 1) begin
                if (ob_act && meas) begin
                    ob_tmp = 0;
                    for (k = ob_k; k < OBJN; k = k + 1) if (act_spr(k, line)) ob_tmp = ob_tmp + 1;
                    ob_late <= ob_late + ob_tmp + (ob_n != 0 && ob_h == 1 ? 0 : 0);
                    ob_latelines <= ob_latelines + 1;
                end
                ob_act <= 1'b0;
            end else if (ob_act) begin
                if (ob_gap > 0) ob_gap <= ob_gap - 1;
                else if (ob_k >= OBJN) ob_act <= 1'b0;
                else if (!act_spr(ob_k, line)) ob_k <= ob_k + 1;
                else if (ob_n == 0) begin obj_addr <= (GFX_O_OBJ + ob_ba(ob_k, line, ob_h)) >> 2; ob_n <= 1; ob_t0 <= 0; ob_wc <= 1'b1; end
                else begin
                    ob_t0 <= ob_t0 + 1;
                    if (!ob_wc && obj_ok && ob_ok2 && obj_addr == ((GFX_O_OBJ + ob_ba(ob_k, line, ob_h)) >> 2)) begin
                        if (obj_data !== w32f(GFX_O + GFX_O_OBJ + ob_ba(ob_k, line, ob_h))) begin errs = errs + 1; if (errs < 10) $display("ERR obj %h got %h", ob_ba(ob_k, line, ob_h), obj_data); end
                        if (meas) begin ob_reads <= ob_reads + 1; ob_wait <= ob_wait + ob_t0; end
                        ob_n <= 0; ob_gap <= G;
                        if (ob_h == 0) ob_h <= 1; else begin ob_h <= 0; ob_k <= ob_k + 1; end
                    end
                end
            end
        end
    end
    initial for (k = 0; k < 512; k = k + 1) begin spr_y[k] = rnd(240); spr_c[k] = rnd(1024); end

    // ================================================================ video DMA (jtcps1_dma.v: the 68000 is stopped while it runs)
    // Tasks per line (M, jtcps1_dma.v:268-284): scroll 1 row (100 words) when line%8==0, scroll 2 (126) when %16==0, scroll 3 (30) when %32==0,
    // 4 object words every line. One word per 4 steps of pxl2_cen = 12 clocks; the data is taken at step 8 (9 clocks after the address) and the
    // engine waits for vram_ok there (jtcps1_dma.v:337-341). vram_cs (= br) stays up for the whole burst, only the address changes.
    integer dm_n = 0, dm_n1 = 0, dm_n2 = 0, dm_n3 = 0, dm_ptr = 0, dm_gap = 0, dm_t0 = 0, dm_ph = 0;      // ph 0 idle, 1 waiting for the CPU to release the bus, 2 reading
    integer dm_busy = 0, dm_words = 0, dm_stalls = 0, dm_over = 0, dm_lat = 0, dm_ln = 0, dm_start = 0;
    reg dm_ok2 = 1'b0;
    reg cpu_busy = 1'b0;
    function [16:0] dm_wa; input integer i; input integer ln; input integer fr; input integer n1; input integer n2; input integer n3;
        begin
            if (i < n1)                 dm_wa = 17'h0000 + (((ln / 8) % 64) * 128 + (((fr / 3) % 64) * 2 + i) % 128);
            else if (i < n1 + n2)       dm_wa = 17'h4000 + (((ln / 16) % 64) * 128 + (((fr / 4) % 64) * 2 + (i - n1)) % 128);
            else if (i < n1 + n2 + n3)  dm_wa = 17'h8000 + (((ln / 32) % 64) * 128 + (((fr / 5) % 64) * 2 + (i - n1 - n2)) % 128);
            else                        dm_wa = 17'hC000 + ((ln * 4 + (i - n1 - n2 - n3)) % 2048);       // object table
        end
    endfunction
    always @(posedge clk) begin
        dm_ok2 <= vram_ok;
        if (run) begin
            if (dm_ph != 0 && meas) dm_busy <= dm_busy + 1;
            if (lclk == LINE - WIN) begin
                if (dm_ph != 0) begin if (meas) dm_over <= dm_over + 1; end
                else begin
                    dm_ln = line + 1; dm_n1 = (dm_ln % 8 == 0) ? 100 : 0; dm_n2 = (dm_ln % 16 == 0) ? 126 : 0; dm_n3 = (dm_ln % 32 == 0) ? 30 : 0;
                    dm_n = dm_n1 + dm_n2 + dm_n3 + 4; dm_ptr <= 0; dm_ph <= 1; dm_gap <= 0;
                end
            end
            if (dm_ph == 1 && !cpu_busy) begin dm_ph <= 2; vram_cs <= 1'b1; vram_addr <= dm_wa(0, dm_ln, frame, dm_n1, dm_n2, dm_n3); dm_t0 <= 0; end
            else if (dm_ph == 2) begin
                dm_t0 <= dm_t0 + 1;
                if (dm_gap > 0) begin dm_gap <= dm_gap - 1; if (dm_gap == 1) begin vram_addr <= dm_wa(dm_ptr, dm_ln, frame, dm_n1, dm_n2, dm_n3); dm_t0 <= 0; end end
                else if (dm_t0 >= 9 * MULT - 1 && vram_ok && dm_ok2) begin
                    if (vram_data !== refv[{vram_addr}]) begin errs = errs + 1; if (errs < 10) $display("ERR dma %h got %h want %h", vram_addr, vram_data, refv[{vram_addr}]); end
                    if (meas) begin dm_words <= dm_words + 1; dm_lat <= dm_lat + dm_t0; if (dm_t0 > 9 * MULT) dm_stalls <= dm_stalls + 1; end
                    dm_ptr <= dm_ptr + 1;
                    if (dm_ptr == dm_n - 1) begin dm_ph <= 0; vram_cs <= 1'b0; end
                    else begin
                        // the next address 12 clocks after this one if the data was on time
                        dm_gap <= (12 * MULT - 1 - dm_t0 > 1) ? 12 * MULT - 1 - dm_t0 : 1;
                        if (12 * MULT - 1 - dm_t0 <= 1) begin dm_gap <= 1; end
                    end
                end
            end
        end
    end

    // ================================================================ 68000: one bus cycle at a time, 19 clocks at least apart (10 MHz)
    localparam CPUT = 19 * MULT;
    integer c_kind = 0, c_t0 = 0, c_next = 0, c_pc = 0, c_run = 0, c_hot = 0, npc, nrun, nn, c_va;
    reg c_mok2 = 1'b0, c_rok2 = 1'b0;
    function [14:0] wra; input integer hot; begin wra = (rnd(4) != 0) ? (hot + rnd(256)) % 32768 : rnd(32768); end endfunction
    always @(posedge clk) begin
        c_mok2 <= main_ok; c_rok2 <= ram_ok;
        if (run) begin
            if (meas && dm_ph == 0) cpu_run_clk <= cpu_run_clk + 1;
            if (lclk == 0) c_hot <= rnd(32768);
            if (!cpu_busy) begin
                if (c_next > 0) c_next <= c_next - 1;
                else if (dm_ph == 0) begin
                    nn = rnd(100);
                    c_t0 <= 0; cpu_busy <= 1'b1;
                    if (nn < 62) begin
                        c_kind <= 0;
                        if (c_run <= 0) begin
                            nn = rnd(100); nrun = 3 + rnd(30);
                            if (nn < 70) npc = (c_pc + 1572864 - 2 * rnd(64)) % 1572864;
                            else if (nn < 95) npc = (c_hot * 2 + 2 * rnd(8192)) % 1572864;
                            else npc = 2 * rnd(786432);
                        end else begin npc = (c_pc + 2) % 1572864; nrun = c_run; end
                        c_pc <= npc; c_run <= nrun - 1;
                        main_cs <= 1'b1; main_addr <= npc >> 1;
                    end else if (nn < 80) begin
                        c_kind <= 1; ram_cs <= 1'b1; ram_we <= 1'b0; ram_dsn <= 2'b00; ram_addr <= {2'b11, 3'b000, wra(c_hot)};
                    end else if (nn < 94) begin
                        c_kind <= 2; ram_cs <= 1'b1; ram_we <= 1'b1; ram_din <= rnd(65536); nn = rnd(5);
                        ram_dsn <= (nn < 3) ? 2'b00 : (nn == 3) ? 2'b01 : 2'b10; ram_addr <= {2'b11, 3'b000, wra(c_hot)};
                    end else if (nn < 98) begin
                        c_kind <= 3; ram_cs <= 1'b1; ram_we <= 1'b1; ram_din <= rnd(65536); nn = rnd(5);
                        ram_dsn <= (nn < 3) ? 2'b00 : (nn == 3) ? 2'b01 : 2'b10;
                        c_va = (((line + 9) / 8) % 64) * 128 + (((frame / 3) % 64) * 2 + rnd(98)) % 128;
                        ram_addr <= {3'b000, c_va[16:0]};
                    end else begin
                        c_kind <= 4; ram_cs <= 1'b1; ram_we <= 1'b0; ram_dsn <= 2'b00;
                        c_va = (((line + 9) / 8) % 64) * 128 + (((frame / 3) % 64) * 2 + rnd(98)) % 128;
                        ram_addr <= {3'b000, c_va[16:0]};
                    end
                end
            end else begin
                c_t0 <= c_t0 + 1;
                if (c_kind == 0 ? (main_ok && c_mok2) : (ram_ok && c_rok2)) begin
                    if (c_kind == 0) begin
                        if (main_data !== w16f(MAIN_O + {main_addr, 1'b0})) begin errs = errs + 1; if (errs < 10) $display("ERR main %h got %h", {main_addr, 1'b0}, main_data); end
                    end else if (c_kind == 1) begin
                        if (ram_data !== wref[ram_addr[15:1]]) begin errs = errs + 1; if (errs < 10) $display("ERR wram %h got %h want %h", ram_addr, ram_data, wref[ram_addr[15:1]]); end
                    end else if (c_kind == 2) begin
                        if (!ram_dsn[0]) wref[ram_addr[15:1]][7:0] <= ram_din[7:0];
                        if (!ram_dsn[1]) wref[ram_addr[15:1]][15:8] <= ram_din[15:8];
                    end else if (c_kind == 3) begin
                        if (!ram_dsn[0]) refv[ram_addr[17:1]][7:0] <= ram_din[7:0];
                        if (!ram_dsn[1]) refv[ram_addr[17:1]][15:8] <= ram_din[15:8];
                        cpu_vw <= cpu_vw + 1;
                    end else begin
                        if (ram_data !== refv[ram_addr[17:1]]) begin errs = errs + 1; if (errs < 10) $display("ERR vram-cpu %h got %h want %h", ram_addr, ram_data, refv[ram_addr[17:1]]); end
                        cpu_vr <= cpu_vr + 1;
                    end
                    if (meas) begin cpu_acc <= cpu_acc + 1; cpu_wait <= cpu_wait + c_t0; if (c_t0 > cpu_waitmax) cpu_waitmax <= c_t0; end
                    main_cs <= 1'b0; ram_cs <= 1'b0; ram_we <= 1'b0; cpu_busy <= 1'b0;
                    c_next <= (CPUT - 2 - c_t0 > 0) ? CPUT - 2 - c_t0 : 0;
                end
            end
        end
    end

    // ================================================================ Z80 (sound program fetch) and OKI (4 voices), star
    integer z_pc = 0, z_t = 0, z_gap = 0, p_v = 0, p_t = 0;
    integer p_ptr [0:3];
    reg z_ok2 = 1'b0, p_ok2 = 1'b0;
    reg [3:0] p_cur;
    initial begin p_ptr[0] = 1000; p_ptr[1] = 70000; p_ptr[2] = 130000; p_ptr[3] = 200000; end
    always @(posedge clk) begin
        z_ok2 <= snd_ok; p_ok2 <= pcm_ok;
        if (run) begin
            if (!snd_cs) begin
                if (z_gap > 0) z_gap <= z_gap - 1;
                else begin snd_cs <= 1'b1; z_t <= 0; if (rnd(20) == 0) z_pc <= rnd(131072); else z_pc <= (z_pc + 1) % 131072; end
            end else begin
                if (snd_addr != z_pc[18:0]) snd_addr <= z_pc[18:0];
                z_t <= z_t + 1;
                if (snd_ok && z_ok2 && snd_addr == z_pc[18:0]) begin
                    if (snd_data !== w8f(SND_O + snd_addr)) begin errs = errs + 1; if (errs < 10) $display("ERR snd %h got %h", snd_addr, snd_data); end
                    snd_cs <= 1'b0; z_gap <= 30 + rnd(30); if (meas) snd_acc <= snd_acc + 1;
                end
            end
            // OKI: a voice reads its next byte every ~12.7k clocks (7.58 kHz, two samples per byte)
            if (!pcm_cs) begin
                p_t <= p_t + 1;
                if (p_t >= 3170 * MULT) begin
                    p_t <= 0; pcm_cs <= 1'b1; p_v <= (p_v + 1) % 4;
                    pcm_addr <= p_ptr[(p_v + 1) % 4][17:0]; p_ptr[(p_v + 1) % 4] <= (p_ptr[(p_v + 1) % 4] + 1) % 262144;
                end
            end else if (pcm_ok && p_ok2) begin
                if (pcm_data !== w8f(PCM_O + pcm_addr)) begin errs = errs + 1; if (errs < 10) $display("ERR pcm %h got %h", pcm_addr, pcm_data); end
                pcm_cs <= 1'b0; if (meas) pcm_acc <= pcm_acc + 1;
            end
            // star0: a rare random read
            if (!star0_cs) begin if (rnd(2000) == 0) begin star0_cs <= 1'b1; star0_addr <= (GFX_O_STAR + rnd(262144)*4) >> 2; end end
            else if (star0_ok) begin
                if (star0_data !== w32f(GFX_O + {star0_addr, 2'b00})) begin errs = errs + 1; if (errs < 10) $display("ERR star0 %h got %h", star0_addr, star0_data); end
                star0_cs <= 1'b0;
            end
        end
    end

    // ================================================================ +CDCJ=1: stored data arrives late at the other clock
    // The five memories that the other clock reads on the word of a synchronised pointer (request queues c_rqd / e_rqd / wf_d, answer rings c_rs / e_rs): when the pointer is
    // taken by the first flip-flop, the new entry is made wrong (inverted) and put right 0, 1 or 2 destination clocks later (random): data up to two clocks behind its pointer, which a
    // path without a timing bound can be. Changes on the falling edge, so no race with the design.
    integer cdcj = 0, cdc_hits = 0, jseed = 777;
    function [2:0] j2b; input [2:0] g; j2b = {g[2], g[2] ^ g[1], g[2] ^ g[1] ^ g[0]}; endfunction
`define CDC_JITTER(NAME, CK, PTR, MEM, W) \
    reg [2:0] NAME``_seen = 3'd0; reg [W-1:0] NAME``_good [0:3]; reg [W-1:0] NAME``_bad [0:3]; integer NAME``_left [0:3]; integer NAME``_i, NAME``_k; \
    initial for (NAME``_i = 0; NAME``_i < 4; NAME``_i = NAME``_i + 1) NAME``_left[NAME``_i] = 0; \
    always @(negedge CK) if (cdcj != 0) begin \
        for (NAME``_i = 0; NAME``_i < 4; NAME``_i = NAME``_i + 1) if (NAME``_left[NAME``_i] > 0) begin \
            NAME``_left[NAME``_i] = NAME``_left[NAME``_i] - 1; \
            if (NAME``_left[NAME``_i] == 0 && MEM[NAME``_i] === NAME``_bad[NAME``_i]) MEM[NAME``_i] = NAME``_good[NAME``_i]; \
        end \
        while (NAME``_seen !== j2b(PTR)) begin \
            NAME``_i = NAME``_seen[1:0]; NAME``_k = {$random(jseed)} % 3; \
            if (NAME``_k != 0) begin \
                NAME``_good[NAME``_i] = MEM[NAME``_i]; NAME``_bad[NAME``_i] = ~MEM[NAME``_i]; MEM[NAME``_i] = NAME``_bad[NAME``_i]; \
                NAME``_left[NAME``_i] = NAME``_k; cdc_hits = cdc_hits + 1; \
            end \
            NAME``_seen = NAME``_seen + 3'd1; \
        end \
    end
    `CDC_JITTER(jcq, ui,  dut.c_rwp_s0, dut.c_rqd, 23)
    `CDC_JITTER(jeq, ui,  dut.e_rwp_s0, dut.e_rqd, 23)
    `CDC_JITTER(jwf, ui,  dut.wf_wp_s0, dut.wf_d,  44)
    `CDC_JITTER(jcr, clk, dut.c_swp_s0, dut.c_rs,  128)
    `CDC_JITTER(jer, clk, dut.e_swp_s0, dut.e_rs,  128)

    // ================================================================ run
    integer i2, s_hit0 [0:8], s_miss0 [0:8], s_wait0 [0:8], t_start;
    reg [127:0] ln128;
    integer fr_end;
    reg [31:0] x_hit, x_miss;
    integer bad;
    initial begin
        if ($value$plusargs("FRAMES=%d", FRAMES)) ;
        if ($value$plusargs("WARM=%d", WARM)) ;
        if ($value$plusargs("POOL=%d", POOL)) ;
        if ($value$plusargs("OBJN=%d", OBJN)) ;
        if ($value$plusargs("CDCJ=%d", cdcj)) ;
        // the backing image: main 1.5 MB, snd 128 KB, pcm 256 KB, gfx 4 MB, VRAM 192 KB
        for (i2 = 0; i2 < 32'h180000 / 16; i2 = i2 + 1) ddr.mem[(MAIN_O >> 4) + i2] = {w32f(MAIN_O + i2*16 + 12), w32f(MAIN_O + i2*16 + 8), w32f(MAIN_O + i2*16 + 4), w32f(MAIN_O + i2*16)};
        for (i2 = 0; i2 < 32'h20000 / 16; i2 = i2 + 1) ddr.mem[(SND_O >> 4) + i2] = {w32f(SND_O + i2*16 + 12), w32f(SND_O + i2*16 + 8), w32f(SND_O + i2*16 + 4), w32f(SND_O + i2*16)};
        for (i2 = 0; i2 < 32'h40000 / 16; i2 = i2 + 1) ddr.mem[(PCM_O >> 4) + i2] = {w32f(PCM_O + i2*16 + 12), w32f(PCM_O + i2*16 + 8), w32f(PCM_O + i2*16 + 4), w32f(PCM_O + i2*16)};
        for (i2 = 0; i2 < 32'h400000 / 16; i2 = i2 + 1) ddr.mem[(GFX_O >> 4) + i2] = {w32f(GFX_O + i2*16 + 12), w32f(GFX_O + i2*16 + 8), w32f(GFX_O + i2*16 + 4), w32f(GFX_O + i2*16)};
        for (i2 = 0; i2 < 32'h40000 / 16; i2 = i2 + 1) ddr.mem[(VRAM_O >> 4) + i2] = {w32f(VRAM_O + i2*16 + 12), w32f(VRAM_O + i2*16 + 8), w32f(VRAM_O + i2*16 + 4), w32f(VRAM_O + i2*16)};
        for (i2 = 0; i2 < 131072; i2 = i2 + 1) refv[i2] = w16f(VRAM_O + 2 * i2);
        for (i2 = 0; i2 < 32768; i2 = i2 + 1) wref[i2] = 16'd0;
        repeat (30) @(posedge ui); ui_rst = 1'b0;
        repeat (700) @(posedge clk); inval = 1'b0;
        repeat (40) @(posedge clk); run = 1'b1;
        wait (frame == WARM);
        meas = 1'b1;
        for (i2 = 0; i2 < 9; i2 = i2 + 1) begin s_hit0[i2] = st_hit[32*i2 +: 32]; s_miss0[i2] = st_miss[32*i2 +: 32]; s_wait0[i2] = st_wait[32*i2 +: 32]; end
        wait (frame == WARM + FRAMES);
        meas = 1'b0;
        // let the posted writes drain, then compare the VRAM image in the DDR2 with the reference model
        run = 1'b0; cpu_busy = 1'b0;
        repeat (3000) @(posedge clk);
        bad = 0;
        for (i2 = 0; i2 < 98304; i2 = i2 + 1) begin
            ln128 = ddr.mem[(VRAM_O >> 4) + i2 / 8];
            if (ln128[16 * (i2 % 8) +: 16] !== refv[i2]) bad = bad + 1;
        end
        $display("RESULT cfg MULT=%0d FILL=%0d FILL_S=%0d lat=%0d+%0d fast=%0d frames=%0d obj/line=%0d pool=%0d", MULT, FILL, FILL_S, ddr.LAT_MIN, ddr.LAT_RND, ddr.FAST, FRAMES, OBJN, POOL);
        $display("RESULT scr  reads/frame %0d  late/frame %0d  late lines/frame %0d  avg wait %0d clk", sc_reads / FRAMES, sc_late / FRAMES, sc_latelines / FRAMES, sc_reads ? sc_wait / sc_reads : 0);
        $display("RESULT obj  reads/frame %0d  late/frame %0d  late lines/frame %0d  avg wait %0d clk", ob_reads / FRAMES, ob_late / FRAMES, ob_latelines / FRAMES, ob_reads ? ob_wait / ob_reads : 0);
        $display("RESULT dma  words/frame %0d  busy %0d clk/frame (%0d %% of the frame)  avg addr->ok %0d clk  words later than 9 clk %0d/frame  bursts overrunning the line %0d/frame", dm_words / FRAMES, dm_busy / FRAMES,
                 (100 * (dm_busy / FRAMES)) / (NLINES * LINE), dm_words ? dm_lat / dm_words : 0, dm_stalls / FRAMES, dm_over / FRAMES);
        $display("RESULT cpu  acc/frame %0d  avg wait %0d clk  max %0d  vram w/r %0d/%0d  ideal acc/frame %0d  speed %0d %%", cpu_acc / FRAMES, cpu_acc ? cpu_wait / cpu_acc : 0, cpu_waitmax, cpu_vw / FRAMES, cpu_vr / FRAMES,
                 (cpu_run_clk / FRAMES) / CPUT, (100 * (cpu_acc / FRAMES)) / ((cpu_run_clk / FRAMES) / CPUT));
        $display("RESULT snd/pcm acc/frame %0d / %0d   ddr: c cmds %0d e cmds %0d  c lat max %0d ui  writes posted %0d stall clk %0d", snd_acc / FRAMES, pcm_acc / FRAMES, st_c_cmds, st_e_cmds, st_c_lat_max, st_wr_posted, st_wr_stall);
        for (i2 = 0; i2 < 9; i2 = i2 + 1) begin
            x_hit = st_hit[32*i2 +: 32] - s_hit0[i2]; x_miss = st_miss[32*i2 +: 32] - s_miss0[i2];
            $display("RESULT cache %0d %s hit %0d miss %0d  hit-rate %0d.%0d %%  wait/miss %0d clk  max %0d clk", i2,
                     (i2 == 0) ? "scr " : (i2 == 1) ? "obj " : (i2 == 2) ? "vram" : (i2 == 3) ? "main" : (i2 == 4) ? "pcm " : (i2 == 5) ? "snd " : (i2 == 6) ? "star0" : (i2 == 7) ? "star1" : "ramv",
                     x_hit, x_miss, (x_hit + x_miss) ? (1000 * x_hit / (x_hit + x_miss)) / 10 : 0, (x_hit + x_miss) ? (1000 * x_hit / (x_hit + x_miss)) % 10 : 0,
                     x_miss ? (st_wait[32*i2 +: 32] - s_wait0[i2]) / x_miss : 0, st_wmax[16*i2 +: 16]);
        end
        if (cdcj != 0) $display("RESULT cache 9 cdc  CDC_EXTRA=%0d: %0d entries arrived late", CDC, cdc_hits);
        $display("RESULT check data errors %0d  DDR2 VRAM image mismatches %0d", errs, bad);
        if (errs == 0 && bad == 0) $display("RESULT PASS"); else $display("RESULT FAIL");
        $finish;
    end
    integer dbg = 0;
    initial begin
        if ($value$plusargs("DBG=%d", dbg)) begin
            wait (run); wait (frame * NLINES + line == dbg);
            $display("DBG hits %0d %0d %0d %0d miss %0d %0d %0d %0d  c cmds %0d e %0d  errs %0d scrptr %0d objk %0d dmptr %0d cpu acc %0d", st_hit[31:0], st_hit[63:32], st_hit[95:64], st_hit[127:96],
                st_miss[31:0], st_miss[63:32], st_miss[95:64], st_miss[127:96], st_c_cmds, st_e_cmds, errs, sc_ptr, ob_k, dm_ptr, cpu_acc);
            $finish;
        end
    end
    initial begin #2000000000; $display("RESULT TIMEOUT"); $finish; end
endmodule
