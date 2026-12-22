// S8 bench: cps_regs + cps_hdr + cps_cfgsync. Every register written and read back (8 / 16 / 32 bit, reset values), PAD1 / PAD2 write order (low byte latched, the high byte commits the pair), IRQ cause
// (set, W1C, an event racing the clear survives), page 6 forwarding, unmapped reads, the 64-byte header window, and the header replay against the real consumers of jtcps1_game: jtcps1_romcfg + jtcps1_header (the
// synth/ file) + the CPS-B configuration shift chain of jtcps1_mmr.v:236-240 (copied here as a model, line by line): bytes 16..39 end up in the chain in order, pang3 / joymode decode, the pulses are >= 4 clk48
// apart, the machine stays in reset until the replay is finished. Negative control: the same chain fed with 1-clock-spaced pulses merges bytes and ends up wrong (the trap of S0 analysis d).
`timescale 1ns / 1ps
module tb_cps_regs;
    reg cpu_clk = 0, clk48 = 0;
    always #5 cpu_clk = ~cpu_clk;
    always #10.4167 clk48 = ~clk48;
    // ---------------------------------------------------------------- cps_regs
    reg we = 0, re = 0; reg [16:0] addr = 0; reg [7:0] wdata = 0;
    wire [7:0] rdata; wire ack, irq;
    reg [31:0] build = 32'hA1B2C3D4; reg [63:0] ddr_cal = 64'h1122334455667788;
    wire px_we, px_re; reg [7:0] px_rdata = 8'h5A;
    reg ev_vsync = 0, ev_flip = 0, ev_frame = 0, ev_hdr = 0;
    wire [7:0] ctrl, opt, dip_a, dip_b, dip_c, aud_fm, aud_pcm; wire pad_swap, vmode60; wire [3:0] gfx_en, dial;
    wire [15:0] pad1, pad2; wire [31:0] fb_base, fb_stride, rom_base, snd_off, pcm_off, gfx_off, vram_base; wire [9:0] x0, y0;
    reg [7:0] status = 8'h35, fb_latest = 8'h82, fb_seq = 8'h17; reg [15:0] fb_over = 16'h0102, seen_cols = 16'd384, seen_lines = 16'd224;
    reg [511:0] st_cnt; integer ci;
    wire hdr_we; wire [5:0] hdr_waddr, hdr_raddr; wire [7:0] hdr_wdata, hdr_rdata;
    cps_regs dut (.clk(cpu_clk), .we(we), .re(re), .addr(addr), .wdata(wdata), .rdata(rdata), .ack(ack), .irq(irq), .build(build), .ddr_cal(ddr_cal),
        .px_we(px_we), .px_re(px_re), .px_rdata(px_rdata), .ev_vsync(ev_vsync), .ev_flip(ev_flip), .ev_frame(ev_frame), .ev_hdr(ev_hdr),
        .ctrl(ctrl), .opt(opt), .pad_swap(pad_swap), .vmode60(vmode60), .dip_a(dip_a), .dip_b(dip_b), .dip_c(dip_c), .aud_fm(aud_fm), .aud_pcm(aud_pcm), .gfx_en(gfx_en), .dial(dial),
        .pad1(pad1), .pad2(pad2), .fb_base(fb_base), .fb_stride(fb_stride), .rom_base(rom_base), .snd_off(snd_off), .pcm_off(pcm_off), .gfx_off(gfx_off), .vram_base(vram_base),
        .x0(x0), .y0(y0), .status(status), .fb_latest(fb_latest), .fb_seq(fb_seq), .fb_over(fb_over), .seen_cols(seen_cols), .seen_lines(seen_lines), .st_cnt(st_cnt), .probe(probe), .probe_busy(probe_busy), .probe_snap(probe_snap), .m68(352'd0), .echo_go(), .echo_seed(), .echo_done(1'b0), .echo_stat(32'd0), .echo_res(512'd0),
        .hdr_we(hdr_we), .hdr_waddr(hdr_waddr), .hdr_wdata(hdr_wdata), .hdr_raddr(hdr_raddr), .hdr_rdata(hdr_rdata));
    // ---------------------------------------------------------------- S14: cps_probe behind the registers, words from a faster unrelated clock
    reg pclk = 0; always #6.6667 pclk = ~pclk;
    reg [31:0] pcnt = 32'd5; reg prun = 0; reg [287:0] pstat = 288'd0;
    always @(posedge pclk) if (prun) pcnt <= pcnt + 32'h01010101;
    wire [319:0] probe; wire probe_busy, probe_snap;
    cps_probe #(.N(10)) probes (.clk(cpu_clk), .snap(probe_snap), .d({pstat, pcnt}), .q(probe), .busy(probe_busy));
    // ---------------------------------------------------------------- cps_hdr and the consumers
    reg rst_req = 1;
    wire rst_game, busy, done, done_tgl, ioctl_wr, header; wire [5:0] ioctl_addr; wire [7:0] ioctl_dout;
    cps_hdr hdr (.clk(clk48), .rst_req(rst_req), .rst_game(rst_game), .cpu_clk(cpu_clk), .we(hdr_we), .waddr(hdr_waddr), .wdata(hdr_wdata), .raddr(hdr_raddr), .rdata(hdr_rdata),
        .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout), .ioctl_wr(ioctl_wr), .header(header), .busy(busy), .done(done), .done_tgl(done_tgl));
    wire [7:0] cfg_data; wire cfg_we, kabuki_we, key_we;
    jtcps1_romcfg romcfg (.clk(clk48), .header(header), .prog_we(ioctl_wr), .prog_addr(ioctl_addr), .prog_data(ioctl_dout), .cfg_data(cfg_data), .cfg_we(cfg_we), .kabuki_we(kabuki_we), .key_we(key_we));
    wire [1:0] joymode; wire pang3;
    jtcps1_header u_header (.clk(clk48), .header(header), .prog_we(ioctl_wr), .joymode(joymode), .pang3(pang3), .prog_addr(ioctl_addr), .prog_data(ioctl_dout));
    // jtcps1_mmr.v:236-240, REGSIZE = 24
    reg [191:0] regs = 192'd0; reg last_cfg_we = 0;
    always @(posedge clk48) begin
        last_cfg_we <= cfg_we;
        if (cfg_we && !last_cfg_we) regs <= {cfg_data, regs[191:8]};
    end
    // the bad consumer: pulses every clock (the trap)
    reg [7:0] bad_data = 0; reg bad_we = 0; reg [5:0] bad_addr = 0; reg bad_header = 0;
    wire [7:0] b_cfg_data; wire b_cfg_we, b_kab, b_key;
    jtcps1_romcfg romcfg_bad (.clk(clk48), .header(bad_header), .prog_we(bad_we), .prog_addr(bad_addr), .prog_data(bad_data), .cfg_data(b_cfg_data), .cfg_we(b_cfg_we), .kabuki_we(b_kab), .key_we(b_key));
    reg [191:0] regs_bad = 192'd0; reg b_last = 0;
    always @(posedge clk48) begin
        b_last <= b_cfg_we;
        if (b_cfg_we && !b_last) regs_bad <= {b_cfg_data, regs_bad[191:8]};
    end
    // pulse spacing monitor
    integer last_wr = -1000, cyc48 = 0, min_gap = 1000, nwr = 0, wr_unstable = 0, rst_low_during = 0;
    reg [5:0] a_q; reg [7:0] d_q;
    always @(posedge clk48) begin
        cyc48 = cyc48 + 1;
        if (ioctl_wr) begin
            if (last_wr > 0 && cyc48 - last_wr < min_gap) min_gap = cyc48 - last_wr;
            last_wr = cyc48; nwr = nwr + 1;
            if (!header) wr_unstable = wr_unstable + 1;
            if (busy && !rst_game) rst_low_during = rst_low_during + 1;
        end
        if (busy && !rst_game) rst_low_during = rst_low_during + 1;
    end
    // ---------------------------------------------------------------- helpers
    integer errs = 0, nchk = 0;
    task fail(input [8*64:1] msg); begin errs = errs + 1; $display("FAIL: %0s", msg); end endtask
    task wr(input [16:0] a, input [7:0] d);
        begin @(negedge cpu_clk); addr = a; wdata = d; we = 1; @(negedge cpu_clk); we = 0; end
    endtask
    reg [7:0] got; reg got_ack;
    task rd(input [16:0] a);
        begin @(negedge cpu_clk); addr = a; re = 1; @(negedge cpu_clk); re = 0; got = rdata; got_ack = ack; end
    endtask
    task rd_exp(input [16:0] a, input [7:0] e, input [8*40:1] nm);
        begin rd(a); nchk = nchk + 1; if (got !== e || !got_ack) begin errs = errs + 1; $display("FAIL: read %0s @%h = %h (ack %b), expected %h", nm, a, got, got_ack, e); end end
    endtask
    task wr32(input [16:0] a, input [31:0] v); begin wr(a, v[7:0]); wr(a + 1, v[15:8]); wr(a + 2, v[23:16]); wr(a + 3, v[31:24]); end endtask
    task rd32_exp(input [16:0] a, input [31:0] e, input [8*40:1] nm);
        begin rd_exp(a, e[7:0], nm); rd_exp(a + 1, e[15:8], nm); rd_exp(a + 2, e[23:16], nm); rd_exp(a + 3, e[31:24], nm); end
    endtask
    task is(input cond, input [8*64:1] msg); begin nchk = nchk + 1; if (!cond) fail(msg); end endtask
    integer i, j;
    reg [7:0] hbytes [0:63];
    reg [191:0] exp_regs;
    // the header's replay once: write a pattern into the window while the reset is held, release, wait for done
    task replay(input [7:0] seed);
        begin
            rst_req = 1; repeat (4) @(posedge clk48);
            for (j = 0; j < 64; j = j + 1) begin hbytes[j] = seed + j * 7 + (j * j); wr(17'h200 + j, hbytes[j]); end
            exp_regs = 192'd0; for (j = 16; j < 40; j = j + 1) exp_regs[8 * (j - 16) +: 8] = hbytes[j];
            nwr = 0; min_gap = 1000; wr_unstable = 0; rst_low_during = 0;
            @(negedge clk48); rst_req = 0;
            repeat (3) @(posedge clk48);
            is(rst_game === 1'b1, "machine still in reset right after the release request");
            wait (done); repeat (3) @(posedge clk48); #1;
        end
    endtask
    integer t_rel, t_done;
    initial begin
        for (ci = 0; ci < 16; ci = ci + 1) st_cnt[32 * ci +: 32] = 32'hC0DE0000 + ci * 32'h111;
        repeat (4) @(posedge cpu_clk);
        // ------------------------------------------------ identity and reset values
        rd_exp(17'h000, 8'h43, "ID0 C"); rd_exp(17'h001, 8'h50, "ID1 P"); rd_exp(17'h002, 8'h53, "ID2 S"); rd_exp(17'h003, 8'h31, "ID3 1");
        rd_exp(17'h004, 8'hC0, "CAPS"); rd_exp(17'h005, 8'h02, "CAPS2"); rd_exp(17'h006, 8'h02, "CONTRACT");
        rd32_exp(17'h008, 32'hA1B2C3D4, "BUILD");
        rd_exp(17'h0A0, 8'h01, "CTRL reset hold"); rd_exp(17'h0A1, 8'h30, "OPT reset"); rd_exp(17'h0A2, 8'h00, "PADCFG"); rd_exp(17'h0A3, 8'h01, "VMODE reset 1 (NTSC)");
        is(vmode60 === 1'b1 && ctrl === 8'h01 && opt === 8'h30, "reset values on the outputs");
        rd_exp(17'h0A8, 8'hFF, "DIP_A"); rd_exp(17'h0A9, 8'hFF, "DIP_B"); rd_exp(17'h0AA, 8'hFF, "DIP_C");
        rd_exp(17'h0AC, 8'h10, "AUD_FM"); rd_exp(17'h0AD, 8'h40, "AUD_PCM"); rd_exp(17'h0AE, 8'h0F, "GFX_EN");
        rd32_exp(17'h0C4, 32'h01D00000, "FB_BASE reset"); rd32_exp(17'h0C8, 32'h00100000, "FB_STRIDE reset");
        rd32_exp(17'h0D0, 0, "ROM_BASE reset"); rd32_exp(17'h0E0, 0, "VRAM_BASE reset");
        rd_exp(17'h0E4, 0, "X0"); rd_exp(17'h0E6, 0, "Y0"); rd_exp(17'h0F0, 0, "DIAL");
        rd_exp(17'h0F4, 0, "PAD1 lo"); rd_exp(17'h0F5, 0, "PAD1 hi"); rd_exp(17'h0F6, 0, "PAD2 lo"); rd_exp(17'h0F7, 0, "PAD2 hi");
        rd_exp(17'h200, 8'hFF, "HDR[0] reset 0xFF"); rd_exp(17'h23F, 8'hFF, "HDR[63] reset 0xFF");
        // ------------------------------------------------ read-only inputs
        rd_exp(17'h0A4, 8'h35, "STATUS"); rd_exp(17'h0C0, 8'h82, "FB_LATEST"); rd_exp(17'h0C1, 8'h17, "FRAME_SEQ"); rd_exp(17'h0C2, 8'h02, "FB_OVERRUNS lo"); rd_exp(17'h0C3, 8'h01, "FB_OVERRUNS hi");
        rd_exp(17'h0CC, 8'h80, "SEEN_COLS lo"); rd_exp(17'h0CD, 8'h01, "SEEN_COLS hi"); rd_exp(17'h0CE, 8'hE0, "SEEN_LINES lo"); rd_exp(17'h0CF, 8'h00, "SEEN_LINES hi");
        rd32_exp(17'h020, 32'h55667788, "DDR_CAL0"); rd32_exp(17'h024, 32'h11223344, "DDR_CAL1");
        for (ci = 0; ci < 16; ci = ci + 1) rd32_exp(17'h150 + 4 * ci, 32'hC0DE0000 + ci * 32'h111, "ST_CNT");
        rd_exp(17'h190, 0, "past ST_CNT reads 0");
        // ------------------------------------------------ S14 probes: nothing until a snapshot, then all words, held afterwards
        for (ci = 0; ci < 9; ci = ci + 1) pstat[32 * ci +: 32] = 32'hBEEF0000 + ci;
        rd32_exp(17'h100, 0, "PR[0] before a snapshot");
        wr(17'h130, 8'h00); repeat (12) @(posedge cpu_clk); rd_exp(17'h130, 8'h00, "PR_SNAP done");
        rd32_exp(17'h100, 32'd5, "PR[0]");
        for (ci = 0; ci < 9; ci = ci + 1) rd32_exp(17'h104 + 4 * ci, 32'hBEEF0000 + ci, "PR[i]");
        rd_exp(17'h128, 0, "past PR reads 0");
        prun = 1; repeat (20) @(posedge pclk); rd32_exp(17'h100, 32'd5, "PR[0] held without a new snapshot"); prun = 0;
        wr(17'h130, 8'h01); repeat (12) @(posedge cpu_clk); rd32_exp(17'h100, pcnt, "PR[0] new snapshot");
        // ------------------------------------------------ read / write registers
        wr(17'h0A0, 8'h02); rd_exp(17'h0A0, 8'h02, "CTRL"); is(ctrl === 8'h02, "ctrl output"); wr(17'h0A0, 8'h00); is(ctrl === 8'h00, "reset hold released");
        wr(17'h0A1, 8'h15); rd_exp(17'h0A1, 8'h15, "OPT"); is(opt === 8'h15, "opt output");
        wr(17'h0A2, 8'h01); rd_exp(17'h0A2, 8'h01, "PADCFG"); is(pad_swap === 1'b1, "pad_swap");
        wr(17'h0A3, 8'h00); rd_exp(17'h0A3, 8'h00, "VMODE 50 Hz"); is(vmode60 === 1'b0, "vmode60 low"); wr(17'h0A3, 8'hFE); is(vmode60 === 1'b0, "only bit 0 counts"); wr(17'h0A3, 8'h01); is(vmode60 === 1'b1, "vmode60 high");
        wr(17'h0A8, 8'h9F); wr(17'h0A9, 8'hFC); wr(17'h0AA, 8'h5A);
        rd_exp(17'h0A8, 8'h9F, "DIP_A"); rd_exp(17'h0A9, 8'hFC, "DIP_B"); rd_exp(17'h0AA, 8'h5A, "DIP_C");
        is(dip_a === 8'h9F && dip_b === 8'hFC && dip_c === 8'h5A, "dip outputs");
        wr(17'h0AC, 8'h23); wr(17'h0AD, 8'h7F); wr(17'h0AE, 8'hF5); rd_exp(17'h0AC, 8'h23, "AUD_FM"); rd_exp(17'h0AD, 8'h7F, "AUD_PCM"); rd_exp(17'h0AE, 8'h05, "GFX_EN 4 bits");
        is(aud_fm === 8'h23 && aud_pcm === 8'h7F && gfx_en === 4'h5, "audio / gfx outputs");
        wr(17'h0F0, 8'hFA); rd_exp(17'h0F0, 8'h0A, "DIAL 4 bits"); is(dial === 4'hA, "dial");
        wr32(17'h0C4, 32'h12345678); rd32_exp(17'h0C4, 32'h12345678, "FB_BASE"); is(fb_base === 32'h12345678, "fb_base");
        wr32(17'h0C8, 32'h00200000); rd32_exp(17'h0C8, 32'h00200000, "FB_STRIDE"); is(fb_stride === 32'h00200000, "fb_stride");
        wr32(17'h0D0, 32'h01000010); wr32(17'h0D4, 32'h01700020); wr32(17'h0D8, 32'h01800030); wr32(17'h0DC, 32'h01900040); wr32(17'h0E0, 32'h00E00050);
        rd32_exp(17'h0D0, 32'h01000010, "ROM_BASE"); rd32_exp(17'h0D4, 32'h01700020, "SND_OFF"); rd32_exp(17'h0D8, 32'h01800030, "PCM_OFF"); rd32_exp(17'h0DC, 32'h01900040, "GFX_OFF"); rd32_exp(17'h0E0, 32'h00E00050, "VRAM_BASE");
        is(rom_base === 32'h01000010 && snd_off === 32'h01700020 && pcm_off === 32'h01800030 && gfx_off === 32'h01900040 && vram_base === 32'h00E00050, "region outputs");
        wr(17'h0E4, 8'h34); wr(17'h0E5, 8'hFF); wr(17'h0E6, 8'h56); wr(17'h0E7, 8'h02);
        rd_exp(17'h0E4, 8'h34, "X0 lo"); rd_exp(17'h0E5, 8'h03, "X0 hi 2 bits"); rd_exp(17'h0E6, 8'h56, "Y0 lo"); rd_exp(17'h0E7, 8'h02, "Y0 hi");
        is(x0 === 10'h334 && y0 === 10'h256, "x0 / y0 10 bits");
        // a write to a read-only register does nothing
        wr(17'h0A4, 8'h00); rd_exp(17'h0A4, 8'h35, "STATUS read-only"); wr(17'h0C0, 8'h00); rd_exp(17'h0C0, 8'h82, "FB_LATEST read-only"); wr(17'h000, 8'h00); rd_exp(17'h000, 8'h43, "ID read-only");
        // ------------------------------------------------ PAD write order
        wr(17'h0F4, 8'hCD);                                        // low byte only: staged, not committed
        is(pad1 === 16'h0000, "PAD1 low byte alone does not commit"); rd_exp(17'h0F4, 8'h00, "PAD1 lo still old");
        wr(17'h0F5, 8'h1B);                                        // high byte commits {hi, staged lo}
        is(pad1 === 16'h1BCD, "PAD1 high byte commits the pair"); rd_exp(17'h0F4, 8'hCD, "PAD1 lo"); rd_exp(17'h0F5, 8'h1B, "PAD1 hi");
        wr(17'h0F5, 8'h02);                                        // high byte again: staged low is reused
        is(pad1 === 16'h02CD, "PAD1 high byte alone reuses the staged low byte");
        wr(17'h0F4, 8'h10); is(pad1 === 16'h02CD, "a new low byte does not move the committed word");
        wr(17'h0F6, 8'h01); wr(17'h0F7, 8'h10); is(pad2 === 16'h1001 && pad1 === 16'h02CD, "PAD2 independent of PAD1");
        wr(17'h0F4, 8'h00); wr(17'h0F5, 8'h00); wr(17'h0F6, 8'h00); wr(17'h0F7, 8'h00); is(pad1 === 16'h0 && pad2 === 16'h0, "pads cleared");
        // order negative control: committing the pair in the wrong order is NOT what the register does (high first, then low: the word is stale)
        wr(17'h0F5, 8'hAA); wr(17'h0F4, 8'h55);
        is(pad1 !== 16'hAA55, "negative control: high-then-low does not commit {AA,55} (the low byte commits nothing)"); wr(17'h0F5, 8'hAA); is(pad1 === 16'hAA55, "... until the high byte is written again");
        wr(17'h0F4, 8'h00); wr(17'h0F5, 8'h00);
        // ------------------------------------------------ IRQ
        wr(17'h010, 8'hF0); is(irq === 1'b0, "no cause, no irq");
        @(negedge cpu_clk); ev_frame = 1; @(negedge cpu_clk); ev_frame = 0; #1;
        rd_exp(17'h014, 8'h20, "cause b5 frame"); is(irq === 1'b1, "irq raised");
        @(negedge cpu_clk); ev_hdr = 1; @(negedge cpu_clk); ev_hdr = 0; ev_flip = 1; @(negedge cpu_clk); ev_flip = 0; #1;
        rd_exp(17'h014, 8'hB0, "causes accumulate (frame, hdr, flip)");
        wr(17'h014, 8'h20); rd_exp(17'h014, 8'h90, "write 1 clears only that bit");
        // an event on the clock of the clear survives
        @(negedge cpu_clk); addr = 17'h014; wdata = 8'hFF; we = 1; ev_vsync = 1; @(negedge cpu_clk); we = 0; ev_vsync = 0; #1;
        rd_exp(17'h014, 8'h40, "event racing the clear survives"); wr(17'h014, 8'h40); is(irq === 1'b0, "irq low after clearing");
        wr(17'h010, 8'h00);
        // ------------------------------------------------ page 6 and unmapped
        @(negedge cpu_clk); addr = 17'h06123; we = 1; wdata = 8'h77; #1; is(px_we === 1'b1 && px_re === 1'b0, "page 6 write forwarded"); @(negedge cpu_clk); we = 0;
        rd(17'h06456); is(got === 8'h5A, "page 6 read returns px_rdata"); 
        @(negedge cpu_clk); addr = 17'h06456; re = 1; #1; is(px_re === 1'b1, "page 6 read strobe"); @(negedge cpu_clk); re = 0;
        wr(17'h06000, 8'h12); rd_exp(17'h00300, 8'h00, "unmapped reads 0"); rd_exp(17'h10000, 8'h00, "window 1 reads 0"); rd_exp(17'h0A5, 8'h00, "0A5 reads 0");
        is(dut.ctrl_r === 8'h00, "a write outside page 0 changed nothing");
        // ------------------------------------------------ header window readback
        for (j = 0; j < 64; j = j + 1) wr(17'h200 + j, 8'h80 + j);
        for (j = 0; j < 64; j = j + 1) rd_exp(17'h200 + j, 8'h80 + j, "HDR window");
        rd_exp(17'h240, 8'h00, "past the window reads 0");
        // ------------------------------------------------ header replay into the real consumers
        replay(8'h21);
        $display("replay 1: %0d pulses, min gap %0d clk48, wr outside header %0d, machine released during replay %0d clocks", nwr, min_gap, wr_unstable, rst_low_during);
        is(nwr == 64, "64 ioctl_wr pulses");
        is(min_gap >= 4, "pulses at least 4 clk48 apart");
        is(wr_unstable == 0, "header high at every pulse");
        is(rst_low_during == 0, "rst_game stayed high through the replay");
        is(rst_game === 1'b0 && header === 1'b0 && busy === 1'b0 && done === 1'b1, "after the replay: machine released, header low, done");
        if (regs !== exp_regs) begin errs = errs + 1; $display("FAIL: CPS-B chain %h, expected %h", regs, exp_regs); end else $display("PASS: the chain holds header bytes 16..39 in order");
        is(pang3 === hbytes[39][7], "pang3 = byte 39 bit 7");
        is(joymode === hbytes[40][1:0], "joymode = byte 40 bits 1:0");
        // a second replay with other data
        replay(8'hC3);
        if (regs !== exp_regs) begin errs = errs + 1; $display("FAIL: second replay chain %h, expected %h", regs, exp_regs); end else $display("PASS: the second replay (new data) shifts the chain through correctly");
        is(nwr == 64 && min_gap >= 4, "second replay: 64 pulses, spacing kept");
        is(pang3 === hbytes[39][7] && joymode === hbytes[40][1:0], "second replay: pang3 / joymode follow");
        // reset request during a replay restarts it from byte 0
        rst_req = 1; repeat (4) @(posedge clk48); nwr = 0; @(negedge clk48); rst_req = 0; repeat (100) @(posedge clk48);
        @(negedge clk48); rst_req = 1; repeat (4) @(posedge clk48); nwr = 0; @(negedge clk48); rst_req = 0; wait (done); repeat (3) @(posedge clk48);
        is(nwr == 64, "an interrupted replay restarts: exactly 64 pulses after the second release");
        // negative control: the trap itself. Pulses on consecutive clocks merge bytes in the chain.
        @(negedge clk48); bad_header = 1;
        for (j = 0; j < 40; j = j + 1) begin bad_addr = j; bad_data = hbytes[j]; bad_we = 1; @(negedge clk48); end
        bad_we = 0; bad_header = 0; repeat (4) @(posedge clk48);
        is(regs_bad !== exp_regs, "negative control: 1-clock-spaced pulses leave the chain wrong (the S0 trap)");
        // cfgsync
        if (errs == 0) $display("TB_CPS_REGS PASS (%0d checks)", nchk); else $display("TB_CPS_REGS FAIL (%0d of %0d)", errs, nchk);
        $finish(errs != 0);
    end
    // ---------------------------------------------------------------- cfgsync
    reg [15:0] cs_d = 16'h00FF; wire [15:0] cs_q; integer cs_bad = 0;
    cps_cfgsync #(.W(16), .INIT(16'h00FF)) cs (.clk(clk48), .d(cs_d), .q(cs_q));
    initial begin
        #200;
        if (cs_q !== 16'h00FF) begin errs = errs + 1; $display("FAIL: cfgsync init"); end
        cs_d = 16'hA55A; repeat (4) @(posedge clk48); #1;
        if (cs_q !== 16'hA55A) begin errs = errs + 1; $display("FAIL: cfgsync follows a settled input"); end else $display("PASS: cfgsync follows a settled input");
        // a one-clock glitch (all bits different) must not get through
        @(negedge clk48); cs_d = 16'h0F0F; @(negedge clk48); cs_d = 16'hA55A; repeat (6) @(posedge clk48);
        if (cs_bad != 0) begin errs = errs + 1; $display("FAIL: cfgsync passed a one-clock glitch"); end else $display("PASS: cfgsync ignores a one-clock glitch");
    end
    always @(posedge clk48) if (cs_q === 16'h0F0F) cs_bad = cs_bad + 1;
    initial begin #100_000_000; $display("TB_CPS_REGS FAIL timeout"); $finish(1); end
endmodule
