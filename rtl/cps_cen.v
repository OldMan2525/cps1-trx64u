// S4: the clock enables jtcps1_game takes from its wrapper, all from the one 48.000 MHz machine clock (docs/S0-analysis.md e; cfg/mem.yaml `clocks:` of cores/cps1):
//   pxl_cen   8 MHz  (clk48 / 6)  the dot clock of the video timing (jtcps1_timing: hdump 0..511 -> 512 x 262, 59.636 Hz)
//   pxl2_cen 16 MHz  (clk48 / 3)  every pxl_cen coincides with one pxl2_cen (a plain mod-6 counter; jtframe_pxlcen would do the same with a phase input)
//   cen_fm   3.579545 MHz = 48 MHz x 105 / 1408 (3,579,545.45 Hz: +0.13 ppm; jtframe's generator picks 4808 / 64473, 0.02 ppm, same thing with a 21 bit counter), cen_fm2 half of it
//   cen_oki  1 MHz   (clk48 / 48)
// cen_fm / cen_fm2 / cen_oki are jtframe_gated_cen of the upstream (vendored from modules/jtframe/hdl/clocking, rtl/jtframe/hdl/clocking/jtframe_gated_cen.v): the same module, parameters and output order
// (cen[0] = the base frequency, cen[1] = half) as the wrapper jtframe generates; its debug frequency meter (jtframe_freqinfo) has no output here and is removed by synthesis.
// `busy` is 0: nothing gates the clock enables (no `gate:` list in mem.yaml; the machine's own waits are inside the game).
// Written for this project; the generator and the pixel enables follow jtframe.
`timescale 1ns / 1ps
module cps_cen (
    input  wire clk,        // clk48
    input  wire rst,        // rst48
    output wire pxl_cen,
    output wire pxl2_cen,
    output wire cen_fm,
    output wire cen_fm2,
    output wire cen_oki
);
    reg [2:0] c = 3'd0;
    always @(posedge clk) c <= (rst || c == 3'd5) ? 3'd0 : c + 3'd1;
    assign pxl_cen  = (c == 3'd0);
    assign pxl2_cen = (c == 3'd0) || (c == 3'd3);

    jtframe_gated_cen #(.W(2), .NUM(105), .DEN(1408), .MFREQ(48000)) u_fm (
        .rst(rst), .clk(clk), .busy(1'b0), .cen({cen_fm2, cen_fm}), .fave(), .fworst());
    jtframe_gated_cen #(.W(1), .NUM(1), .DEN(48), .MFREQ(48000)) u_oki (
        .rst(rst), .clk(clk), .busy(1'b0), .cen(cen_oki), .fave(), .fworst());
endmodule
