// S14: the debug probes of cps_mem (clk and ui_clk registers) into cpu_clk for the register window: a write of PR_SNAP asks for a snapshot; every word is then taken when two samples
// in a row (behind the synchroniser flip-flop) agree, so a counter that steps while it is sampled is never taken half old, half new. Counters and `last value` registers hold
// for many cpu_clk cycles; a word that never held still would keep `busy` up and its old value.
`timescale 1ns / 1ps
module cps_probe #(parameter integer N = 10) (
    input  wire              clk,       // cpu_clk
    input  wire              snap,      // one clock: take a new snapshot
    input  wire [N*32-1:0]   d,         // other clocks
    output reg  [N*32-1:0]   q = {N*32{1'b0}},
    output wire              busy
);
    (* ASYNC_REG = "TRUE" *) reg [N*32-1:0] a = {N*32{1'b0}}, b = {N*32{1'b0}};
    reg [N*32-1:0] c = {N*32{1'b0}};
    reg [N-1:0]    want = {N{1'b0}};
    assign busy = |want;
    integer i;
    always @(posedge clk) begin
        a <= d; b <= a; c <= b;
        for (i = 0; i < N; i = i + 1)
            if (want[i] && b[32*i +: 32] == c[32*i +: 32]) begin q[32*i +: 32] <= c[32*i +: 32]; want[i] <= 1'b0; end
        if (snap) want <= {N{1'b1}};
    end
endmodule
