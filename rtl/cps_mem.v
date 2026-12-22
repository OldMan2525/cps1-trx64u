// SPDX-License-Identifier: GPL-3.0-or-later
// S3: the DDR2 memory bridge of the CPS-1 port (jtcps1 on TRX64U-MultiCore). Written for this project; the structure (toggle-free async
// FIFOs, c_* real-time port for the picture, e_* general port for the rest, 128 bit lines, ordered answers) follows cores/neogeo/trx/neo_mem.v.
//
// Machine side (clk, 48 MHz): the nine jtframe slot buses of jtcps1_game (cs / addr / ok / data, see synth/mem_ports.inc; the game drives
// cs and addr, this module drives data and ok), the output names are those of the game's inputs.
//   main   68000 program, ROM            cache 4 KB   c_  (id 3)       scr    scroll tiles        cache 16 KB c_ (id 0)
//   obj    sprite tiles (cs = 1)         cache 8 KB   c_  (id 1)       vram   video DMA reads     cache 8 KB  c_ (id 2, coherent)
//   snd    Z80 program                   1 line       e_  (id 1)       pcm    OKI samples         1 line      e_ (id 0)
//   star0/star1  starfield tiles         1 line       e_  (id 2, 3)   ram    68000 RAM: work RAM (0x180000.. window of ram_addr, 64 KB) in
//   block RAM, zero wait; VRAM (ram_addr[20:18] = 0) reads through a one-line coherent cache (e_, id 4), writes posted (4 entries) to the DDR2
//   and applied to both VRAM caches in place; `ram_ok` of a VRAM write comes when the write is posted, not when it reached the DDR2.
// Each cache (cps_cache.v) asks for FILL lines of 16 bytes on a miss; requests of all caches of a port go to ONE request queue
// (clk -> ui_clk), answers come back in order (up to 4 reads open), a queue of tags (meta) says whose line it is.
// DDR2 side (ui_clk, 75 MHz): c_* = neo_mem's c_* (128 bit read, byte address of the line as {0, line[26:4], 000}), e_* as neo_mem's e_*:
// one command at a time, posted writes first, then reads, then the picture writer port pw_*.
// Regions (static while the machine runs, any clock): DDR2 byte addresses; rom_base = byte 0 of the .rom payload (68000 program), the
// Z80, OKI and graphics regions at rom_base + snd_off / pcm_off / gfx_off (header bytes of the .rom, in bytes), vram_base = the 192 KB
// (256 KB reserved) of video RAM. All 16-byte aligned (the .rom regions are 1 KB aligned).
// Order assumption on the host: a read accepted after a write (e_* write, then c_* or e_* read) sees the write (the VRAM caches wait for
// the posted writes to be accepted by the e_* port before they ask for a line; host/mig_arb accepts in order).
`timescale 1ns / 1ps
module cps_mem #(
    parameter FILL_G = 2,       // lines fetched per miss (aligned group) by the scr / obj / vram / main caches; 1 = no prefetch
    parameter FILL_S = 4,       // unused (the pcm / snd / star / ram-VRAM buses have one line)
    parameter AGE = 40,         // clocks a ram-VRAM / vram / main demand may wait behind the higher priorities
    parameter PF_MAX = 2,       // a prefetch is asked only while at most PF_MAX of the 4 reads of the port are open
    parameter SB_SCR = 9,       // log2 sets of the scr / obj / vram / main caches (2 ways x 16 bytes x 2^SB: 8 -> 8 KB)
    parameter SB_OBJ = 8,
    parameter SB_VRAM = 8,
    parameter SB_MAIN = 7,
    parameter NP_V = 2,         // pending lines of the vram / main caches (2 are enough for FILL_G = 2; scr / obj keep 4)
    parameter STATS = 0,        // 1: the st_* counters run (bench, debug); 0: they read 0 and cost no logic
    parameter SHADOW = 0,       // 1: the spf_* port: scroll lines wanted ahead (cps_scr_shadow); 0: the port is ignored
    parameter CDC_EXTRA = 1     // 1: a pointer that says "stored data is there" passes a third flip-flop before the other clock reads the data; 0: the two of
                                // builds up to b0519771, only for the bench's negative control (sim/mem, +CDCJ=1)
) (
    input  wire         clk,                    // machine clock (48 MHz)
    input  wire         ui_clk,
    input  wire         ui_rst,
    input  wire         inval,                  // machine in reset (any clock, 2-flop synchronised here): caches off and cleared; hold >= 300 clocks
    input  wire [31:0]  rom_base,
    input  wire [31:0]  snd_off,
    input  wire [31:0]  pcm_off,
    input  wire [31:0]  gfx_off,
    input  wire [31:0]  vram_base,

    // ---- jtcps1_game memory buses
    input  wire         ram_cs,   input wire [20:1] ram_addr, input wire ram_we, input wire [15:0] ram_din, input wire [1:0] ram_dsn,
    output wire [15:0]  ram_data, output wire ram_ok,
    input  wire         vram_cs,  input wire [17:1] vram_addr, output wire [15:0] vram_data, output wire vram_ok,
    input  wire         main_cs,  input wire [21:1] main_addr, output wire [15:0] main_data, output wire main_ok,
    input  wire         snd_cs,   input wire [18:0] snd_addr,  output wire [7:0]  snd_data,  output wire snd_ok,
    input  wire         pcm_cs,   input wire [17:0] pcm_addr,  output wire [7:0]  pcm_data,  output wire pcm_ok,
    input  wire [22:2]  obj_addr,                              output wire [31:0] obj_data,  output wire obj_ok,
    input  wire         scr_cs,   input wire [22:2] scr_addr,  output wire [31:0] scr_data,  output wire scr_ok,
    input  wire         star0_cs, input wire [22:2] star0_addr, output wire [31:0] star0_data, output wire star0_ok,
    input  wire         star1_cs, input wire [22:2] star1_addr, output wire [31:0] star1_data, output wire star1_ok,

    // ---- scroll prefetch (cps_scr_shadow): a line of the gfx region, spf_v held until spf_ack
    input  wire         spf_v,
    input  wire [18:0]  spf_line,               // scr_addr[22:4]
    output wire         spf_ack,

    // ---- the picture writer (neo_pixw.v): a 128 bit write on e_*; pw_en stays until pw_rdy
    input  wire         pw_en,
    input  wire [26:0]  pw_addr,                // 16 bit word address
    input  wire [127:0] pw_data,
    output reg          pw_rdy = 1'b0,

    // ---- the host's ports (as neo_mem)
    output reg  [26:0]  c_addr_o = 27'd0,
    output reg  [2:0]   c_cmd = 3'd0,
    output reg          c_en = 1'b0,
    input  wire         c_rdy,
    output wire [127:0] c_wdf_data,
    output wire [15:0]  c_wdf_mask,
    output wire         c_wdf_wren,
    input  wire [127:0] c_rd_data,
    input  wire         c_rd_valid,
    output reg  [26:0]  e_addr = 27'd0,
    output reg  [2:0]   e_cmd = 3'd0,
    output reg          e_en = 1'b0,
    input  wire         e_rdy,
    output reg  [127:0] e_wdf_data = 128'd0,
    output reg  [15:0]  e_wdf_mask = 16'h0000,
    output wire         e_wdf_wren,
    input  wire         e_rd_valid,

    // ---- counters (clk domain, free running): per bus 0 scr, 1 obj, 2 vram, 3 main, 4 pcm, 5 snd, 6 star0, 7 star1, 8 ram-VRAM reads
    output wire [9*32-1:0] st_hit,
    output wire [9*32-1:0] st_miss,
    output wire [9*32-1:0] st_wait,
    output wire [9*16-1:0] st_wmax,
    output reg  [31:0]  st_wr_posted = 32'd0,
    output reg  [31:0]  st_wr_stall = 32'd0,        // clocks a VRAM write waited for a free queue entry or the caches
    output reg  [31:0]  st_c_cmds = 32'd0,          // ui_clk domain
    output reg  [31:0]  st_e_cmds = 32'd0,
    output reg  [7:0]   st_c_lat_max = 8'd0,        // longest c_* read, command to data (queue wait included), ui_clk cycles, saturating at 255

    // ---- debug probes of the VRAM write path (always there, never reset; word i = pr[32*i +: 32]; cps_probe takes them into cpu_clk). docs/S13-debug.md
    //  0 VRAM writes pushed into the write queue (clk)        1 queue entries accepted by the e_ port (ui_clk)    2 picture writes accepted (ui_clk)
    //  3 e_ read commands accepted (ui_clk)                   4 c_ reads asked for the video DMA's VRAM cache (clk)
    //  5 pushes with both byte strobes off (clk)              6 byte address wf_ba of the last push (clk)
    //  7 e_addr (16 bit word address) of the last VRAM write issued (ui_clk)   8 its {mask, data} (ui_clk)        9 the VRAM base the bridge uses, bytes (clk)
    output wire [10*32-1:0] pr,

    // ---- S15: the DDR2 echo self-test (docs/S15-echo.md). Runs in ui_clk, only while the machine is held (inval high): writes two lines at VRAM +0x3E000 through the e_ port, reads them
    //  back through the e_ and the c_ port. ec_go is a toggle (any clock) with ec_seed stable beside it; ec_done toggles when ec_stat / ec_res are final (they then stand still).
    input  wire         ec_go,
    input  wire [7:0]   ec_seed,
    output reg          ec_done = 1'b0,
    output reg  [31:0]  ec_stat = 32'd0,            // b2 refused (machine not held), b3 timeout, b4 e_ line A ok, b5 e_ B ok, b6 c_ A ok, b7 c_ B ok, b23:16 step of a timeout (0xFF: waiting for an idle port)
    output reg  [511:0] ec_res = 512'd0             // line A by e_, line B by e_, line A by c_, line B by c_ (128 bits each)
);
    localparam ST = (STATS != 0);
    assign c_wdf_data = 128'd0;
    assign c_wdf_mask = 16'hFFFF;
    assign c_wdf_wren = 1'b0;
    assign e_wdf_wren = e_en && (e_cmd == 3'b000);

    function [2:0] b2g; input [2:0] b; b2g = b ^ (b >> 1); endfunction
    function [2:0] g2b; input [2:0] g; g2b = {g[2], g[2] ^ g[1], g[2] ^ g[1] ^ g[0]}; endfunction

    // ================================================================ clk domain
    (* ASYNC_REG = "TRUE" *) reg [1:0] inv_s = 2'b11;
    always @(posedge clk) inv_s <= {inv_s[0], inval};
    wire inv = inv_s[1];

    // region bases as line addresses (static inputs: registered, no synchroniser)
    reg [22:0] bl_main = 23'd0, bl_snd = 23'd0, bl_pcm = 23'd0, bl_gfx = 23'd0, bl_vram = 23'd0;
    always @(posedge clk) begin
        bl_main <= rom_base[26:4];
        bl_snd  <= rom_base[26:4] + snd_off[26:4];
        bl_pcm  <= rom_base[26:4] + pcm_off[26:4];
        bl_gfx  <= rom_base[26:4] + gfx_off[26:4];
        bl_vram <= vram_base[26:4];
    end

    // ---------------------------------------------------------------- the nine caches
    wire [9*32-1:0] h_hit, h_miss, h_wait;
    wire [9*16-1:0] h_wmax;
    wire [2:0] wf_rpg_u, c_swpg_u, e_swpg_u;
    // c_ port: scr (0), obj (1), vram (2), main (3)
    wire sc_rq_v, ob_rq_v, vr_rq_v, mn_rq_v, sc_ack, ob_ack, vr_ack, mn_ack, sc_dem, ob_dem, vr_dem, mn_dem;
    wire [18:0] sc_rq_line, ob_rq_line;  wire [13:0] vr_rq_line;  wire [17:0] mn_rq_line;
    wire [1:0] sc_rq_slot, ob_rq_slot, vr_rq_slot, mn_rq_slot;
    wire sc_rdy, ob_rdy, vr_rdy, mn_rdy;
    // e_ port: pcm (0), snd (1), star0 (2), star1 (3), ramv (4)
    wire pc_rq_v, sn_rq_v, s0_rq_v, s1_rq_v, rv_rq_v, pc_ack, sn_ack, s0_ack, s1_ack, rv_ack, pc_dem, sn_dem, s0_dem, s1_dem, rv_dem;
    wire [13:0] pc_rq_line;  wire [14:0] sn_rq_line;  wire [18:0] s0_rq_line, s1_rq_line;  wire [13:0] rv_rq_line;
    wire [1:0] pc_rq_slot, sn_rq_slot, s0_rq_slot, s1_rq_slot, rv_rq_slot;
    wire pc_rdy, sn_rdy, s0_rdy, s1_rdy, rv_rdy;

    // write queue state needed by the holds
    reg [2:0] wf_wp = 3'd0;
    reg [2:0] wf_wpg = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] wf_rpg_s0 = 3'd0, wf_rpg_s1 = 3'd0;     // ui_clk read pointer, gray, into clk
    wire [2:0] wf_rp_c = g2b(wf_rpg_s1);
    wire [2:0] wf_n = wf_wp - wf_rp_c;
    wire wr_pend = (wf_n != 3'd0);
    always @(posedge clk) begin wf_rpg_s0 <= wf_rpg_u; wf_rpg_s1 <= wf_rpg_s0; end

    // update op data (VRAM write applied to the two VRAM caches)
    reg         need_uv = 1'b0, need_ur = 1'b0;
    reg [13:0]  upd_line = 14'd0;
    reg [15:0]  upd_be = 16'd0;
    reg [127:0] upd_data = 128'd0;

    // C response side
    wire [127:0] c_rsd;
    wire [23:0]  c_mh;
    wire c_rhave;
    wire [1:0] c_id = c_mh[22:21];
    wire [1:0] c_slot = c_mh[20:19];
    wire c_tgt_rdy = (c_id == 2'd0) ? sc_rdy : (c_id == 2'd1) ? ob_rdy : (c_id == 2'd2) ? vr_rdy : mn_rdy;
    wire c_issue = c_rhave && c_tgt_rdy;
    wire sc_op_v = c_issue && c_id == 2'd0;
    wire ob_op_v = c_issue && c_id == 2'd1;
    wire vr_ins  = c_issue && c_id == 2'd2;
    wire mn_op_v = c_issue && c_id == 2'd3;
    wire vr_upd_go = need_uv && !vr_ins && vr_rdy;
    // E response side
    wire [127:0] e_rsd;
    wire [23:0]  e_mh;
    wire e_rhave;
    wire [2:0] e_id = e_mh[23:21];
    wire [1:0] e_slot = e_mh[20:19];
    wire e_tgt_rdy = (e_id == 3'd0) ? pc_rdy : (e_id == 3'd1) ? sn_rdy : (e_id == 3'd2) ? s0_rdy : (e_id == 3'd3) ? s1_rdy : rv_rdy;
    wire e_issue = e_rhave && e_tgt_rdy;
    wire pc_op_v = e_issue && e_id == 3'd0;
    wire sn_op_v = e_issue && e_id == 3'd1;
    wire s0_op_v = e_issue && e_id == 3'd2;
    wire s1_op_v = e_issue && e_id == 3'd3;
    wire rv_ins  = e_issue && e_id == 3'd4;
    wire rv_upd_go = need_ur && !rv_ins && rv_rdy;

    wire [15:0] ramv_dout; wire ramv_ok;
    wire [127:0] ops_data_c = c_rsd, ops_data_e = e_rsd;

    cps_cache #(.AW(23), .DW(32), .SB(SB_SCR), .FILL(FILL_G), .STATS(STATS), .PF(SHADOW), .HASH(SHADOW)) u_scr (
        .pf_v(spf_v), .pf_line(spf_line), .pf_ack(spf_ack),
        .clk(clk), .inval(inv), .cs(scr_cs), .addr({scr_addr, 2'b00}), .dout(scr_data), .ok(scr_ok),
        .rq_v(sc_rq_v), .rq_dem(sc_dem), .rq_line(sc_rq_line), .rq_slot(sc_rq_slot), .rq_ack(sc_ack), .rq_hold(1'b0),
        .op_rdy(sc_rdy), .op_v(sc_op_v), .op_upd(1'b0), .op_line(c_mh[18:0]), .op_slot(c_slot), .op_data(c_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[0*32 +: 32]), .st_miss(h_miss[0*32 +: 32]), .st_wait(h_wait[0*32 +: 32]), .st_wmax(h_wmax[0*16 +: 16]));
    cps_cache #(.AW(23), .DW(32), .SB(SB_OBJ), .FILL(FILL_G), .STATS(STATS)) u_obj (
        /* verilator lint_off PINCONNECTEMPTY */
        .pf_v(1'b0), .pf_line(19'd0), .pf_ack(),
        /* verilator lint_on PINCONNECTEMPTY */
        .clk(clk), .inval(inv), .cs(1'b1), .addr({obj_addr, 2'b00}), .dout(obj_data), .ok(obj_ok),
        .rq_v(ob_rq_v), .rq_dem(ob_dem), .rq_line(ob_rq_line), .rq_slot(ob_rq_slot), .rq_ack(ob_ack), .rq_hold(1'b0),
        .op_rdy(ob_rdy), .op_v(ob_op_v), .op_upd(1'b0), .op_line(c_mh[18:0]), .op_slot(c_slot), .op_data(c_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[1*32 +: 32]), .st_miss(h_miss[1*32 +: 32]), .st_wait(h_wait[1*32 +: 32]), .st_wmax(h_wmax[1*16 +: 16]));
    cps_cache #(.AW(18), .DW(16), .SB(SB_VRAM), .FILL(FILL_G), .UPD(1), .NP(NP_V), .STATS(STATS)) u_vram (
        /* verilator lint_off PINCONNECTEMPTY */
        .pf_v(1'b0), .pf_line(14'd0), .pf_ack(),
        /* verilator lint_on PINCONNECTEMPTY */
        .clk(clk), .inval(inv), .cs(vram_cs), .addr({vram_addr, 1'b0}), .dout(vram_data), .ok(vram_ok),
        .rq_v(vr_rq_v), .rq_dem(vr_dem), .rq_line(vr_rq_line), .rq_slot(vr_rq_slot), .rq_ack(vr_ack), .rq_hold(wr_pend),
        .op_rdy(vr_rdy), .op_v(vr_ins | vr_upd_go), .op_upd(!vr_ins), .op_line(vr_ins ? c_mh[13:0] : upd_line), .op_slot(c_slot),
        .op_data(vr_ins ? c_rsd : upd_data), .op_be(vr_ins ? 16'hFFFF : upd_be),
        .st_hit(h_hit[2*32 +: 32]), .st_miss(h_miss[2*32 +: 32]), .st_wait(h_wait[2*32 +: 32]), .st_wmax(h_wmax[2*16 +: 16]));
    cps_cache #(.AW(22), .DW(16), .SB(SB_MAIN), .FILL(FILL_G), .NP(NP_V), .STATS(STATS)) u_main (
        /* verilator lint_off PINCONNECTEMPTY */
        .pf_v(1'b0), .pf_line(18'd0), .pf_ack(),
        /* verilator lint_on PINCONNECTEMPTY */
        .clk(clk), .inval(inv), .cs(main_cs), .addr({main_addr, 1'b0}), .dout(main_data), .ok(main_ok),
        .rq_v(mn_rq_v), .rq_dem(mn_dem), .rq_line(mn_rq_line), .rq_slot(mn_rq_slot), .rq_ack(mn_ack), .rq_hold(1'b0),
        .op_rdy(mn_rdy), .op_v(mn_op_v), .op_upd(1'b0), .op_line(c_mh[17:0]), .op_slot(c_slot), .op_data(c_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[3*32 +: 32]), .st_miss(h_miss[3*32 +: 32]), .st_wait(h_wait[3*32 +: 32]), .st_wmax(h_wmax[3*16 +: 16]));
    cps_line #(.AW(18), .DW(8), .STATS(STATS)) u_pcm (
        .clk(clk), .inval(inv), .cs(pcm_cs), .addr(pcm_addr), .dout(pcm_data), .ok(pcm_ok),
        .rq_v(pc_rq_v), .rq_dem(pc_dem), .rq_line(pc_rq_line), .rq_slot(pc_rq_slot), .rq_ack(pc_ack), .rq_hold(1'b0),
        .op_rdy(pc_rdy), .op_v(pc_op_v), .op_upd(1'b0), .op_line(e_mh[13:0]), .op_slot(e_slot), .op_data(e_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[4*32 +: 32]), .st_miss(h_miss[4*32 +: 32]), .st_wait(h_wait[4*32 +: 32]), .st_wmax(h_wmax[4*16 +: 16]));
    cps_line #(.AW(19), .DW(8), .STATS(STATS)) u_snd (
        .clk(clk), .inval(inv), .cs(snd_cs), .addr(snd_addr), .dout(snd_data), .ok(snd_ok),
        .rq_v(sn_rq_v), .rq_dem(sn_dem), .rq_line(sn_rq_line), .rq_slot(sn_rq_slot), .rq_ack(sn_ack), .rq_hold(1'b0),
        .op_rdy(sn_rdy), .op_v(sn_op_v), .op_upd(1'b0), .op_line(e_mh[14:0]), .op_slot(e_slot), .op_data(e_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[5*32 +: 32]), .st_miss(h_miss[5*32 +: 32]), .st_wait(h_wait[5*32 +: 32]), .st_wmax(h_wmax[5*16 +: 16]));
    cps_line #(.AW(23), .DW(32), .STATS(STATS)) u_star0 (
        .clk(clk), .inval(inv), .cs(star0_cs), .addr({star0_addr, 2'b00}), .dout(star0_data), .ok(star0_ok),
        .rq_v(s0_rq_v), .rq_dem(s0_dem), .rq_line(s0_rq_line), .rq_slot(s0_rq_slot), .rq_ack(s0_ack), .rq_hold(1'b0),
        .op_rdy(s0_rdy), .op_v(s0_op_v), .op_upd(1'b0), .op_line(e_mh[18:0]), .op_slot(e_slot), .op_data(e_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[6*32 +: 32]), .st_miss(h_miss[6*32 +: 32]), .st_wait(h_wait[6*32 +: 32]), .st_wmax(h_wmax[6*16 +: 16]));
    cps_line #(.AW(23), .DW(32), .STATS(STATS)) u_star1 (
        .clk(clk), .inval(inv), .cs(star1_cs), .addr({star1_addr, 2'b00}), .dout(star1_data), .ok(star1_ok),
        .rq_v(s1_rq_v), .rq_dem(s1_dem), .rq_line(s1_rq_line), .rq_slot(s1_rq_slot), .rq_ack(s1_ack), .rq_hold(1'b0),
        .op_rdy(s1_rdy), .op_v(s1_op_v), .op_upd(1'b0), .op_line(e_mh[18:0]), .op_slot(e_slot), .op_data(e_rsd), .op_be(16'hFFFF),
        .st_hit(h_hit[7*32 +: 32]), .st_miss(h_miss[7*32 +: 32]), .st_wait(h_wait[7*32 +: 32]), .st_wmax(h_wmax[7*16 +: 16]));

    wire ramv_cs = ram_cs && (ram_addr[20:18] == 3'b000) && !ram_we;
    cps_line #(.AW(18), .DW(16), .UPD(1), .STATS(STATS)) u_ramv (
        .clk(clk), .inval(inv), .cs(ramv_cs), .addr({ram_addr[17:1], 1'b0}), .dout(ramv_dout), .ok(ramv_ok),
        .rq_v(rv_rq_v), .rq_dem(rv_dem), .rq_line(rv_rq_line), .rq_slot(rv_rq_slot), .rq_ack(rv_ack), .rq_hold(wr_pend),
        .op_rdy(rv_rdy), .op_v(rv_ins | rv_upd_go), .op_upd(!rv_ins), .op_line(rv_ins ? e_mh[13:0] : upd_line), .op_slot(e_slot),
        .op_data(rv_ins ? e_rsd : upd_data), .op_be(rv_ins ? 16'hFFFF : upd_be),
        .st_hit(h_hit[8*32 +: 32]), .st_miss(h_miss[8*32 +: 32]), .st_wait(h_wait[8*32 +: 32]), .st_wmax(h_wmax[8*16 +: 16]));
    assign st_hit = h_hit; assign st_miss = h_miss; assign st_wait = h_wait; assign st_wmax = h_wmax;

    // ---------------------------------------------------------------- the ram bus: work RAM, VRAM, nothing
    wire wram_sel = ram_cs && (ram_addr[20:19] == 2'b11);
    wire vram_sel = ram_cs && (ram_addr[20:18] == 3'b000);
    wire oth_sel  = ram_cs && !wram_sel && !vram_sel;
    reg [15:0] wram [0:32767];
    integer wi;
    // synthesis translate_off
    initial for (wi = 0; wi < 32768; wi = wi + 1) wram[wi] = 16'd0;
    // synthesis translate_on
    reg [14:0] w_a = 15'd0;
    reg        w_cs = 1'b0, w_we = 1'b0, o_cs = 1'b0;
    reg [15:0] w_din = 16'd0;
    reg [1:0]  w_dsn = 2'b11;
    reg [15:0] wr_q = 16'd0;
    wire w_wr = w_cs && w_we;
    wire [14:0] w_adr = w_wr ? w_a : ram_addr[15:1];
    always @(posedge clk) begin
        w_a <= ram_addr[15:1]; w_cs <= wram_sel; w_we <= ram_we; w_din <= ram_din; w_dsn <= ram_dsn; o_cs <= oth_sel;
        if (w_wr) begin
            if (!w_dsn[0]) wram[w_a][7:0]  <= w_din[7:0];
            if (!w_dsn[1]) wram[w_a][15:8] <= w_din[15:8];
        end
        wr_q <= wram[w_adr];
    end
    wire wram_ok = wram_sel && w_cs && (w_a == ram_addr[15:1]) && (w_we == ram_we);

    // VRAM writes: posted into the write queue (4 entries) and applied to both VRAM caches
    wire wr_v = vram_sel && ram_we;
    reg wp_flag = 1'b0;
    wire wf_full = (wf_n >= 3'd4);
    wire [26:0] wf_ba = {bl_vram, 4'b0000} + {9'd0, ram_addr[17:1], 1'b0};
    reg [43:0] wf_d [0:3];
    wire [15:0] be_new = {14'd0, ~ram_dsn} << {ram_addr[3:1], 1'b0};
    wire wpost = wr_v && !wp_flag && !wf_full && !need_uv && !need_ur && !inv;
    always @(posedge clk) begin
        if (!wr_v) wp_flag <= 1'b0;
        if (wpost) begin
            wf_d[wf_wp[1:0]] <= {wf_ba[26:1], ram_din, ram_dsn};
            wf_wp <= wf_wp + 1'd1; wf_wpg <= b2g(wf_wp + 1'd1);
            wp_flag <= 1'b1; need_uv <= 1'b1; need_ur <= 1'b1;
            upd_line <= ram_addr[17:4]; upd_be <= be_new; upd_data <= {8{ram_din}};
            if (ST) st_wr_posted <= st_wr_posted + 1'd1;
        end
        if (ST && wr_v && !wp_flag && !wpost) st_wr_stall <= st_wr_stall + 1'd1;
        if (vr_upd_go) need_uv <= 1'b0;
        if (rv_upd_go) need_ur <= 1'b0;
    end
    wire wr_ok = wr_v && wp_flag && !need_uv && !need_ur;

    // probes (see the port list): clk side here, ui_clk side in the E port
    reg [31:0] pr_push = 32'd0, pr_nomask = 32'd0, pr_wfba = 32'd0, pr_crdv = 32'd0;
    reg [31:0] pr_pop = 32'd0, pr_pw = 32'd0, pr_erd = 32'd0, pr_waddr = 32'd0, pr_wmd = 32'd0;
    always @(posedge clk) begin
        if (wpost) begin
            pr_push <= pr_push + 1'd1; pr_wfba <= {5'd0, wf_ba};
            if (ram_dsn == 2'b11) pr_nomask <= pr_nomask + 1'd1;
        end
        if (vr_ack) pr_crdv <= pr_crdv + 1'd1;
    end
    assign pr = {{5'd0, bl_vram, 4'b0000}, pr_wmd, pr_waddr, pr_wfba, pr_nomask, pr_crdv, pr_erd, pr_pw, pr_pop, pr_push};

    assign ram_ok   = wram_sel ? wram_ok : vram_sel ? (ram_we ? wr_ok : ramv_ok) : (oth_sel && o_cs);
    assign ram_data = wram_sel ? wr_q : vram_sel ? ramv_dout : 16'd0;

    // ================================================================ C port plumbing (clk side): request queue, tag queue, answer ring
    reg [22:0] c_rqd [0:3];
    reg [2:0]  c_rwp = 3'd0, c_rwpg = 3'd0;
    reg [23:0] c_mt [0:3];
    reg [2:0]  c_mw = 3'd0, c_sr = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] c_swp_s0 = 3'd0, c_swp_s1 = 3'd0;
    reg [2:0]  c_swp_s2 = 3'd0;                                 // CDC_EXTRA: one stage more than the answer data (c_rs) needs to be seen
    wire [2:0] c_swp_c = g2b((CDC_EXTRA != 0) ? c_swp_s2 : c_swp_s1);
    reg [127:0] c_rs [0:3];
    wire [2:0] c_mn = c_mw - c_sr;
    wire c_can = (c_mn < 3'd4);
    wire [3:0] c_rqv = {mn_rq_v, vr_rq_v, ob_rq_v, sc_rq_v};
    wire [3:0] c_dv = c_rqv & {mn_dem, vr_dem, ob_dem, sc_dem};          // demands first (scr > obj > vram > main), prefetches only
    wire [3:0] c_pv = c_rqv & ~{mn_dem, vr_dem, ob_dem, sc_dem};         // while two slots of the four stay free for a demand
    reg [6:0] c_age = 7'd0;                                               // a vram / main demand that waited AGE clocks goes first (no starvation by scr / obj)
    wire c_low = |c_dv[3:2];
    wire c_force = c_low && (c_age >= AGE);
    wire [3:0] c_sv = c_force ? {c_dv[3:2], 2'b00} : (|c_dv) ? c_dv : c_pv;
    wire [1:0] c_pick = c_sv[0] ? 2'd0 : c_sv[1] ? 2'd1 : c_sv[2] ? 2'd2 : 2'd3;
    wire c_push = ((|c_dv) ? c_can : ((|c_pv) && c_mn <= PF_MAX)) && !inv;
    assign sc_ack = c_push && c_pick == 2'd0;
    assign ob_ack = c_push && c_pick == 2'd1;
    assign vr_ack = c_push && c_pick == 2'd2;
    assign mn_ack = c_push && c_pick == 2'd3;
    wire [22:0] c_base = (c_pick == 2'd0 || c_pick == 2'd1) ? bl_gfx : (c_pick == 2'd2) ? bl_vram : bl_main;
    wire [18:0] c_lsel = (c_pick == 2'd0) ? sc_rq_line : (c_pick == 2'd1) ? ob_rq_line : (c_pick == 2'd2) ? {5'd0, vr_rq_line} : {1'b0, mn_rq_line};
    wire [1:0]  c_ssel = (c_pick == 2'd0) ? sc_rq_slot : (c_pick == 2'd1) ? ob_rq_slot : (c_pick == 2'd2) ? vr_rq_slot : mn_rq_slot;
    always @(posedge clk) begin
        c_swp_s0 <= c_swpg_u; c_swp_s1 <= c_swp_s0; c_swp_s2 <= c_swp_s1;
        if (!c_low || (c_push && c_pick[1])) c_age <= 7'd0; else if (c_age != 7'h7F) c_age <= c_age + 1'd1;
        if (c_push) begin
            c_rqd[c_rwp[1:0]] <= c_base + {4'd0, c_lsel};
            c_mt[c_mw[1:0]] <= {1'b0, c_pick, c_ssel, c_lsel};
            c_rwp <= c_rwp + 1'd1; c_rwpg <= b2g(c_rwp + 1'd1);
            c_mw <= c_mw + 1'd1;
        end
        if (c_issue) c_sr <= c_sr + 1'd1;
    end
    assign c_rhave = (c_swp_c != c_sr);
    assign c_mh = c_mt[c_sr[1:0]];
    assign c_rsd = c_rs[c_sr[1:0]];

    // ================================================================ E port plumbing
    reg [22:0] e_rqd [0:3];
    reg [2:0]  e_rwp = 3'd0, e_rwpg = 3'd0;
    reg [23:0] e_mt [0:3];
    reg [2:0]  e_mw = 3'd0, e_sr = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] e_swp_s0 = 3'd0, e_swp_s1 = 3'd0;
    reg [2:0]  e_swp_s2 = 3'd0;
    wire [2:0] e_swp_c = g2b((CDC_EXTRA != 0) ? e_swp_s2 : e_swp_s1);
    reg [127:0] e_rs [0:3];
    wire [2:0] e_mn = e_mw - e_sr;
    wire e_can = (e_mn < 3'd4);
    wire [4:0] e_rqv = {rv_rq_v, s1_rq_v, s0_rq_v, sn_rq_v, pc_rq_v};
    wire [4:0] e_dv = e_rqv & {rv_dem, s1_dem, s0_dem, sn_dem, pc_dem};
    wire [4:0] e_pv = e_rqv & ~{rv_dem, s1_dem, s0_dem, sn_dem, pc_dem};
    reg [6:0] e_age = 7'd0;
    wire e_low = e_dv[4];
    wire e_force = e_low && (e_age >= AGE);
    wire [4:0] e_sv = e_force ? 5'b10000 : (|e_dv) ? e_dv : e_pv;
    wire [2:0] e_pick = e_sv[0] ? 3'd0 : e_sv[1] ? 3'd1 : e_sv[2] ? 3'd2 : e_sv[3] ? 3'd3 : 3'd4;
    wire e_push = ((|e_dv) ? e_can : ((|e_pv) && e_mn <= PF_MAX)) && !inv;
    assign pc_ack = e_push && e_pick == 3'd0;
    assign sn_ack = e_push && e_pick == 3'd1;
    assign s0_ack = e_push && e_pick == 3'd2;
    assign s1_ack = e_push && e_pick == 3'd3;
    assign rv_ack = e_push && e_pick == 3'd4;
    wire [22:0] e_base = (e_pick == 3'd0) ? bl_pcm : (e_pick == 3'd1) ? bl_snd : (e_pick == 3'd4) ? bl_vram : bl_gfx;
    wire [18:0] e_lsel = (e_pick == 3'd0) ? {5'd0, pc_rq_line} : (e_pick == 3'd1) ? {4'd0, sn_rq_line} : (e_pick == 3'd2) ? s0_rq_line :
                         (e_pick == 3'd3) ? s1_rq_line : {5'd0, rv_rq_line};
    wire [1:0]  e_ssel = (e_pick == 3'd0) ? pc_rq_slot : (e_pick == 3'd1) ? sn_rq_slot : (e_pick == 3'd2) ? s0_rq_slot :
                         (e_pick == 3'd3) ? s1_rq_slot : rv_rq_slot;
    always @(posedge clk) begin
        e_swp_s0 <= e_swpg_u; e_swp_s1 <= e_swp_s0; e_swp_s2 <= e_swp_s1;
        if (!e_low || (e_push && e_pick == 3'd4)) e_age <= 7'd0; else if (e_age != 7'h7F) e_age <= e_age + 1'd1;
        if (e_push) begin
            e_rqd[e_rwp[1:0]] <= e_base + {4'd0, e_lsel};
            e_mt[e_mw[1:0]] <= {e_pick, e_ssel, e_lsel};
            e_rwp <= e_rwp + 1'd1; e_rwpg <= b2g(e_rwp + 1'd1);
            e_mw <= e_mw + 1'd1;
        end
        if (e_issue) e_sr <= e_sr + 1'd1;
    end
    assign e_rhave = (e_swp_c != e_sr);
    assign e_mh = e_mt[e_sr[1:0]];
    assign e_rsd = e_rs[e_sr[1:0]];

    // ================================================================ ui_clk domain
    localparam [1:0] E_IDLE = 2'd0, E_RD = 2'd1, E_WR = 2'd2, E_EC = 2'd3;
    reg [1:0] es = E_IDLE;
    // S15 echo state (the FSM is state E_EC of the E port below)
    reg        ec_ph = 1'b0;                            // 0 issue the step, 1 wait for it
    reg [4:0]  ec_n = 5'd0;                             // 0 write A, 1 write B's background, 2..9 words lane 0..7, 10..17 single bytes lane 0..7, 18/19 e_ read A/B, 20/21 c_ read A/B
    wire       ec_cgo = (es == E_EC) && !ec_ph && (ec_n >= 5'd20) && !c_en && !ui_rst;
    wire [22:0] ec_line = bl_vram + 23'h003E00 + {22'd0, ec_n[0]};      // for the reads: A on even steps, B on odd ones
    wire       ec_abort;
    // ---- C port
    (* ASYNC_REG = "TRUE" *) reg [2:0] c_rwp_s0 = 3'd0, c_rwp_s1 = 3'd0;
    reg [2:0] c_rrp = 3'd0;
    reg [2:0] c_swp = 3'd0, c_swpg = 3'd0;
    assign c_swpg_u = c_swpg;
    reg [2:0] c_rwp_s2 = 3'd0;                                  // CDC_EXTRA: the request c_rqd is read one ui clock after the pointer has arrived
    wire c_have = (g2b((CDC_EXTRA != 0) ? c_rwp_s2 : c_rwp_s1) != c_rrp);
    wire c_go = c_have && (!c_en || c_rdy) && !ui_rst;
    reg [2:0] c_open = 3'd0;
    reg [15:0] ui_cyc = 16'd0;
    reg [15:0] c_ts [0:3];
    reg [2:0]  c_tw = 3'd0, c_tr = 3'd0;
    wire [15:0] c_lat16 = ui_cyc - c_ts[c_tr[1:0]];
    always @(posedge ui_clk) begin
        c_rwp_s0 <= c_rwpg; c_rwp_s1 <= c_rwp_s0; c_rwp_s2 <= c_rwp_s1;
        if (ST) ui_cyc <= ui_cyc + 1'd1;
        if (ui_rst) begin
            c_en <= 1'b0; c_tw <= 3'd0; c_tr <= 3'd0;
        end else begin
            if (c_en && c_rdy) c_en <= 1'b0;
            if (c_go) begin
                c_en <= 1'b1; c_cmd <= 3'b001; c_addr_o <= {1'b0, c_rqd[c_rrp[1:0]], 3'b000};
                c_rrp <= c_rrp + 1'd1; if (ST) st_c_cmds <= st_c_cmds + 1'd1;
                if (ST) c_ts[c_tw[1:0]] <= ui_cyc;
                c_tw <= c_tw + 1'd1;
            end
            if (ec_cgo) begin c_en <= 1'b1; c_cmd <= 3'b001; c_addr_o <= {1'b0, ec_line, 3'b000}; end
            if (ec_abort) c_en <= 1'b0;
            if (c_rd_valid && es != E_EC) begin                 // the echo's own reads stay out of the answer ring
                c_rs[c_swp[1:0]] <= c_rd_data;
                c_swp <= c_swp + 1'd1; c_swpg <= b2g(c_swp + 1'd1);
                c_tr <= c_tr + 1'd1;
                if (ST && c_lat16 > {8'd0, st_c_lat_max}) st_c_lat_max <= (c_lat16 > 16'd255) ? 8'd255 : c_lat16[7:0];
            end
            c_open <= c_open + (c_go ? 3'd1 : 3'd0) - ((c_rd_valid && es != E_EC) ? 3'd1 : 3'd0);
        end
    end

    // ---- E port: posted writes first, then reads of the caches, then the picture writer; one command at a time
    (* ASYNC_REG = "TRUE" *) reg [2:0] e_rwp_s0 = 3'd0, e_rwp_s1 = 3'd0, wf_wp_s0 = 3'd0, wf_wp_s1 = 3'd0;
    reg [2:0] e_rrp = 3'd0;
    reg [2:0] wf_rp = 3'd0, wf_rpg = 3'd0;
    assign wf_rpg_u = wf_rpg;
    reg [2:0] e_swp = 3'd0, e_swpg = 3'd0;
    assign e_swpg_u = e_swpg;
    reg [2:0] e_rwp_s2 = 3'd0, wf_wp_s2 = 3'd0;                 // CDC_EXTRA, as c_rwp_s2: e_rqd and wf_d
    wire e_have = (g2b((CDC_EXTRA != 0) ? e_rwp_s2 : e_rwp_s1) != e_rrp);
    wire wf_have = (g2b((CDC_EXTRA != 0) ? wf_wp_s2 : wf_wp_s1) != wf_rp);
    reg       e_whowf = 1'b0;
    wire [43:0] wf_h = wf_d[wf_rp[1:0]];
    wire [26:0] wf_hba = {wf_h[43:18], 1'b0};
    wire [15:0] wf_hdin = wf_h[17:2];
    wire [1:0]  wf_hdsn = wf_h[1:0];
    wire [15:0] wf_mask = ~({14'd0, ~wf_hdsn} << {wf_hba[3:1], 1'b0});

    // S15 echo: patterns (seed = the run's number, so data of an earlier run cannot pass)
    (* ASYNC_REG = "TRUE" *) reg [2:0] ecg_s = 3'b000;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ech_s = 2'b00;
    reg        ec_pend = 1'b0;
    reg [15:0] ec_to = 16'd0;
    reg [7:0]  ec_sd = 8'd0;
    wire       ec_to_hit = (ec_to == 16'hFFFF);
    assign ec_abort = (es == E_EC) && ec_to_hit;
    wire [2:0] ec_lane = ec_n[2:0] - 3'd2;                      // steps 2..9 and 10..17 both give lanes 0..7
    wire [15:0] ec_word = (ec_n < 5'd10) ? {8'hC0 + {5'd0, ec_lane}, ec_sd} : {8'hE0 + {5'd0, ec_lane}, 8'hD0 + {5'd0, ec_lane}};
    wire [1:0]  ec_be = (ec_n < 5'd10) ? 2'b11 : ec_lane[0] ? 2'b10 : 2'b01;
    wire [127:0] ec_pa, ec_pbg, ec_xb;                          // line A, B's background, B as it has to end up
    genvar ei;
    generate for (ei = 0; ei < 8; ei = ei + 1) begin : g_ecp
        assign ec_pa[16*ei +: 16]  = {ec_sd, 8'hA0 + ei[7:0]};
        assign ec_pbg[16*ei +: 16] = {ec_sd, 8'hB0 + ei[7:0]};
        assign ec_xb[16*ei +: 16]  = ei[0] ? {8'hE0 + ei[7:0], ec_sd} : {8'hC0 + ei[7:0], 8'hD0 + ei[7:0]};
    end endgenerate
    wire [22:0] ec_wline = bl_vram + 23'h003E00 + {22'd0, ec_n != 5'd0};

    always @(posedge ui_clk) begin
        ecg_s <= {ecg_s[1:0], ec_go};
        ech_s <= {ech_s[0], inval};
        if (ecg_s[2] ^ ecg_s[1]) begin ec_pend <= 1'b1; ec_sd <= ec_seed; ec_to <= 16'd0; ec_stat <= 32'd0; end
        e_rwp_s0 <= e_rwpg; e_rwp_s1 <= e_rwp_s0;
        wf_wp_s0 <= wf_wpg; wf_wp_s1 <= wf_wp_s0;
        e_rwp_s2 <= e_rwp_s1; wf_wp_s2 <= wf_wp_s1;
        if (e_en && e_rdy && !ui_rst) begin
            if (e_cmd == 3'b001) pr_erd <= pr_erd + 1'd1;
            else if (es == E_WR && e_whowf) pr_pop <= pr_pop + 1'd1;
            else if (es == E_WR) pr_pw <= pr_pw + 1'd1;
        end
        pw_rdy <= 1'b0;
        if (ui_rst) begin
            es <= E_IDLE; e_en <= 1'b0; ec_pend <= 1'b0;
        end else begin
            if (e_en && e_rdy) begin e_en <= 1'b0; if (ST) st_e_cmds <= st_e_cmds + 1'd1; end
            case (es)
            E_IDLE: begin
                if (wf_have) begin
                    e_addr <= {1'b0, wf_hba[26:4], 3'b000}; e_wdf_data <= {8{wf_hdin}}; e_wdf_mask <= wf_mask;
                    e_cmd <= 3'b000; e_en <= 1'b1; es <= E_WR; e_whowf <= 1'b1;
                    pr_waddr <= {5'd0, 1'b0, wf_hba[26:4], 3'b000}; pr_wmd <= {wf_mask, wf_hdin};
                end else if (e_have) begin
                    e_addr <= {1'b0, e_rqd[e_rrp[1:0]], 3'b000}; e_cmd <= 3'b001; e_en <= 1'b1; es <= E_RD;
                    e_rrp <= e_rrp + 1'd1;
                end else if (ec_pend && !ech_s[1]) begin        // the machine is not held: refuse
                    ec_pend <= 1'b0; ec_stat <= 32'h00000004; ec_done <= ~ec_done;
                end else if (ec_pend && !e_en && !c_have && !c_en && c_open == 3'd0) begin
                    es <= E_EC; ec_pend <= 1'b0; ec_n <= 5'd0; ec_ph <= 1'b0; ec_to <= 16'd0;
                end else if (ec_pend && ec_to_hit) begin
                    ec_pend <= 1'b0; ec_stat <= 32'h00FF0008; ec_done <= ~ec_done;
                end else if (ec_pend) begin
                    ec_to <= ec_to + 1'd1;
                end else if (pw_en && !pw_rdy) begin
                    e_wdf_mask <= 16'h0000; e_addr <= pw_addr; e_wdf_data <= pw_data;
                    e_cmd <= 3'b000; e_en <= 1'b1; es <= E_WR; e_whowf <= 1'b0;
                end
            end
            E_WR: if (e_en && e_rdy) begin
                es <= E_IDLE;
                if (e_whowf) begin wf_rp <= wf_rp + 1'd1; wf_rpg <= b2g(wf_rp + 1'd1); end
                else pw_rdy <= 1'b1;
            end
            E_RD: if (e_rd_valid) begin
                e_rs[e_swp[1:0]] <= c_rd_data;
                e_swp <= e_swp + 1'd1; e_swpg <= b2g(e_swp + 1'd1);
                es <= E_IDLE;
            end
            E_EC: if (ec_to_hit) begin
                ec_stat <= {8'd0, 3'd0, ec_n, 8'd0, ec_stat[7:4], 4'b1000}; ec_done <= ~ec_done; es <= E_IDLE; e_en <= 1'b0;
            end else if (!ec_ph) begin
                ec_to <= 16'd0;
                if (ec_n < 5'd18) begin
                    e_addr <= {1'b0, ec_wline, 3'b000};
                    e_wdf_data <= (ec_n == 5'd0) ? ec_pa : (ec_n == 5'd1) ? ec_pbg : {8{ec_word}};
                    e_wdf_mask <= (ec_n < 5'd2) ? 16'h0000 : ~({14'd0, ec_be} << {ec_lane, 1'b0});       // as the machine's writes (wf_mask)
                    e_cmd <= 3'b000; e_en <= 1'b1; ec_ph <= 1'b1;
                end else if (ec_n < 5'd20) begin
                    e_addr <= {1'b0, ec_line, 3'b000}; e_cmd <= 3'b001; e_en <= 1'b1; ec_ph <= 1'b1;
                end else if (ec_cgo) ec_ph <= 1'b1;
            end else begin
                ec_to <= ec_to + 1'd1;
                if (ec_n < 5'd18) begin
                    if (e_en && e_rdy) begin ec_n <= ec_n + 1'd1; ec_ph <= 1'b0; end
                end else if ((ec_n < 5'd20) ? e_rd_valid : c_rd_valid) begin
                    ec_res[{~ec_n[1], ec_n[0], 7'd0} +: 128] <= c_rd_data;          // e_ and c_ read data come on the same bus
                    ec_stat[{3'b001, ~ec_n[1], ec_n[0]}] <= (c_rd_data == (ec_n[0] ? ec_xb : ec_pa));
                    ec_ph <= 1'b0;
                    if (ec_n == 5'd21) begin es <= E_IDLE; ec_done <= ~ec_done; end
                    else ec_n <= ec_n + 1'd1;
                end
            end
            default: es <= E_IDLE;
            endcase
        end
    end
endmodule
