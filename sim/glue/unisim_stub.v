// Behavioural stand-ins of the Xilinx primitives the CPS-1 glue instantiates, for the iverilog benches only (never in a build).
// PLLE2_BASE checks its own parameters against the 7-series -1 limits (VCO 800-1600 MHz, PFD 19-450 MHz) and derives the output periods from them, so the bench
// proves the M / D / divider choice of cps_clk.v and not just the arithmetic in a comment.
`timescale 1ns / 1fs
module PLLE2_BASE #(
    parameter BANDWIDTH = "OPTIMIZED", parameter STARTUP_WAIT = "FALSE", parameter real CLKIN1_PERIOD = 10.0,
    parameter integer DIVCLK_DIVIDE = 1, parameter integer CLKFBOUT_MULT = 5, parameter real CLKFBOUT_PHASE = 0.0,
    parameter integer CLKOUT0_DIVIDE = 1, parameter real CLKOUT0_DUTY_CYCLE = 0.5, parameter real CLKOUT0_PHASE = 0.0,
    parameter integer CLKOUT1_DIVIDE = 1, parameter real CLKOUT1_DUTY_CYCLE = 0.5, parameter real CLKOUT1_PHASE = 0.0
) (
    input  CLKIN1, input CLKFBIN, output CLKFBOUT, output reg CLKOUT0 = 0, output reg CLKOUT1 = 0,
    output CLKOUT2, output CLKOUT3, output CLKOUT4, output CLKOUT5, output reg LOCKED = 0, input RST, input PWRDWN
);
    real fin, vco, pfd, f0, f1, p0, p1;
    initial begin
        fin = 1000.0 / CLKIN1_PERIOD;
        pfd = fin / DIVCLK_DIVIDE;
        vco = pfd * CLKFBOUT_MULT;
        f0 = vco / CLKOUT0_DIVIDE; f1 = vco / CLKOUT1_DIVIDE;
        p0 = 1000.0 / f0; p1 = 1000.0 / f1;
        $display("PLLE2_BASE stub: fin %f MHz, PFD %f, VCO %f, CLKOUT0 %f MHz, CLKOUT1 %f MHz", fin, pfd, vco, f0, f1);
        if (vco < 800.0 || vco > 1600.0) $display("PLLE2_BASE stub: ILLEGAL VCO");
        if (pfd < 19.0 || pfd > 450.0)  $display("PLLE2_BASE stub: ILLEGAL PFD");
        #2000 LOCKED = 1;
    end
    assign CLKFBOUT = CLKIN1, CLKOUT2 = 0, CLKOUT3 = 0, CLKOUT4 = 0, CLKOUT5 = 0;
    initial begin CLKOUT0 = 0; CLKOUT1 = 0; end
    always begin #(p0 / 2.0) CLKOUT0 = ~CLKOUT0; end
    always begin #(p1 / 2.0) CLKOUT1 = ~CLKOUT1; end
endmodule
module BUFG (input I, output O); assign O = I; endmodule
