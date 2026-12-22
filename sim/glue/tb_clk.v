// S4 bench: cps_clk (PLLE2 stub with limit checks) + cps_cen. PASS/FAIL lines; any FAIL makes the run exit non-zero (scripts/s4.sh bench).
//  - the PLL parameters give exactly 48.000 / 96.000 MHz and are legal (the stub prints ILLEGAL otherwise: the bench greps nothing, it measures the periods)
//  - reset: rst48 / rst96 high until the PLL is locked and 32 clocks longer, ext_rst asserts them asynchronously and releases them synchronously
//  - enables over 1,408,000 clk48 cycles: pxl_cen / pxl2_cen / cen_fm (3.579545 MHz) / cen_fm2 / cen_oki counts, spacing, pxl_cen inside pxl2_cen
`timescale 1ns / 1fs
module tb_clk;
    reg cpu_clk = 0;
    always #5 cpu_clk = ~cpu_clk;
    reg ext_rst = 1;
    wire clk48, clk96, locked, rst48, rst96;
    cps_clk dut (.cpu_clk(cpu_clk), .ext_rst(ext_rst), .clk48(clk48), .clk96(clk96), .locked(locked), .rst48(rst48), .rst96(rst96));
    wire pxl_cen, pxl2_cen, cen_fm, cen_fm2, cen_oki;
    cps_cen cen (.clk(clk48), .rst(rst48), .pxl_cen(pxl_cen), .pxl2_cen(pxl2_cen), .cen_fm(cen_fm), .cen_fm2(cen_fm2), .cen_oki(cen_oki));

    integer errs = 0;
    task check(input cond, input [8*48:1] msg);
        begin if (!cond) begin errs = errs + 1; $display("FAIL: %0s", msg); end else $display("PASS: %0s", msg); end
    endtask
    task negctl(input cond_that_must_be_false, input [8*48:1] msg);   // a wrong expectation has to be caught
        begin if (cond_that_must_be_false) begin errs = errs + 1; $display("FAIL: negative control not caught: %0s", msg); end else $display("PASS: negative control: %0s", msg); end
    endtask

    // period of a clock over N edges
    real t0, t1, per48, per96;
    integer k;
    integer n_pxl = 0, n_pxl2 = 0, n_fm = 0, n_fm2 = 0, n_oki = 0, bad_align = 0, bad_space = 0, last_pxl = -100, cyc = 0, bad_fm2 = 0, wide = 0;
    reg pxl_q = 0, fm_q = 0;
    reg win = 0;
    integer rise_rst48 = 0, held48 = 0, held96 = 0;
    initial begin
        // 1. the PLL
        wait (locked);
        @(posedge clk48); @(posedge clk48);
        t0 = $realtime; repeat (4800) @(posedge clk48); t1 = $realtime; per48 = (t1 - t0) / 4800.0;
        @(posedge clk96); t0 = $realtime; repeat (9600) @(posedge clk96); t1 = $realtime; per96 = (t1 - t0) / 9600.0;
        $display("measured: clk48 period %f ns (%f MHz), clk96 %f ns (%f MHz)", per48, 1000.0/per48, per96, 1000.0/per96);
        check(per48 > 20.8330 && per48 < 20.8337, "clk48 = 48.000 MHz");
        check(per96 > 10.4165 && per96 < 10.4169, "clk96 = 96.000 MHz");
        negctl(per48 > 20.99 && per48 < 21.01, "a 47.6 MHz clock would be 21.0 ns");
        // 2. reset sequence: held while ext_rst, then 32 clocks after the (synchronised) release
        check(rst48 === 1'b1 && rst96 === 1'b1, "reset is high while ext_rst = 1");
        @(negedge cpu_clk); ext_rst = 0;
        @(posedge clk48); held48 = 1;
        while (rst48) begin @(posedge clk48); held48 = held48 + 1; end
        $display("rst48 held %0d clk48 after ext_rst fell", held48);
        check(held48 >= 32 && held48 <= 40, "rst48 releases 32..40 clocks after ext_rst");
        negctl(held48 < 8, "a release inside 8 clocks would be the unsynchronised one");
        while (rst96) @(posedge clk96);
        check(rst48 == 0 && rst96 == 0, "both resets released");
        // ext_rst asserts asynchronously
        #3.3 ext_rst = 1; #0.2;
        check(rst48 === 1'b1 && rst96 === 1'b1, "ext_rst asserts the resets at once (asynchronous)");
        ext_rst = 0;
        wait (rst48 == 0 && rst96 == 0);
        // 3. enables over 1,408,000 clk48 cycles (= 1000 x 1408: cen_fm 105,000 exactly)
        repeat (4) @(posedge clk48);
        @(negedge clk48);
        n_pxl = 0; n_pxl2 = 0; n_fm = 0; n_fm2 = 0; n_oki = 0; cyc = 0; last_pxl = -100; wide = 0; bad_space = 0; bad_align = 0; win = 1;
        for (k = 0; k < 1408000; k = k + 1) begin
            @(posedge clk48);
        end
        @(negedge clk48); win = 0;
        $display("counts: pxl %0d pxl2 %0d fm %0d fm2 %0d oki %0d bad_align %0d bad_space %0d wide %0d", n_pxl, n_pxl2, n_fm, n_fm2, n_oki, bad_align, bad_space, wide);
        check(n_pxl >= 234666 && n_pxl <= 234667, "pxl_cen = 8 MHz");
        check(n_pxl2 >= 469333 && n_pxl2 <= 469334, "pxl2_cen = 16 MHz");
        check(bad_align == 0, "every pxl_cen coincides with a pxl2_cen");
        check(bad_space == 0, "pxl_cen exactly 6 clocks apart");
        check(n_fm >= 104999 && n_fm <= 105001, "cen_fm = 3.579545 MHz (105/1408 of 48 MHz)");
        check(n_fm2 >= 52499 && n_fm2 <= 52501, "cen_fm2 = half of cen_fm");
        check(n_oki >= 29332 && n_oki <= 29334, "cen_oki = 1 MHz");
        check(wide == 0, "every enable is one clock wide");
        negctl(n_fm >= 99999 && n_fm <= 100001, "3.4 MHz would be 100,000 pulses");
        if (errs == 0) $display("TB_CLK PASS"); else $display("TB_CLK FAIL (%0d)", errs);
        $finish(errs != 0);
    end
    // monitors (run all the time; the counters are reset at the start of the window above)
    reg [3:0] fm_run = 0, oki_run = 0, px_run = 0;
    always @(posedge clk48) if (win) begin
        cyc = cyc + 1;
        if (pxl_cen)  begin n_pxl  = n_pxl  + 1; if (cyc != last_pxl + 6 && last_pxl >= 0) bad_space = bad_space + 1; last_pxl = cyc; if (!pxl2_cen) bad_align = bad_align + 1; end
        if (pxl2_cen) n_pxl2 = n_pxl2 + 1;
        if (cen_fm)   n_fm   = n_fm   + 1;
        if (cen_fm2)  n_fm2  = n_fm2  + 1;
        if (cen_oki)  n_oki  = n_oki  + 1;
        if (cen_fm2 && !cen_fm) bad_fm2 = bad_fm2 + 1;
        fm_run  <= cen_fm  ? fm_run  + 1 : 0;  if (fm_run  != 0 && cen_fm)  wide = wide + 1;
        oki_run <= cen_oki ? oki_run + 1 : 0;  if (oki_run != 0 && cen_oki) wide = wide + 1;
        px_run  <= pxl2_cen ? px_run + 1 : 0;  if (px_run  != 0 && pxl2_cen) wide = wide + 1;
    end
    initial begin #1_000_000_000; $display("TB_CLK FAIL timeout"); $finish(1); end
endmodule
