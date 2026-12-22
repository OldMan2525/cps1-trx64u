// S6: the CPS-1's sound into the host's audio: jt51 (YM2151, stereo signed 16 bit, 55.93 kHz) + jt6295 (OKI MSM6295, mono signed 14 bit, 7.58 kHz, already scaled by the game's FX level)
// mixed as  L = sat16( fm_l x fm_gain + pcm x pcm_gain ),  R = sat16( fm_r x fm_gain + pcm x pcm_gain )  with the gains unsigned 4.4 fixed point (reset: fm 1.0 = 0x10, pcm 4.0 = 0x40: 14 bit PCM x 4
// is at the FM's 16 bit scale, docs/S0-analysis.md g; registers AUD_FM / AUD_PCM of cps_regs, tuned by ear), the mix averaged over 1000 clk48 (one 48 kHz sample, a box filter: kinder to the FM's 56 kHz
// steps and the OKI's 7.6 kHz steps than a plain hold), scaled by 128 into the host's 24 bit signed word (the scale of neo_audio.v: 16 bit x 128), handed to mclk by a toggle (stable for 1000 clocks, mclk
// reads it two clocks after the toggle). `mute` (held / reset) makes the next samples exactly 0. The 723 Hz / 4.1 kHz RC filters of the PCM channel (jtframe_rcmix upstream) are not here: a one-pole IIR later
// if the PCM is too harsh.
// Derived from cores/neogeo/trx/neo_audio.v of TRX64U-MultiCore v0.3.6 (Alex/Jondalar): the same sample strobe, toggle and mclk read; the mixer and the averaging are new. (Neo's circuit holds a sample, this one averages.)
// The average is acc x 8389 / 65536 = acc x 0.128009 (exact 128 / 1000 = 0.128: +0.007 %). Three multipliers 16 x 9 / 14 x 9 (DSP48, 3 of 111) and two 26 x 14 at the 48 kHz rate.
`timescale 1ns / 1ps
module cps_audio (
    input  wire               clk,           // the machine clock (48 MHz)
    input  wire signed [15:0] fm_l,
    input  wire signed [15:0] fm_r,
    input  wire signed [13:0] pcm,
    input  wire        [7:0]  fm_gain,       // 4.4 unsigned, clk48 domain (quasi static: cps_cfgsync)
    input  wire        [7:0]  pcm_gain,
    input  wire               mute,
    input  wire               mclk,
    output reg  signed [23:0] audio_l = 24'sd0,
    output reg  signed [23:0] audio_r = 24'sd0
);
    // ------------------------------------------------------------------ mixer, three register stages
    reg signed [24:0] pf_l = 25'sd0, pf_r = 25'sd0;          // 16 x 9 bit
    reg signed [22:0] pp = 23'sd0;                           // 14 x 9 bit
    reg signed [15:0] m_l = 16'sd0, m_r = 16'sd0;            // the saturated mix, one 16 bit sample per clock
    wire signed [8:0] fg = {1'b0, fm_gain};
    wire signed [8:0] pg = {1'b0, pcm_gain};
    wire signed [25:0] pf_lx = {{1{pf_l[24]}}, pf_l}, pf_rx = {{1{pf_r[24]}}, pf_r}, ppx = {{3{pp[22]}}, pp};          // sign-extended to the sum's width
    wire signed [25:0] sum_l = (pf_lx >>> 4) + (ppx >>> 4);
    wire signed [25:0] sum_r = (pf_rx >>> 4) + (ppx >>> 4);
    function signed [15:0] sat16(input signed [25:0] v);
        begin
            if (v > 26'sd32767) sat16 = 16'sh7FFF;
            else if (v < -26'sd32768) sat16 = 16'sh8000;
            else sat16 = v[15:0];
        end
    endfunction
    always @(posedge clk) begin
        pf_l <= fm_l * fg;
        pf_r <= fm_r * fg;
        pp   <= pcm * pg;
        m_l  <= sat16(sum_l);
        m_r  <= sat16(sum_r);
    end
    // ------------------------------------------------------------------ 48 kHz: average 1000 clocks, scale, hand to mclk
    reg [9:0]  cnt = 10'd0;
    reg signed [25:0] acc_l = 26'sd0, acc_r = 26'sd0;
    wire signed [25:0] acc_nl = acc_l + {{10{m_l[15]}}, m_l};
    wire signed [25:0] acc_nr = acc_r + {{10{m_r[15]}}, m_r};
    localparam signed [14:0] K = 15'sd8389;
    reg signed [40:0] prod_l = 41'sd0, prod_r = 41'sd0;
    reg               fin = 1'b0;
    reg signed [23:0] sl = 24'sd0, sr = 24'sd0;
    reg               tgl = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] t_s = 3'b000;
    always @(posedge clk) begin
        fin <= 1'b0;
        if (cnt == 10'd999) begin
            cnt <= 10'd0;
            prod_l <= acc_nl * K;
            prod_r <= acc_nr * K;
            acc_l <= 26'sd0; acc_r <= 26'sd0;
            fin <= 1'b1;
        end else begin
            cnt <= cnt + 10'd1;
            acc_l <= acc_nl; acc_r <= acc_nr;
        end
        if (fin) begin
            if (mute) begin sl <= 24'sd0; sr <= 24'sd0; end
            else begin sl <= prod_l[39:16]; sr <= prod_r[39:16]; end
            tgl <= ~tgl;
        end
    end
    always @(posedge mclk) begin
        t_s <= {t_s[1:0], tgl};
        if (t_s[2] != t_s[1]) begin
            audio_l <= sl;
            audio_r <= sr;
        end
    end
endmodule
