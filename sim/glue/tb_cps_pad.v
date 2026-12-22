// S7 bench: cps_pad. Every source drives every function, one at a time, and nothing else moves: the C64 joystick 1 / 2 (4 directions + fire), the C64 keys (buttons 2-6, Start, Coin, Service of
// both players), the app's PAD1 / PAD2 words (13 bits each), the port swap, OR of sources, active-low polarity at jtcps1_game's inputs, idle = all ones. Negative controls: a swapped expectation is caught.
`timescale 1ns / 1ps
module tb_cps_pad;
    reg clk = 0; always #10.4167 clk = ~clk;
    reg [4:0] joy1 = 0, joy2 = 0; reg [63:0] keys = 0; reg swap = 0; reg [15:0] app1 = 0, app2 = 0;
    wire [9:0] j1, j2; wire [3:0] c1p, coin; wire service;
    cps_pad dut (.clk(clk), .joy1(joy1), .joy2(joy2), .keys(keys), .swap(swap), .app1(app1), .app2(app2), .joystick1(j1), .joystick2(j2), .cab_1p(c1p), .coin(coin), .service(service));
    integer errs = 0, checks = 0;
    // the whole output as one 20 bit vector, active-LOW bits turned into "pressed" (1): {service, coin[1:0], cab_1p[1:0], j2[9:0], j1[9:0]} -> 25 bits
    function [24:0] pressed(input dummy);
        pressed = ~{service, coin[1:0], c1p[1:0], j2, j1};
    endfunction
    // expected: bit i of j1 = 0..9, j2 = 10..19, start1 = 20, start2 = 21, coin1 = 22, coin2 = 23, service = 24
    localparam integer B_J1 = 0, B_J2 = 10, B_S1 = 20, B_S2 = 21, B_C1 = 22, B_C2 = 23, B_SV = 24;
    // the unused outputs are inactive
    task settle; begin repeat (4) @(posedge clk); #1; end endtask
    task expect_only(input integer bitn, input [8*40:1] name);
        reg [24:0] got, want;
        begin
            want = 25'd0; if (bitn >= 0) want[bitn] = 1'b1;
            settle; got = pressed(0); checks = checks + 1;
            if (got !== want || c1p[3:2] !== 2'b11 || coin[3:2] !== 2'b11) begin errs = errs + 1; $display("FAIL: %0s: got %h want %h (cab_1p %b coin %b)", name, got, want, c1p, coin); end
        end
    endtask
    integer i; reg [8*40:1] nm;
    // direction d (0..7) as host stick bits [0] up [1] down [2] left [3] right, and as the machine's word bits b0 right b1 left b2 down b3 up
    function [3:0] jdir(input integer d); case (d) 0: jdir = 4'b0001; 1: jdir = 4'b1001; 2: jdir = 4'b1000; 3: jdir = 4'b1010; 4: jdir = 4'b0010; 5: jdir = 4'b0110; 6: jdir = 4'b0100; default: jdir = 4'b0101; endcase endfunction
    function [3:0] wdir(input [3:0] j); wdir = {j[0], j[1], j[2], j[3]}; endfunction
    integer d_, b_, n0;
    task both(input [9:0] w, input [8*24:1] src);
        begin settle; checks = checks + 1;
            if (j1 !== ~w || j2 !== 10'h3FF) begin errs = errs + 1; if (errs < 12) $display("FAIL: combo %0s dir %0d button %0d: j1 %h want %h", src, d_, b_, j1, ~w); end end
    endtask
    task combos;
        begin
            n0 = checks;
            for (d_ = 0; d_ < 8; d_ = d_ + 1) begin
                for (b_ = 0; b_ < 6; b_ = b_ + 1) begin
                    app1 = wdir(jdir(d_)) | (16'h0010 << b_); both(app1[9:0], "app pad"); app1 = 0;
                    app1 = wdir(jdir(d_)); joy1 = (b_ == 0) ? 5'h10 : 5'h00; if (b_ != 0) keys[k1[b_ - 1]] = 1; both(wdir(jdir(d_)) | (10'h010 << b_), "app dir + other button"); app1 = 0; joy1 = 0; keys = 0;
                    joy1 = {1'b0, jdir(d_)}; app1 = 16'h0010 << b_; both(wdir(jdir(d_)) | (10'h010 << b_), "stick dir + app button"); joy1 = 0; app1 = 0;
                    if (b_ == 0) begin joy1 = {1'b1, jdir(d_)}; both(wdir(jdir(d_)) | 10'h010, "stick dir + fire"); joy1 = 0; end
                    else begin joy1 = {1'b0, jdir(d_)}; keys[k1[b_ - 1]] = 1; both(wdir(jdir(d_)) | (10'h010 << b_), "stick dir + key"); joy1 = 0; keys = 0; end
                end
            end
            $display("PASS-count: %0d direction + button combinations", checks - n0);
        end
    endtask
    // key table: player 1 [b2 b3 b4 b5 b6 start coin service] = SPACE Z X C V F1 F5 F3; player 2 = RSHIFT / , . : F7 + =
    integer k1 [0:7]; integer k2 [0:7];
    initial begin
        k1[0] = 60; k1[1] = 12; k1[2] = 23; k1[3] = 20; k1[4] = 31; k1[5] = 4; k1[6] = 6; k1[7] = 5;
        k2[0] = 52; k2[1] = 55; k2[2] = 47; k2[3] = 44; k2[4] = 45; k2[5] = 3; k2[6] = 40; k2[7] = 53;
        settle; expect_only(-1, "idle: everything inactive (all ones)");
        // joysticks: host bit order [0] up [1] down [2] left [3] right [4] fire
        joy1[3] = 1; expect_only(B_J1 + 0, "joy1 right -> j1 b0"); joy1 = 0;
        joy1[2] = 1; expect_only(B_J1 + 1, "joy1 left -> j1 b1"); joy1 = 0;
        joy1[1] = 1; expect_only(B_J1 + 2, "joy1 down -> j1 b2"); joy1 = 0;
        joy1[0] = 1; expect_only(B_J1 + 3, "joy1 up -> j1 b3"); joy1 = 0;
        joy1[4] = 1; expect_only(B_J1 + 4, "joy1 fire -> j1 button 1 (b4)"); joy1 = 0;
        joy2[3] = 1; expect_only(B_J2 + 0, "joy2 right -> j2 b0"); joy2 = 0;
        joy2[2] = 1; expect_only(B_J2 + 1, "joy2 left -> j2 b1"); joy2 = 0;
        joy2[1] = 1; expect_only(B_J2 + 2, "joy2 down -> j2 b2"); joy2 = 0;
        joy2[0] = 1; expect_only(B_J2 + 3, "joy2 up -> j2 b3"); joy2 = 0;
        joy2[4] = 1; expect_only(B_J2 + 4, "joy2 fire -> j2 button 1 (b4)"); joy2 = 0;
        // swap: port 1's stick drives player 2
        swap = 1; joy1[3] = 1; expect_only(B_J2 + 0, "swap: joy1 right -> player 2"); joy1 = 0;
        joy2[4] = 1; expect_only(B_J1 + 4, "swap: joy2 fire -> player 1"); joy2 = 0;
        app1 = 16'h0010; expect_only(B_J1 + 4, "swap does not move the app's pads"); app1 = 0; swap = 0;
        // keys, player 1: buttons 2..6 = j1 b5..b9, start, coin, service
        for (i = 0; i < 5; i = i + 1) begin keys[k1[i]] = 1; $sformat(nm, "key P1 button %0d", i + 2); expect_only(B_J1 + 5 + i, nm); keys = 0; end
        keys[k1[5]] = 1; expect_only(B_S1, "key F1 -> start 1"); keys = 0;
        keys[k1[6]] = 1; expect_only(B_C1, "key F5 -> coin 1"); keys = 0;
        keys[k1[7]] = 1; expect_only(B_SV, "key F3 -> service"); keys = 0;
        for (i = 0; i < 5; i = i + 1) begin keys[k2[i]] = 1; $sformat(nm, "key P2 button %0d", i + 2); expect_only(B_J2 + 5 + i, nm); keys = 0; end
        keys[k2[5]] = 1; expect_only(B_S2, "key F7 -> start 2"); keys = 0;
        keys[k2[6]] = 1; expect_only(B_C2, "key + -> coin 2"); keys = 0;
        keys[k2[7]] = 1; expect_only(B_SV, "key = -> service"); keys = 0;
        // app words: bits 0..9 = the joystick word (b0 right ... b9 button 6), 10 start, 11 coin, 12 service
        for (i = 0; i < 10; i = i + 1) begin app1 = 16'd1 << i; $sformat(nm, "app1 bit %0d -> player 1 word bit", i); expect_only(B_J1 + i, nm); end app1 = 0;
        for (i = 0; i < 10; i = i + 1) begin app2 = 16'd1 << i; $sformat(nm, "app2 bit %0d -> player 2 word bit", i); expect_only(B_J2 + i, nm); end app2 = 0;
        app1 = 16'd1 << 10; expect_only(B_S1, "app1 b10 -> start 1"); app1 = 0;
        app1 = 16'd1 << 11; expect_only(B_C1, "app1 b11 -> coin 1"); app1 = 0;
        app1 = 16'd1 << 12; expect_only(B_SV, "app1 b12 -> service"); app1 = 0;
        app2 = 16'd1 << 10; expect_only(B_S2, "app2 b10 -> start 2"); app2 = 0;
        app2 = 16'd1 << 11; expect_only(B_C2, "app2 b11 -> coin 2"); app2 = 0;
        app2 = 16'd1 << 12; expect_only(B_SV, "app2 b12 -> service"); app2 = 0;
        app1 = 16'hE000; expect_only(-1, "app bits 15:13 are unused"); app1 = 0;
        // OR of the three sources on one function; and two functions at once
        joy1[4] = 1; app1 = 16'h0010; keys = 0; settle;
        if (j1[4] !== 1'b0) begin errs = errs + 1; $display("FAIL: stick + app button 1"); end
        joy1 = 0; app1 = 0; settle;
        if (j1[4] !== 1'b1) begin errs = errs + 1; $display("FAIL: released"); end
        joy1[3] = 1; keys[k1[0]] = 1; app1 = 16'h0400; settle;
        if (j1[0] !== 1'b0 || j1[5] !== 1'b0 || c1p[0] !== 1'b0 || j1[1] !== 1'b1 || j2 !== 10'h3FF) begin errs = errs + 1; $display("FAIL: chord right + button 2 + start 1"); end
        joy1 = 0; keys = 0; app1 = 0;
        // S17: every direction (8) held together with every button (1..6), from each source (stick: fire only; keys: 2..6 with a stick direction; app words), and across sources
        combos;
        // negative control: the checker has to notice a wrong expectation (right vs left)
        joy1[3] = 1; settle;
        if (pressed(0) == (25'd1 << (B_J1 + 1))) begin errs = errs + 1; $display("FAIL: negative control: right would pass as left"); end else $display("PASS: negative control: right is not left");
        joy1 = 0; settle;
        $display("%0d checks", checks);
        if (errs == 0) $display("TB_CPS_PAD PASS"); else $display("TB_CPS_PAD FAIL (%0d)", errs);
        $finish(errs != 0);
    end
endmodule
