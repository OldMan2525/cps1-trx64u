// S4: the machine's clocks for the CPS-1 core, from the host's 100 MHz cpu_clk: one PLLE2_BASE, VCO 960 MHz (100 / 5 x 48; PFD 20 MHz, inside the -1 part's 19-450 MHz,
// VCO inside 800-1600 MHz), CLKOUT0 / 20 = 48.000 MHz (clk48: the machine: 68000, Z80, YM2151, video, the DDR2 bridge's machine side) and CLKOUT1 / 10 = 96.000 MHz (clk96: not used
// by the machine yet; S3 decides whether the video / RAM glue `clk` of jtcps1_game moves to it). Both exact, from the same VCO, so they stay synchronous to each other.
// Derived from cores/neogeo/trx/neo_clk48.v of TRX64U-MultiCore v0.3.6 (Alex/Jondalar): the same 960 MHz VCO and /20, as a PLLE2 instead of the Neo Geo's fifth MMCM (the host uses
// 4 MMCM + 2 PLL of the XC7A50T's 5 + 5: notes/core-porting-lessons.md "A free PLL for a large core's own clocks").
// Resets: rst48 / rst96 are high while the PLL is unlocked or `ext_rst` is high (asynchronous assertion, from cpu_clk's register), and fall synchronously, 32 clocks after the clock
// is stable (the flip-flops of the machine's reset tree are reset together). The instance is named pll_cps: cps_timing.tcl finds its clocks by that name.
`timescale 1ns / 1ps
module cps_clk (
    input  wire cpu_clk,                 // 100 MHz
    input  wire ext_rst,                 // 1 = hold the machine in reset (CTRL b0 of cps_regs, cpu_clk domain; asserted asynchronously, released by the synchroniser)
    output wire clk48,
    output wire clk96,
    output wire locked,
    output wire rst48,                   // active high, synchronous to clk48
    output wire rst96                    // active high, synchronous to clk96
);
    wire fb, o0, o1, fbb;
    PLLE2_BASE #(
        .BANDWIDTH("OPTIMIZED"), .STARTUP_WAIT("FALSE"),
        .CLKIN1_PERIOD(10.0), .DIVCLK_DIVIDE(5), .CLKFBOUT_MULT(48), .CLKFBOUT_PHASE(0.0),
        .CLKOUT0_DIVIDE(20), .CLKOUT0_DUTY_CYCLE(0.5), .CLKOUT0_PHASE(0.0),
        .CLKOUT1_DIVIDE(10), .CLKOUT1_DUTY_CYCLE(0.5), .CLKOUT1_PHASE(0.0)
    ) pll_cps (
        .CLKIN1(cpu_clk), .CLKFBIN(fbb), .CLKFBOUT(fb), .CLKOUT0(o0), .CLKOUT1(o1),
        .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
        .LOCKED(locked), .RST(1'b0), .PWRDWN(1'b0)
    );
    BUFG bg_fb (.I(fb), .O(fbb));        // feedback through a global buffer: the outputs' phase is aligned to cpu_clk's
    BUFG bg48 (.I(o0), .O(clk48));
    BUFG bg96 (.I(o1), .O(clk96));

    wire arst = ~locked | ext_rst;
    // synchroniser + hold, one per clock
    (* ASYNC_REG = "TRUE" *) reg [1:0] s48 = 2'b11, s96 = 2'b11;
    reg [4:0] h48 = 5'd0, h96 = 5'd0;
    reg       r48 = 1'b1, r96 = 1'b1;
    always @(posedge clk48 or posedge arst) begin
        if (arst) begin s48 <= 2'b11; h48 <= 5'd0; r48 <= 1'b1; end
        else begin
            s48 <= {s48[0], 1'b0};
            if (!s48[1]) begin
                if (h48 == 5'd31) r48 <= 1'b0; else h48 <= h48 + 5'd1;
            end
        end
    end
    always @(posedge clk96 or posedge arst) begin
        if (arst) begin s96 <= 2'b11; h96 <= 5'd0; r96 <= 1'b1; end
        else begin
            s96 <= {s96[0], 1'b0};
            if (!s96[1]) begin
                if (h96 == 5'd31) r96 <= 1'b0; else h96 <= h96 + 5'd1;
            end
        end
    end
    assign rst48 = r48;
    assign rst96 = r96;
endmodule
