// S5: the idle raster the host's scaler and the A/V port's menu lock to, from the core's OWN 60 Hz register bit (notes/large-core-60hz-menu-recipe.md of rix-multicore-management,
// verified on hardware in Vectrex, Intellivision, Epoch Galaxy II, Defender, Atari ST ...). Not tied to the machine (the picture goes through the DDR2 frame buffer), never stops.
//   v60 = 1 (reset value of the register, NTSC):  501 x 263 dots of 4 sys_clk = 2004 x 263 = 527,052 sys_clk per frame (59.82 Hz), fewer than 288 lines: av_rgb runs the A/V port at 60 Hz
//   v60 = 0 (PAL 50):                               504 x 312 dots of 4 sys_clk = 2016 x 312 = 628,992 sys_clk per frame (50.12 Hz)
// 10 bit counters (9 bits truncate 518..520 to 6..7: the recipe's note). The bit comes from cpu_clk's register VMODE b0 of cps_regs through two flip-flops; the app's "Video system" op writes it
// together with picture_set_system (and nothing else: no C64_VIDEOFORMAT write). The same synchronised bit is `av_v60` (layer2_extra of the flat host copy: tied to 0 the A/V port starts at PAL 50,
// black and white on an NTSC 1702). Counters compare with >= so a change of the bit in mid-frame wraps at once instead of running to 1023.
// Written for this project from the recipe; the raster of st_core.v (atarist-trx64u-dev S18) and zxn_core.v.
//   pix_x / pix_y : layer 2's pix_x[9:0] / pix_y[8:0] (the host's scaler reads them; colour is 0)
//   av_hs / av_vs : for hosts that measure the A/V port from layer 2's av_hs / av_vs (a1200-derived copies): high during dot 0 / line 0. The neo-derived flat copy has no such ports (leave unconnected).
`timescale 1ns / 1ps
module cps_raster (
    input  wire       sys_clk,
    input  wire       vmode60,        // VMODE b0, cpu_clk domain (quasi static)
    output wire [9:0] pix_x,
    output wire [8:0] pix_y,
    output wire       av_hs,
    output wire       av_vs,
    output wire       av_v60
);
    (* ASYNC_REG = "TRUE" *) reg [1:0] v60_s = 2'b11;
    always @(posedge sys_clk) v60_s <= {v60_s[0], vmode60};
    reg [1:0] dph = 2'd0;
    reg [9:0] dx = 10'd0, dy = 10'd0;
    wire [9:0] dx_last = v60_s[1] ? 10'd500 : 10'd503;
    wire [9:0] dy_last = v60_s[1] ? 10'd262 : 10'd311;
    always @(posedge sys_clk) begin
        dph <= dph + 2'd1;
        if (dph == 2'd3) begin
            if (dx >= dx_last) begin
                dx <= 10'd0;
                dy <= (dy >= dy_last) ? 10'd0 : dy + 10'd1;
            end else dx <= dx + 10'd1;
        end
    end
    assign pix_x  = dx;
    assign pix_y  = dy[8:0];
    assign av_hs  = (dx == 10'd0);
    assign av_vs  = (dy == 10'd0);
    assign av_v60 = v60_s[1];
endmodule
