// S6 bench: cps_audio. Tone in, level out: DC levels through the mixer with the reset gains (fm x 1.0, pcm x 4.0), the 4.4 gain registers, saturation both ways, a 1 kHz sine's peak,
// the 48 kHz sample rate, mute. Negative controls: wrong gain / wrong scale expectations are caught.
`timescale 1ns / 1ps
module tb_audio;
    reg clk = 0, mclk = 0;
    always #10.4167 clk = ~clk;
    always #5.3 mclk = ~mclk;
    reg signed [15:0] fm_l = 0, fm_r = 0; reg signed [13:0] pcm = 0;
    reg [7:0] fm_gain = 8'h10, pcm_gain = 8'h40; reg mute = 0;
    wire signed [23:0] al, ar;
    cps_audio dut (.clk(clk), .fm_l(fm_l), .fm_r(fm_r), .pcm(pcm), .fm_gain(fm_gain), .pcm_gain(pcm_gain), .mute(mute), .mclk(mclk), .audio_l(al), .audio_r(ar));
    integer errs = 0;
    task check(input cond, input [8*60:1] msg);
        begin if (!cond) begin errs = errs + 1; $display("FAIL: %0s", msg); end else $display("PASS: %0s", msg); end
    endtask
    task negctl(input cond_that_must_be_false, input [8*60:1] msg);
        begin if (cond_that_must_be_false) begin errs = errs + 1; $display("FAIL: negative control not caught: %0s", msg); end else $display("PASS: negative control: %0s", msg); end
    endtask
    function near(input integer got, input integer expv, input integer tol);
        near = (got >= expv - tol) && (got <= expv + tol);
    endfunction
    // settle: three 48 kHz windows, then the host-side value
    task settle; begin repeat (4000) @(posedge clk); repeat (20) @(posedge mclk); end endtask
    integer nsamp = 0; integer pk = 0, i; real ph, w;
    always @(posedge clk) if (dut.fin) nsamp <= nsamp + 1;
    integer n0, n1;
    initial begin
        settle;
        check(al == 0 && ar == 0, "silence in, silence out");
        // FM only: 1000 / -2000, gain 1.0, scale 128
        fm_l = 1000; fm_r = -2000; settle;
        $display("fm only: L %0d (128000) R %0d (-256000)", al, ar);
        check(near(al, 128000, 100) && near(ar, -256000, 200), "FM L = 1000 x 128, R = -2000 x 128");
        negctl(near(al, 256000, 100), "the gain 2.0 result");
        // PCM only: 500 x 4.0 = 2000 on both channels
        fm_l = 0; fm_r = 0; pcm = 500; settle;
        $display("pcm only: L %0d R %0d (256000)", al, ar);
        check(near(al, 256000, 200) && near(ar, 256000, 200), "PCM 500 x 4 = 2000 x 128 on both channels");
        // mix
        fm_l = 1000; fm_r = 1000; pcm = 100; settle;
        check(near(al, 179200, 150) && near(ar, 179200, 150), "FM 1000 + PCM 100 x 4 = 1400 x 128");
        // gains: fm 0.5, pcm 1.0
        fm_gain = 8'h08; pcm_gain = 8'h10; fm_l = 2000; fm_r = -2000; pcm = 400; settle;
        check(near(al, (1000 + 400) * 128, 150) && near(ar, (-1000 + 400) * 128, 150), "gains 0.5 / 1.0 (4.4 fixed point)");
        negctl(near(al, (2000 + 400) * 128, 150), "gain ignored");
        fm_gain = 8'h10; pcm_gain = 8'h40;
        // saturation
        fm_l = 30000; fm_r = -30000; pcm = 8000; settle;           // L: 30000 + 32000 -> +32767;  R: -30000 + 32000 = +2000 (no clip: the PCM pulls it up)
        $display("saturation: L %0d (%0d) R %0d (%0d)", al, 32767 * 128, ar, 2000 * 128);
        check(near(al, 32767 * 128, 500), "a sum above +32767 saturates at +32767 x 128");
        check(near(ar, 2000 * 128, 200), "opposite signs add before the clip (no wrap)");
        negctl(al < 0, "a wrapped sum would be negative");
        fm_l = -30000; fm_r = -32768; pcm = -8000; settle;          // -62000 -> -32768 ; -64768 -> -32768
        $display("saturation: L %0d R %0d (%0d)", al, ar, -32768 * 128);
        check(near(al, -32768 * 128, 500) && near(ar, -32768 * 128, 500), "sums below -32768 saturate at -32768 x 128");
        // tone: a 1 kHz sine of amplitude 10000 on FM L at the YM2151's rate (55.93 kHz), measure the peak of the 48 kHz output
        fm_l = 0; fm_r = 0; pcm = 0; settle;
        n0 = nsamp;
        pk = 0; w = 6.283185307 * 1000.0;
        for (i = 0; i < 500000; i = i + 1) begin
            if (i % 858 == 0) begin ph = $itor(i) * 20.8333333e-9 * w; fm_l = $rtoi(10000.0 * $sin(ph)); end   // every 858 clk48 = 55.94 kHz
            @(posedge clk);
            if ($itor(al) > $itor(pk)) pk = al;
        end
        n1 = nsamp;
        $display("tone: peak %0d (expect %0d), samples %0d in %0d clk48 (expect %0d)", pk, 10000 * 128, n1 - n0, 500000, 500000 / 1000);
        check(near(pk, 10000 * 128, 40000), "1 kHz sine, amplitude 10000: peak 10000 x 128 within 3 %");
        check(n1 - n0 >= 499 && n1 - n0 <= 501, "one sample per 1000 clk48 (48 kHz)");
        negctl(near(pk, 5000 * 128, 40000), "half the level");
        // mute
        fm_l = 5000; fm_r = 5000; settle;
        check(near(al, 5000 * 128, 100), "level back before the mute");
        mute = 1; settle;
        check(al == 0 && ar == 0, "mute: the next samples are exactly 0");
        mute = 0; settle;
        check(near(al, 5000 * 128, 100), "unmuted");
        if (errs == 0) $display("TB_AUDIO PASS"); else $display("TB_AUDIO FAIL (%0d)", errs);
        $finish(errs != 0);
    end
    initial begin #400_000_000; $display("TB_AUDIO FAIL timeout"); $finish(1); end
endmodule
