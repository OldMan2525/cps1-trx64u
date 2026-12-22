// S17: the gateware half of the pad path: the register writes of the app's pad service (app/tests/test_pad_chain.cc, vectors file) into cps_regs on a 100 MHz app clock, cps_pad on 48 MHz.
// After every poll the machine's inputs (active low) must be the direction AND the button that are held.
`timescale 1ns / 1ps
module tb_pad_chain;
    reg clk = 0, clk48 = 0; always #5 clk = ~clk; always #10.4167 clk48 = ~clk48;
    reg we = 0; reg [16:0] addr = 0; reg [7:0] wdata = 0;
    wire [15:0] pad1, pad2;
    cps_regs regs (.clk(clk), .we(we), .re(1'b0), .addr(addr), .wdata(wdata), .build(32'd0), .ddr_cal(64'd0), .px_rdata(8'd0), .ev_vsync(1'b0), .ev_flip(1'b0), .ev_frame(1'b0), .ev_hdr(1'b0),
        .status(8'd0), .fb_latest(8'd0), .fb_seq(8'd0), .fb_over(16'd0), .seen_cols(16'd0), .seen_lines(16'd0), .st_cnt(512'd0), .probe(320'd0), .probe_busy(1'b0), .m68(352'd0),
        .echo_done(1'b0), .echo_stat(32'd0), .echo_res(512'd0), .hdr_rdata(8'd0), .pad1(pad1), .pad2(pad2));
    wire [9:0] j1, j2; wire [3:0] c1p, coin; wire service;
    cps_pad pad (.clk(clk48), .joy1(5'd0), .joy2(5'd0), .keys(64'd0), .swap(1'b0), .app1(pad1), .app2(pad2), .joystick1(j1), .joystick2(j2), .cab_1p(c1p), .coin(coin), .service(service));
    integer f, n, errs = 0, checks = 0, writes = 0;
    reg [7:0] kind; reg [31:0] a, b, c;
    initial begin
        f = $fopen("vectors.txt", "r");
        if (f == 0) begin $display("FAIL: no vectors.txt"); $finish; end
        repeat (10) @(posedge clk);
        while ($fscanf(f, " %c", kind) == 1) begin
            if (kind == "W") begin
                n = $fscanf(f, "%h %h", a, b);
                @(negedge clk); addr = a; wdata = b; we = 1; @(negedge clk); we = 0; writes = writes + 1;
                repeat (3) @(negedge clk);
            end else begin
                n = $fscanf(f, "%h %h %h", a, b, c);
                repeat (6) @(posedge clk48); #1;
                checks = checks + 1;
                if (j1 !== a[9:0] || c1p[0] !== b[0] || coin[0] !== c[0] || j2 !== 10'h3FF) begin
                    errs = errs + 1; if (errs <= 8) $display("FAIL: check %0d: j1 %h want %h, start %b want %b, coin %b want %b, j2 %h", checks, j1, a[9:0], c1p[0], b[0], coin[0], c[0], j2);
                end
            end
        end
        $display("%0d writes, %0d checks", writes, checks);
        if (errs == 0 && checks > 600) $display("TB_PAD_CHAIN PASS"); else $display("TB_PAD_CHAIN FAIL (%0d)", errs);
        $finish;
    end
endmodule
