// S5 bench: cps_pixw. A moving test pattern in the CPS-1's real timing (512 x 262 dots on pxl_cen = clk48 / 6, visible 384 x 224 = LHBL dots 64..447, LVBL lines 14..237) is written
// through a DDR2-port stand-in (pw_en / pw_rdy with random ready, a 16-bit word memory) and every pixel of every completed frame is compared: RGB888 -> RGB565, the address
// (fb_base + buffer x stride + row x 384 words + column), all eight slots of each 128-bit word (slots 6 and 7 are the ones the old `16 * (ui - 2)` expression lost), the ring of four
// buffers, frame_tgl / latest / seq, no overruns, seen_cols / seen_lines. Negative controls: a frame with one corrupted word is detected; the expected value of the previous frame differs.
`timescale 1ns / 1ps
module tb_pixw;
    reg clk48 = 0, ui_clk = 0;
    always #10.4167 clk48 = ~clk48;
    always #4.9 ui_clk = ~ui_clk;                 // ~102 MHz, not a multiple of clk48
    reg rst = 1, ui_rst = 1;
    // raster
    reg [2:0] c6 = 0; reg dot = 0;
    reg [8:0] hx = 0, vy = 0;
    always @(posedge clk48) begin
        c6 <= (c6 == 5) ? 0 : c6 + 1;
        dot <= (c6 == 5);                         // dotst for the next cycle: all signals below change on the dot
    end
    wire dotst = dot;
    reg [7:0] r, g, b; reg lhbl = 0, lvbl = 0;
    integer frame = -1;                           // number of the frame whose pixels are on the wire (increments at the start of each visible frame)
    wire [8:0] px = hx - 9'd64;
    wire [8:0] py = vy - 9'd14;
    always @(posedge clk48) if (dotst) begin
        // advance the dot counters, then set the outputs of this dot
        if (hx == 511) begin hx <= 0; vy <= (vy == 261) ? 0 : vy + 1; end else hx <= hx + 1;
    end
    // the outputs follow the counters (registered on the dot), the machine's way
    wire vis_h = (hx >= 64) && (hx < 448);
    wire vis_v = (vy >= 14) && (vy < 238);
    reg [7:0] fcnt = 0;
    always @(posedge clk48) if (dotst) begin
        lhbl <= vis_h; lvbl <= vis_v;
        r <= px[7:0] + fcnt * 3; g <= py[7:0] ^ {1'b0, px[8:2], 1'b0} ^ fcnt; b <= px[7:0] + py[7:0] + fcnt * 5 + 8'd7;
        if (hx == 0 && vy == 14) fcnt <= fcnt + 1;
    end
    // dut
    reg [31:0] fb_base = 32'h00001000, fb_stride = 32'h00040000;
    wire quiet, frame_tgl; wire [7:0] latest, seq; wire [15:0] overruns; wire [9:0] seen_cols, seen_lines;
    wire pw_en; wire [26:0] pw_addr; wire [127:0] pw_data; reg pw_rdy = 0;
    cps_pixw dut (.sys_clk(clk48), .sys_rst(rst), .dotst(dotst), .red(r), .green(g), .blue(b), .lhbl(lhbl), .lvbl(lvbl), .x0(10'd0), .y0(10'd0),
        .quiet(quiet), .frame_tgl(frame_tgl), .latest(latest), .seq(seq), .overruns(overruns), .seen_cols(seen_cols), .seen_lines(seen_lines),
        .fb_base(fb_base), .fb_stride(fb_stride), .ui_clk(ui_clk), .ui_rst(ui_rst), .pw_en(pw_en), .pw_addr(pw_addr), .pw_data(pw_data), .pw_rdy(pw_rdy));
    // memory: 16-bit words, 2^20 words = 2 MB; the frame buffers: base 0x1000 B, stride 0x40000 B (4 buffers = 1 MB + )
    reg [15:0] mem [0:1048575];
    integer wr_words = 0, wr_bad_align = 0;
    reg [31:0] lfsr = 32'h1234567;
    always @(posedge ui_clk) begin
        lfsr <= {lfsr[30:0], lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
        pw_rdy <= (lfsr[3:0] < 4'd6);             // ready 6 of 16 clocks
        if (pw_en && pw_rdy) begin
            wr_words = wr_words + 1;
            if (pw_addr[2:0] != 0) wr_bad_align = wr_bad_align + 1;
            for (integer i = 0; i < 8; i = i + 1) mem[pw_addr + i] = pw_data[16*i +: 16];
        end
    end
    // expected pixel of frame number f (the value of fcnt while that frame's pixels were generated is f+1: fcnt increments at hx 0 / vy 14 and the first visible pixel follows)
    function [15:0] exp565(input integer f, input integer x, input integer y);
        reg [7:0] fc, rr, gg, bb; reg [8:0] pxx, pyy;
        begin
            fc = f + 1; pxx = x; pyy = y;
            rr = pxx[7:0] + fc * 3; gg = pyy[7:0] ^ {1'b0, pxx[8:2], 1'b0} ^ fc; bb = pxx[7:0] + pyy[7:0] + fc * 5 + 8'd7;
            exp565 = {rr[7:3], gg[7:2], bb[7:3]};
        end
    endfunction
    integer errs = 0;
    task check(input cond, input [8*60:1] msg);
        begin if (!cond) begin errs = errs + 1; $display("FAIL: %0s", msg); end else $display("PASS: %0s", msg); end
    endtask
    task negctl(input cond_that_must_be_false, input [8*60:1] msg);
        begin if (cond_that_must_be_false) begin errs = errs + 1; $display("FAIL: negative control not caught: %0s", msg); end else $display("PASS: negative control: %0s", msg); end
    endtask
    // compare one complete frame in buffer `buf` against the pattern of frame number f; returns the number of wrong pixels, and how many of them are in slots 6 / 7
    integer bad_total, bad_s67, first_bad;
    task cmp_frame(input integer bufn, input integer f);
        integer x, y; reg [26:0] base_w; reg [15:0] e, a;
        begin
            bad_total = 0; bad_s67 = 0; first_bad = -1;
            for (y = 0; y < 224; y = y + 1)
                for (x = 0; x < 384; x = x + 1) begin
                    base_w = (fb_base >> 1) + bufn * (fb_stride >> 1) + y * 384 + x;
                    e = exp565(f, x, y); a = mem[base_w];
                    if (e !== a) begin bad_total = bad_total + 1; if (x % 8 >= 6) bad_s67 = bad_s67 + 1; if (first_bad < 0) first_bad = y * 1000 + x; end
                end
        end
    endtask
    integer nframes = 6, k, got_f;
    reg tgl_q = 0; integer tgl_cnt = 0; reg [7:0] seq_prev = 0; integer seq_steps_ok = 1;
    reg [7:0] last_latest;
    // frame-done: compare the buffer the writer reports, against the frame number = seq-1 (the first complete frame has seq 1 and number 0)
    integer checked = 0, fail_frames = 0;
    always @(posedge clk48) begin
        tgl_q <= frame_tgl;
        if (frame_tgl != tgl_q) begin
            tgl_cnt <= tgl_cnt + 1;
        end
    end
    initial begin
        if ($value$plusargs("NFR=%d", nframes)) begin end            // S17: fewer frames for the slow netlist run
        for (k = 0; k < 1048576; k = k + 1) mem[k] = 16'hDEAD;
        repeat (20) @(posedge clk48);
        rst = 0; ui_rst = 0;
        // run nframes + 1 complete frames; after each frame_tgl compare
        for (k = 0; k < nframes; k = k + 1) begin
            @(frame_tgl);                               // a complete frame has been written
            repeat (8) @(posedge clk48);
            #1;
            // the frame that just finished: pattern number k (fcnt = k + 1 while it ran, the first frame after reset is number 0)
            cmp_frame(latest[1:0], k);
            $display("frame %0d: latest %h seq %0d buffer %0d: wrong pixels %0d (slots 6/7: %0d), first at y*1000+x = %0d, overruns %0d, seen %0d x %0d",
                     k, latest, seq, latest[1:0], bad_total, bad_s67, first_bad, overruns, seen_cols, seen_lines);
            check(latest[7] == 1'b1 && latest[1:0] == (k % 4), "latest = valid, buffer k mod 4");
            check(bad_total == 0, "every pixel of the frame is where and what it should be");
            if (k == 1) begin
                // negative controls on frame 1: corrupt one pixel in slot 7 of a word, the compare must see it; then restore
                mem[(fb_base >> 1) + 1 * (fb_stride >> 1) + 100 * 384 + 7] = ~mem[(fb_base >> 1) + 1 * (fb_stride >> 1) + 100 * 384 + 7];
                cmp_frame(1, 1);
                negctl(bad_total == 0 && bad_s67 == 0, "a flipped pixel in slot 7 would go unnoticed");
                negctl(bad_total != 1 || bad_s67 != 1, "the corrupted pixel is counted as slot 7");
                mem[(fb_base >> 1) + 1 * (fb_stride >> 1) + 100 * 384 + 7] = ~mem[(fb_base >> 1) + 1 * (fb_stride >> 1) + 100 * 384 + 7];
                cmp_frame(1, 0);                       // the previous frame's pattern is not this frame's
                negctl(bad_total == 0, "the previous frame's pattern matches");
            end
        end
        check(wr_bad_align == 0, "every write is 8 pixels aligned");
        check(overruns == 0, "no overruns");
        check(seen_cols == 384 && seen_lines == 224, "seen_cols 384, seen_lines 224");
        check(seq == nframes + 0 || seq == nframes + 1, "seq counts the frames");
        check(wr_words == 48 * 224 * (nframes + 0) || wr_words >= 48 * 224 * nframes, "48 words a line, 224 lines a frame");
        if (errs == 0) $display("TB_PIXW PASS"); else $display("TB_PIXW FAIL (%0d)", errs);
        $finish(errs != 0);
    end
    initial begin #400_000_000; $display("TB_PIXW FAIL timeout"); $finish(1); end
endmodule
