// S8: the register block the app sees at its core window (cw_*, cpu_clk, the bytes at 0x101A0000; the window the other cores answer), laid out like neo_regs.v of TRX64U-MultiCore v0.3.6 (Alex/Jondalar)
// the same protocol (ack = registered re | we, read data registered, page 6 forwarded to the host's pixel layer, IRQ cause W1C, PAD words low byte first) with the CPS-1's own contents. Written for this
// project; the register table is docs/regs.md (the ONE table), the C defines app/cps1_regs.h, the TOML A draft app/gateware.toml.
//   000-003 ID        "CPS1" (byte 0 'C')   004 CAPS 0xC0 (page 6 = the pixel layer, RGB565)   005 CAPS2 0x02 (BUILD is there)   006 CONTRACT 2   008-00B BUILD (USR_ACCESS)
//   010 IRQ_EN, 014 IRQ_CAUSE (W1C)  b7 page flip done, b6 video frame start, b5 a CPS-1 frame is complete, b4 the header replay finished
//   020-027 DDR_CAL   the host's DDR2 calibration
//   0A0 CTRL     RW   b0 machine reset hold (power-on 1), b1 halt (Freeze)
//   0A1 OPT      RW   b0 turbo (status[5]: 68000 at 12 MHz), b1 PCB type (dipsw[24]: OKI filter), b2 test switch (dip_test), b5:4 FX level (dip_fxlevel, PCM level 0..3; reset 3 = full); reset 0x30
//   0A2 PADCFG   RW   b0 swaps the host's two joystick ports
//   0A3 VMODE    RW   b0 1 = the idle raster at 60 Hz (501 x 263) and av_v60 = 1, 0 = 50 Hz (504 x 312); reset 1 (NTSC). Its own register, not bound by a setting (the large-core 60 Hz recipe)
//   0A4 STATUS   R    core defined (cps_top): b0 machine in reset, b1 held (Freeze), b2 running, b3 header replayed, b4 header replay busy, b5 PLL locked, b6 DDR2 bridge ready, b7 reserved
//   0A8 DIP_A, 0A9 DIP_B, 0AA DIP_C   RW   the three DIP switch banks (dipsw[7:0], [15:8], [23:16]), reset 0xFF each (all off); the app writes the MRA defaults of the game
//   0AC AUD_FM, 0AD AUD_PCM   RW   mixer gains, unsigned 4.4 fixed point (reset 0x10 = 1.0, 0x40 = 4.0)     0AE GFX_EN RW b3:0 layer enables (reset 0xF)
//   0C0 FB_LATEST R b7 valid, b1:0 the buffer of the newest complete frame    0C1 FRAME_SEQ R    0C2-0C3 FB_OVERRUNS R    0C4-0C7 FB_BASE RW (default 0x01D00000)    0C8-0CB FB_STRIDE RW (default 0x00100000)
//   0CC-0CD SEEN_COLS R, 0CE-0CF SEEN_LINES R
//   0D0-0D3 ROM_BASE, 0D4-0D7 SND_OFF, 0D8-0DB PCM_OFF, 0DC-0DF GFX_OFF, 0E0-0E3 VRAM_BASE   RW  DDR2 byte addresses (16 byte aligned) of the machine's memory regions (cps_mem), reset 0
//   0E4-0E5 X0, 0E6-0E7 Y0   RW  the frame writer's window position (reset 0 = the whole 384 x 224 picture)
//   0F0 DIAL     RW   b1:0 dial_x, b3:2 dial_y: the quadrature state of the spinner (Forgotten Worlds, Pumpkin); the app steps the Gray code; reset 0
//   0F4-0F5 PAD1, 0F6-0F7 PAD2  RW  the USB pad of player 1 / 2 as a 16 bit word in the machine's layout (b0 right, 1 left, 2 down, 3 up, 4-9 buttons 1-6, 10 Start, 11 Coin, 12 Service; 15:13 unused). The app writes the
//                     low byte first: it waits in a staging register and the write of the high byte takes the pair (cps_pad ORs it with the joystick and key sources)
//   100-127 PR       R    10 debug probes of 32 bit (cps_mem's `pr`, the snapshot of cps_probe)     130 PR_SNAP RW  write: take a snapshot; read: b0 = still being taken
//   240-243 ECHO     RW  S15 DDR2 echo test (docs/S15-echo.md). Write byte 240: start a run with this seed (machine held). Read: b0 done, b1 busy, b2 refused (not held), b3 timeout,
//                    b4/b5 e_ read of line A / B as expected, b6/b7 c_ read, b15:8 the seed, b23:16 the step of a timeout
//   250-28F ECHO_RES R   16 x 32 bit: line A by e_, line B by e_, line A by c_, line B by c_
//   2A0-2CB M68      R   11 probes of the 68000's bus (cps_m68probe), snapshot by PR_SNAP
//   150-18F ST_CNT   R    16 counters of 32 bit (cps_mem's statistics, st_cnt[32*i +: 32])
//   200-23F HDR      RW   the 64-byte .rom header (cps_hdr replays it into jtcps1_game after the reset is released); reset 0xFF
//   page 6 (0x6000-0x6FFF)   forwarded to the host's pixel layer (px_we, px_re, px_rdata)
//   everything else reads 0 and is acknowledged.
`timescale 1ns / 1ps
module cps_regs (
    input  wire         clk,                        // cpu_clk
    input  wire         we,
    input  wire         re,
    input  wire [16:0]  addr,
    input  wire [7:0]   wdata,
    output wire [7:0]   rdata,
    output wire         ack,
    output wire         irq,
    input  wire [31:0]  build,
    input  wire [63:0]  ddr_cal,
    output wire         px_we,
    output wire         px_re,
    input  wire [7:0]   px_rdata,
    input  wire         ev_vsync,
    input  wire         ev_flip,
    input  wire         ev_frame,
    input  wire         ev_hdr,
    output wire [7:0]   ctrl,
    output wire [7:0]   opt,
    output wire         pad_swap,
    output wire         vmode60,
    output wire [7:0]   dip_a,
    output wire [7:0]   dip_b,
    output wire [7:0]   dip_c,
    output wire [7:0]   aud_fm,
    output wire [7:0]   aud_pcm,
    output wire [3:0]   gfx_en,
    output wire [3:0]   dial,
    output wire [15:0]  pad1,
    output wire [15:0]  pad2,
    output wire [31:0]  fb_base,
    output wire [31:0]  fb_stride,
    output wire [31:0]  rom_base,
    output wire [31:0]  snd_off,
    output wire [31:0]  pcm_off,
    output wire [31:0]  gfx_off,
    output wire [31:0]  vram_base,
    output wire [9:0]   x0,
    output wire [9:0]   y0,
    input  wire [7:0]   status,
    input  wire [7:0]   fb_latest,
    input  wire [7:0]   fb_seq,
    input  wire [15:0]  fb_over,
    input  wire [15:0]  seen_cols,
    input  wire [15:0]  seen_lines,
    input  wire [511:0] st_cnt,
    input  wire [319:0] probe,                      // cps_probe's snapshot of cps_mem's probes
    input  wire         probe_busy,
    output wire         probe_snap,                 // a write of PR_SNAP
    input  wire [351:0] m68,                        // cps_probe's snapshot of cps_m68probe
    // the DDR2 echo test (cps_mem, ui_clk): a toggle out with a seed beside it, a toggle back when the results stand still
    output reg          echo_go = 1'b0,
    output reg  [7:0]   echo_seed = 8'd0,
    input  wire         echo_done,
    input  wire [31:0]  echo_stat,
    input  wire [511:0] echo_res,
    // the header window (cps_hdr)
    output wire         hdr_we,
    output wire [5:0]   hdr_waddr,
    output wire [7:0]   hdr_wdata,
    output wire [5:0]   hdr_raddr,
    input  wire [7:0]   hdr_rdata
);
    // >>> generated from app/gateware.toml (tools/gen_regs.py): do not edit
    localparam [11:0] R_IDENT_ID = 12'h000;
    localparam [11:0] R_IDENT_CAPS = 12'h004;
    localparam [11:0] R_IDENT_CAPS2 = 12'h005;
    localparam [11:0] R_IDENT_CONTRACT = 12'h006;
    localparam [11:0] R_IDENT_BUILD = 12'h008;
    localparam [11:0] R_CPS_IRQ_IRQ_EN = 12'h010;
    localparam [11:0] R_CPS_IRQ_IRQ_CAUSE = 12'h014;
    localparam [11:0] R_CPS_DDR_CAL_DDR_CAL0 = 12'h020;
    localparam [11:0] R_CPS_DDR_CAL_DDR_CAL1 = 12'h024;
    localparam [11:0] R_CPS_MACHINE_CTRL = 12'h0A0;
    localparam [11:0] R_CPS_MACHINE_OPT = 12'h0A1;
    localparam [11:0] R_CPS_MACHINE_PADCFG = 12'h0A2;
    localparam [11:0] R_CPS_MACHINE_VMODE = 12'h0A3;
    localparam [11:0] R_CPS_MACHINE_STATUS = 12'h0A4;
    localparam [11:0] R_CPS_MACHINE_DIP_A = 12'h0A8;
    localparam [11:0] R_CPS_MACHINE_DIP_B = 12'h0A9;
    localparam [11:0] R_CPS_MACHINE_DIP_C = 12'h0AA;
    localparam [11:0] R_CPS_MACHINE_AUD_FM = 12'h0AC;
    localparam [11:0] R_CPS_MACHINE_AUD_PCM = 12'h0AD;
    localparam [11:0] R_CPS_MACHINE_GFX_EN = 12'h0AE;
    localparam [11:0] R_CPS_VIDEO_FB_LATEST = 12'h0C0;
    localparam [11:0] R_CPS_VIDEO_FRAME_SEQ = 12'h0C1;
    localparam [11:0] R_CPS_VIDEO_FB_OVERRUNS = 12'h0C2;
    localparam [11:0] R_CPS_VIDEO_FB_BASE = 12'h0C4;
    localparam [11:0] R_CPS_VIDEO_FB_STRIDE = 12'h0C8;
    localparam [11:0] R_CPS_VIDEO_SEEN_COLS = 12'h0CC;
    localparam [11:0] R_CPS_VIDEO_SEEN_LINES = 12'h0CE;
    localparam [11:0] R_CPS_MEM_ROM_BASE = 12'h0D0;
    localparam [11:0] R_CPS_MEM_SND_OFF = 12'h0D4;
    localparam [11:0] R_CPS_MEM_PCM_OFF = 12'h0D8;
    localparam [11:0] R_CPS_MEM_GFX_OFF = 12'h0DC;
    localparam [11:0] R_CPS_MEM_VRAM_BASE = 12'h0E0;
    localparam [11:0] R_CPS_WIN_X0 = 12'h0E4;
    localparam [11:0] R_CPS_WIN_Y0 = 12'h0E6;
    localparam [11:0] R_CPS_DIAL_DIAL = 12'h0F0;
    localparam [11:0] R_CPS_PAD_PAD1 = 12'h0F4;
    localparam [11:0] R_CPS_PAD_PAD2 = 12'h0F6;
    localparam [11:0] R_CPS_PROBE_PR = 12'h100;
    localparam [11:0] R_CPS_PROBE_PR_SNAP = 12'h130;
    localparam [11:0] R_CPS_ECHO_ECHO = 12'h240;
    localparam [11:0] R_CPS_ECHO_ECHO_RES = 12'h250;
    localparam [11:0] R_CPS_M68_M68 = 12'h2A0;
    localparam [11:0] R_CPS_ST_ST_CNT = 12'h150;
    localparam [11:0] R_CPS_HDR_HDR = 12'h200;
    // <<< generated
    reg [7:0]  ctrl_r = 8'h01, opt_r = 8'h30, dipa_r = 8'hFF, dipb_r = 8'hFF, dipc_r = 8'hFF, fm_r = 8'h10, pcm_r = 8'h40;
    reg        swap_r = 1'b0, v60_r = 1'b1;
    reg [3:0]  gfx_r = 4'hF, dial_r = 4'd0;
    reg [15:0] pad1_r = 16'd0, pad2_r = 16'd0;
    reg [7:0]  pad1_lo = 8'd0, pad2_lo = 8'd0;
    reg [31:0] base_r = 32'h01D00000, stride_r = 32'h00100000, rom_r = 32'd0, snd_r = 32'd0, pcm_o_r = 32'd0, gfx_o_r = 32'd0, vram_r = 32'd0;
    reg [9:0]  x0_r = 10'd0, y0_r = 10'd0;
    reg [7:0]  irq_en = 8'd0, cause = 8'd0;
    reg [7:0]  q = 8'd0;
    reg        q_p6 = 1'b0, ack_r = 1'b0;
    wire       win  = addr[16];
    wire [3:0] page = addr[15:12];
    wire [11:0] off = addr[11:0];
    wire       pg0  = !win && page == 4'h0;
    wire [7:0] ev = {ev_flip, ev_vsync, ev_frame, ev_hdr, 4'b0000};

    assign px_we = we & ~win & (page == 4'h6);
    assign px_re = re & ~win & (page == 4'h6);
    assign ctrl = ctrl_r;       assign opt = opt_r;       assign pad_swap = swap_r;   assign vmode60 = v60_r;
    assign dip_a = dipa_r;      assign dip_b = dipb_r;    assign dip_c = dipc_r;
    assign aud_fm = fm_r;       assign aud_pcm = pcm_r;   assign gfx_en = gfx_r;      assign dial = dial_r;
    assign pad1 = pad1_r;       assign pad2 = pad2_r;
    assign fb_base = base_r;    assign fb_stride = stride_r;
    assign rom_base = rom_r;    assign snd_off = snd_r;   assign pcm_off = pcm_o_r;   assign gfx_off = gfx_o_r;   assign vram_base = vram_r;
    assign x0 = x0_r;           assign y0 = y0_r;
    assign ack = ack_r;
    assign irq = |(irq_en & cause);
    assign rdata = q_p6 ? px_rdata : q;
    assign probe_snap = we & pg0 & (off == R_CPS_PROBE_PR_SNAP);
    // the header window
    assign hdr_we    = we & pg0 & (off >= R_CPS_HDR_HDR && off < R_CPS_HDR_HDR + 12'd64);
    assign hdr_waddr = off[5:0];
    assign hdr_wdata = wdata;
    assign hdr_raddr = off[5:0];
    wire [31:0] id = 32'h31535043;                  // "CPS1", byte 0 first

    // echo test: a write of ECHO byte 0 starts a run; its results are copied here once, when the done toggle has come through
    (* ASYNC_REG = "TRUE" *) reg [2:0] ed_s = 3'b000;
    reg         ec_busy = 1'b0, ec_ok = 1'b0;
    reg [7:0]   ec_flags = 8'd0, ec_step = 8'd0;
    reg [511:0] ec_q = 512'd0;
    wire        ec_start = we && pg0 && off == R_CPS_ECHO_ECHO && !ec_busy;
    wire [31:0] ec_status = {8'd0, ec_step, echo_seed, ec_flags[7:2], ec_busy, ec_ok};
    always @(posedge clk) begin
        ed_s <= {ed_s[1:0], echo_done};
        if (ec_busy && (ed_s[2] ^ ed_s[1])) begin
            ec_busy <= 1'b0; ec_ok <= 1'b1; ec_q <= echo_res; ec_flags <= echo_stat[7:0]; ec_step <= echo_stat[23:16];
        end
        if (ec_start) begin echo_go <= ~echo_go; echo_seed <= wdata; ec_busy <= 1'b1; ec_ok <= 1'b0; ec_flags <= 8'd0; ec_step <= 8'd0; end
    end

    always @(posedge clk) begin
        cause <= cause | ev;
        ack_r <= 1'b0;
        if (re | we) ack_r <= 1'b1;
        q_p6 <= 1'b0;
        if (re && !win && page == 4'h6) q_p6 <= 1'b1;

        if (we && pg0) begin
            case (off)
                R_CPS_IRQ_IRQ_EN: irq_en <= wdata;
                R_CPS_IRQ_IRQ_CAUSE: cause <= (cause & ~wdata) | ev;
                R_CPS_MACHINE_CTRL: ctrl_r <= wdata;
                R_CPS_MACHINE_OPT: opt_r <= wdata;
                R_CPS_MACHINE_PADCFG: swap_r <= wdata[0];
                R_CPS_MACHINE_VMODE: v60_r <= wdata[0];
                R_CPS_MACHINE_DIP_A: dipa_r <= wdata;
                R_CPS_MACHINE_DIP_B: dipb_r <= wdata;
                R_CPS_MACHINE_DIP_C: dipc_r <= wdata;
                R_CPS_MACHINE_AUD_FM: fm_r <= wdata;
                R_CPS_MACHINE_AUD_PCM: pcm_r <= wdata;
                R_CPS_MACHINE_GFX_EN: gfx_r <= wdata[3:0];
                R_CPS_DIAL_DIAL: dial_r <= wdata[3:0];
                R_CPS_PAD_PAD1: pad1_lo <= wdata;
                R_CPS_PAD_PAD1 + 12'd1: pad1_r <= {wdata, pad1_lo};
                R_CPS_PAD_PAD2: pad2_lo <= wdata;
                R_CPS_PAD_PAD2 + 12'd1: pad2_r <= {wdata, pad2_lo};
                R_CPS_VIDEO_FB_BASE: base_r[7:0] <= wdata;   R_CPS_VIDEO_FB_BASE + 12'd1: base_r[15:8] <= wdata;   R_CPS_VIDEO_FB_BASE + 12'd2: base_r[23:16] <= wdata;   R_CPS_VIDEO_FB_BASE + 12'd3: base_r[31:24] <= wdata;
                R_CPS_VIDEO_FB_STRIDE: stride_r[7:0] <= wdata;   R_CPS_VIDEO_FB_STRIDE + 12'd1: stride_r[15:8] <= wdata;   R_CPS_VIDEO_FB_STRIDE + 12'd2: stride_r[23:16] <= wdata;   R_CPS_VIDEO_FB_STRIDE + 12'd3: stride_r[31:24] <= wdata;
                R_CPS_MEM_ROM_BASE: rom_r[7:0] <= wdata;   R_CPS_MEM_ROM_BASE + 12'd1: rom_r[15:8] <= wdata;   R_CPS_MEM_ROM_BASE + 12'd2: rom_r[23:16] <= wdata;   R_CPS_MEM_ROM_BASE + 12'd3: rom_r[31:24] <= wdata;
                R_CPS_MEM_SND_OFF: snd_r[7:0] <= wdata;   R_CPS_MEM_SND_OFF + 12'd1: snd_r[15:8] <= wdata;   R_CPS_MEM_SND_OFF + 12'd2: snd_r[23:16] <= wdata;   R_CPS_MEM_SND_OFF + 12'd3: snd_r[31:24] <= wdata;
                R_CPS_MEM_PCM_OFF: pcm_o_r[7:0] <= wdata;   R_CPS_MEM_PCM_OFF + 12'd1: pcm_o_r[15:8] <= wdata;   R_CPS_MEM_PCM_OFF + 12'd2: pcm_o_r[23:16] <= wdata;   R_CPS_MEM_PCM_OFF + 12'd3: pcm_o_r[31:24] <= wdata;
                R_CPS_MEM_GFX_OFF: gfx_o_r[7:0] <= wdata;   R_CPS_MEM_GFX_OFF + 12'd1: gfx_o_r[15:8] <= wdata;   R_CPS_MEM_GFX_OFF + 12'd2: gfx_o_r[23:16] <= wdata;   R_CPS_MEM_GFX_OFF + 12'd3: gfx_o_r[31:24] <= wdata;
                R_CPS_MEM_VRAM_BASE: vram_r[7:0] <= wdata;   R_CPS_MEM_VRAM_BASE + 12'd1: vram_r[15:8] <= wdata;   R_CPS_MEM_VRAM_BASE + 12'd2: vram_r[23:16] <= wdata;   R_CPS_MEM_VRAM_BASE + 12'd3: vram_r[31:24] <= wdata;
                R_CPS_WIN_X0: x0_r[7:0] <= wdata;
                R_CPS_WIN_X0 + 12'd1: x0_r[9:8] <= wdata[1:0];
                R_CPS_WIN_Y0: y0_r[7:0] <= wdata;
                R_CPS_WIN_Y0 + 12'd1: y0_r[9:8] <= wdata[1:0];
                default: ;
            endcase
        end

        q <= 8'h00;
        if (pg0) begin
            case (off)
                R_IDENT_ID: q <= id[7:0];
                R_IDENT_ID + 12'd1: q <= id[15:8];
                R_IDENT_ID + 12'd2: q <= id[23:16];
                R_IDENT_ID + 12'd3: q <= id[31:24];
                R_IDENT_CAPS: q <= 8'hC0;
                R_IDENT_CAPS2: q <= 8'h02;
                R_IDENT_CONTRACT: q <= 8'h02;
                R_IDENT_BUILD: q <= build[7:0];
                R_IDENT_BUILD + 12'd1: q <= build[15:8];
                R_IDENT_BUILD + 12'd2: q <= build[23:16];
                R_IDENT_BUILD + 12'd3: q <= build[31:24];
                R_CPS_IRQ_IRQ_EN: q <= irq_en;
                R_CPS_IRQ_IRQ_CAUSE: q <= cause;
                R_CPS_DDR_CAL_DDR_CAL0: q <= ddr_cal[7:0];
                R_CPS_DDR_CAL_DDR_CAL0 + 12'd1: q <= ddr_cal[15:8];
                R_CPS_DDR_CAL_DDR_CAL0 + 12'd2: q <= ddr_cal[23:16];
                R_CPS_DDR_CAL_DDR_CAL0 + 12'd3: q <= ddr_cal[31:24];
                R_CPS_DDR_CAL_DDR_CAL1: q <= ddr_cal[39:32];
                R_CPS_DDR_CAL_DDR_CAL1 + 12'd1: q <= ddr_cal[47:40];
                R_CPS_DDR_CAL_DDR_CAL1 + 12'd2: q <= ddr_cal[55:48];
                R_CPS_DDR_CAL_DDR_CAL1 + 12'd3: q <= ddr_cal[63:56];
                R_CPS_MACHINE_CTRL: q <= ctrl_r;
                R_CPS_MACHINE_OPT: q <= opt_r;
                R_CPS_MACHINE_PADCFG: q <= {7'd0, swap_r};
                R_CPS_MACHINE_VMODE: q <= {7'd0, v60_r};
                R_CPS_MACHINE_STATUS: q <= status;
                R_CPS_MACHINE_DIP_A: q <= dipa_r;
                R_CPS_MACHINE_DIP_B: q <= dipb_r;
                R_CPS_MACHINE_DIP_C: q <= dipc_r;
                R_CPS_MACHINE_AUD_FM: q <= fm_r;
                R_CPS_MACHINE_AUD_PCM: q <= pcm_r;
                R_CPS_MACHINE_GFX_EN: q <= {4'd0, gfx_r};
                R_CPS_DIAL_DIAL: q <= {4'd0, dial_r};
                R_CPS_PAD_PAD1: q <= pad1_r[7:0];
                R_CPS_PAD_PAD1 + 12'd1: q <= pad1_r[15:8];
                R_CPS_PAD_PAD2: q <= pad2_r[7:0];
                R_CPS_PAD_PAD2 + 12'd1: q <= pad2_r[15:8];
                R_CPS_VIDEO_FB_LATEST: q <= fb_latest;
                R_CPS_VIDEO_FRAME_SEQ: q <= fb_seq;
                R_CPS_VIDEO_FB_OVERRUNS: q <= fb_over[7:0];
                R_CPS_VIDEO_FB_OVERRUNS + 12'd1: q <= fb_over[15:8];
                R_CPS_VIDEO_FB_BASE: q <= base_r[7:0];   R_CPS_VIDEO_FB_BASE + 12'd1: q <= base_r[15:8];   R_CPS_VIDEO_FB_BASE + 12'd2: q <= base_r[23:16];   R_CPS_VIDEO_FB_BASE + 12'd3: q <= base_r[31:24];
                R_CPS_VIDEO_FB_STRIDE: q <= stride_r[7:0];   R_CPS_VIDEO_FB_STRIDE + 12'd1: q <= stride_r[15:8];   R_CPS_VIDEO_FB_STRIDE + 12'd2: q <= stride_r[23:16];   R_CPS_VIDEO_FB_STRIDE + 12'd3: q <= stride_r[31:24];
                R_CPS_VIDEO_SEEN_COLS: q <= seen_cols[7:0];   R_CPS_VIDEO_SEEN_COLS + 12'd1: q <= seen_cols[15:8];
                R_CPS_VIDEO_SEEN_LINES: q <= seen_lines[7:0]; R_CPS_VIDEO_SEEN_LINES + 12'd1: q <= seen_lines[15:8];
                R_CPS_MEM_ROM_BASE: q <= rom_r[7:0];   R_CPS_MEM_ROM_BASE + 12'd1: q <= rom_r[15:8];   R_CPS_MEM_ROM_BASE + 12'd2: q <= rom_r[23:16];   R_CPS_MEM_ROM_BASE + 12'd3: q <= rom_r[31:24];
                R_CPS_MEM_SND_OFF: q <= snd_r[7:0];   R_CPS_MEM_SND_OFF + 12'd1: q <= snd_r[15:8];   R_CPS_MEM_SND_OFF + 12'd2: q <= snd_r[23:16];   R_CPS_MEM_SND_OFF + 12'd3: q <= snd_r[31:24];
                R_CPS_MEM_PCM_OFF: q <= pcm_o_r[7:0];   R_CPS_MEM_PCM_OFF + 12'd1: q <= pcm_o_r[15:8];   R_CPS_MEM_PCM_OFF + 12'd2: q <= pcm_o_r[23:16];   R_CPS_MEM_PCM_OFF + 12'd3: q <= pcm_o_r[31:24];
                R_CPS_MEM_GFX_OFF: q <= gfx_o_r[7:0];   R_CPS_MEM_GFX_OFF + 12'd1: q <= gfx_o_r[15:8];   R_CPS_MEM_GFX_OFF + 12'd2: q <= gfx_o_r[23:16];   R_CPS_MEM_GFX_OFF + 12'd3: q <= gfx_o_r[31:24];
                R_CPS_MEM_VRAM_BASE: q <= vram_r[7:0];   R_CPS_MEM_VRAM_BASE + 12'd1: q <= vram_r[15:8];   R_CPS_MEM_VRAM_BASE + 12'd2: q <= vram_r[23:16];   R_CPS_MEM_VRAM_BASE + 12'd3: q <= vram_r[31:24];
                R_CPS_WIN_X0: q <= x0_r[7:0];   R_CPS_WIN_X0 + 12'd1: q <= {6'd0, x0_r[9:8]};
                R_CPS_WIN_Y0: q <= y0_r[7:0];   R_CPS_WIN_Y0 + 12'd1: q <= {6'd0, y0_r[9:8]};
                R_CPS_PROBE_PR_SNAP: q <= {7'd0, probe_busy};
                R_CPS_ECHO_ECHO: q <= ec_status[7:0];   R_CPS_ECHO_ECHO + 12'd1: q <= ec_status[15:8];   R_CPS_ECHO_ECHO + 12'd2: q <= ec_status[23:16];   R_CPS_ECHO_ECHO + 12'd3: q <= ec_status[31:24];
                default: if (off >= R_CPS_PROBE_PR && off < R_CPS_PROBE_PR + 12'd40) q <= probe[{off[5:0], 3'b000} +: 8];
                         else if (off >= R_CPS_ECHO_ECHO_RES && off < R_CPS_ECHO_ECHO_RES + 12'd64) q <= ec_q[{off[5:0] - R_CPS_ECHO_ECHO_RES[5:0], 3'b000} +: 8];
                         else if (off >= R_CPS_M68_M68 && off < R_CPS_M68_M68 + 12'd44) q <= m68[{off[5:0] - R_CPS_M68_M68[5:0], 3'b000} +: 8];
                         else if (off >= R_CPS_ST_ST_CNT && off < R_CPS_ST_ST_CNT + 12'd64) q <= st_cnt[8 * (off - R_CPS_ST_ST_CNT) +: 8];
                         else if (off >= R_CPS_HDR_HDR && off < R_CPS_HDR_HDR + 12'd64) q <= hdr_rdata;
            endcase
        end
    end
endmodule
