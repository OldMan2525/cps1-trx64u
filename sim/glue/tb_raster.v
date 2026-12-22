// S5 bench: cps_raster. The idle raster's frame in sys_clk: 527,052 at 60 Hz (501 x 263 x 4), 628,992 at 50 Hz (504 x 312 x 4); line 2004 / 2016; counters' maxima; live switching of the
// bit in mid-frame; av_v60 / av_hs / av_vs. The sys_clk here is any clock: the bench counts cycles, not nanoseconds.
`timescale 1ns / 1ps
module tb_raster;
    reg sys_clk = 0;
    always #5 sys_clk = ~sys_clk;
    reg vmode = 1;                       // reset value of the register: NTSC
    wire [9:0] pix_x; wire [8:0] pix_y; wire av_hs, av_vs, av_v60;
    cps_raster dut (.sys_clk(sys_clk), .vmode60(vmode), .pix_x(pix_x), .pix_y(pix_y), .av_hs(av_hs), .av_vs(av_vs), .av_v60(av_v60));
    integer errs = 0;
    task check(input cond, input [8*56:1] msg);
        begin if (!cond) begin errs = errs + 1; $display("FAIL: %0s", msg); end else $display("PASS: %0s", msg); end
    endtask
    task negctl(input cond_that_must_be_false, input [8*56:1] msg);
        begin if (cond_that_must_be_false) begin errs = errs + 1; $display("FAIL: negative control not caught: %0s", msg); end else $display("PASS: negative control: %0s", msg); end
    endtask

    integer cyc = 0, last_fs = -1, last_ls = -1, fl = 0, ll = 0, maxx = 0, maxy = 0, nfr = 0, nln = 0, vs_hi = 0, hs_hi = 0;
    reg [8:0] py_q = 9'd0; reg [9:0] px_q = 10'd0;
    integer fl_a [0:9]; integer ll_a [0:9];
    // frame start = the clock where pix_y becomes 0 (line 0 begins), line start = pix_x becomes 0
    always @(posedge sys_clk) begin
        cyc <= cyc + 1;
        py_q <= pix_y; px_q <= pix_x;
        if (pix_x > maxx) maxx <= pix_x;
        if (pix_y > maxy) maxy <= pix_y;
        if (pix_y == 0 && py_q != 0) begin
            if (last_fs >= 0) begin fl = cyc - last_fs; fl_a[nfr % 10] = fl; nfr = nfr + 1; end
            last_fs = cyc;
        end
        if (pix_x == 0 && px_q != 0) begin
            if (last_ls >= 0) begin ll = cyc - last_ls; ll_a[nln % 10] = ll; nln = nln + 1; end
            last_ls = cyc;
        end
        if (av_vs) vs_hi <= vs_hi + 1;
        if (av_hs) hs_hi <= hs_hi + 1;
    end
    integer vs0, hs0, fr60, fr50, ln60, ln50, i, mx60, my60, mx50, my50, vh, hh;
    initial begin
        // 60 Hz (power-on value), settle for 3 frames
        repeat (3 * 527052 + 100) @(posedge sys_clk);
        nfr = 0; nln = 0; maxx = 0; maxy = 0; vs0 = vs_hi; hs0 = hs_hi;
        repeat (3 * 527052) @(posedge sys_clk);
        fr60 = fl; ln60 = ll; mx60 = maxx; my60 = maxy; vh = vs_hi - vs0; hh = hs_hi - hs0;
        $display("60 Hz: frame %0d sys_clk, line %0d, max pix_x %0d, max pix_y %0d, av_vs high %0d, av_hs high %0d, av_v60 %b", fr60, ln60, mx60, my60, vh, hh, av_v60);
        check(fr60 == 527052, "60 Hz frame = 527,052 sys_clk");
        check(ln60 == 2004, "60 Hz line = 2004 sys_clk (501 dots x 4)");
        check(mx60 == 500 && my60 == 262, "60 Hz counters reach 500 / 262 (501 x 263)");
        check(av_v60 === 1'b1, "av_v60 = 1 at 60 Hz");
        check(vh == 3 * 2004, "av_vs is high for line 0 only: 2004 clocks per frame");
        check(hh >= 3 * 263 * 4 - 8 && hh <= 3 * 263 * 4 + 8, "av_hs is high for one dot (4 clocks) per line");
        negctl(fr60 == 628992, "a frame of 50 Hz length at 60 Hz");
        // to 50 Hz in mid-frame (asynchronously to sys_clk)
        #(3.3);
        vmode = 0;
        repeat (2 * 628992 + 100) @(posedge sys_clk);
        nfr = 0; nln = 0; maxx = 0; maxy = 0;
        repeat (3 * 628992) @(posedge sys_clk);
        fr50 = fl; ln50 = ll; mx50 = maxx; my50 = maxy;
        $display("50 Hz: frame %0d sys_clk, line %0d, max pix_x %0d, max pix_y %0d, av_v60 %b", fr50, ln50, mx50, my50, av_v60);
        check(fr50 == 628992, "50 Hz frame = 628,992 sys_clk");
        check(ln50 == 2016, "50 Hz line = 2016 sys_clk (504 dots x 4)");
        check(mx50 == 503 && my50 == 311, "50 Hz counters reach 503 / 311 (504 x 312)");
        check(av_v60 === 1'b0, "av_v60 = 0 at 50 Hz");
        // and back
        vmode = 1;
        repeat (2 * 628992 + 100) @(posedge sys_clk);
        nfr = 0; maxy = 0;
        repeat (3 * 527052) @(posedge sys_clk);
        check(fl == 527052 && av_v60 === 1'b1, "back to 60 Hz live: frame 527,052, av_v60 = 1");
        check(maxy == 262, "no stale line count above 262 after switching back");
        if (errs == 0) $display("TB_RASTER PASS"); else $display("TB_RASTER FAIL (%0d)", errs);
        $finish(errs != 0);
    end
    initial begin #2_000_000_000; $display("TB_RASTER FAIL timeout"); $finish(1); end
endmodule
