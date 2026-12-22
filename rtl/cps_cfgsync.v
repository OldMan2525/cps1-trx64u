// S8: quasi static settings from cpu_clk (the registers) into the machine's clock (clk48), the "two samples in a row agree" filter of neo_pixw.v's fb_base / fb_stride: the value changes only when two
// consecutive samples are equal, so a multi-bit word that changes while it is sampled is never taken half old, half new. Written for this project (the filter is Alex's, neo_pixw.v of v0.3.6).
`timescale 1ns / 1ps
module cps_cfgsync #(parameter integer W = 8, parameter [W-1:0] INIT = {W{1'b0}}) (
    input  wire         clk,        // destination clock
    input  wire [W-1:0] d,          // source (quasi static)
    output reg  [W-1:0] q = INIT
);
    (* ASYNC_REG = "TRUE" *) reg [W-1:0] a = INIT, b = INIT;
    always @(posedge clk) begin
        a <= d; b <= a;
        if (a == b) q <= b;
    end
endmodule
