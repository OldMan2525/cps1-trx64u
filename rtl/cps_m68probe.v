// SPDX-License-Identifier: GPL-3.0-or-later
// S15: read-only probes of the 68000's bus (the cpu_tap of patches/cps1-trx.patch: jtcps1_main) and of the ram bus towards cps_mem, in the machine's clock. Cleared by the machine's reset.
// cps_probe takes the words into cpu_clk. Words (word i = q[32*i +: 32]; addresses are 68000 byte addresses):
//  0 last instruction fetch {5'd0, FC, A}      1 last data access {4'd0, RnW, FC, A}      2 the bus now {HALT, BGACK, DTACK, AS, RnW, FC, A} (1 = asserted)
//  3 time since the last DTACK, units of 256 clk48 (5.33 us, saturates)      4 VRAM reads asked on the ram bus      5 of them answered
//  6 address of the last one      7 {15'd0, answered, its data}
//  8 buses now: b0 main_cs, b1 main_ok, b2 ram_cs, b3 ram_ok, b4 ram_we, b5 ram bus is at VRAM, b6 at work RAM, b7 vram_cs (video DMA), b8 vram_ok, b9 machine in reset
//  9 instruction fetches (bus cycles with a program FC)      10 interrupt acknowledge cycles
`timescale 1ns / 1ps
module cps_m68probe (
    input  wire         clk,
    input  wire         rst,
    input  wire [29:0]  tap,            // {BGACKn, DTACKn, ASn, RnW, FC[2:0], A[23:1]}
    input  wire         halt,
    input  wire         main_cs, main_ok, ram_cs, ram_ok, ram_we, vram_cs, vram_ok,
    input  wire [20:1]  ram_addr,
    input  wire [15:0]  ram_data,
    output wire [11*32-1:0] q
);
    wire [23:0] a = {tap[22:0], 1'b0};
    wire [2:0]  fc = tap[25:23];
    wire        rnw = tap[26], as = ~tap[27], dtack = ~tap[28], bgack = ~tap[29];
    wire        vsel = ram_cs && (ram_addr[20:18] == 3'b000);
    wire        wsel = ram_cs && (ram_addr[20:19] == 2'b11);
    wire        ramv = vsel && !ram_we;
    reg        as_d = 1'b0, ramv_d = 1'b0, waiting = 1'b0, answered = 1'b0;
    reg [20:1] ra = 20'd0;
    reg [31:0] pc = 32'd0, da = 32'd0, live = 32'd0, idle = 32'd0, nreq = 32'd0, nans = 32'd0, va = 32'd0, buses = 32'd0, nf = 32'd0, ni = 32'd0;
    reg [15:0] vd = 16'd0;
    reg [7:0]  pre = 8'd0;
    wire       start = as && !as_d;
    wire       vreq = ramv && (!ramv_d || ra != ram_addr);
    always @(posedge clk) begin
        live <= {halt, bgack, dtack, as, rnw, fc, a};
        buses <= {22'd0, rst, vram_ok, vram_cs, wsel, vsel, ram_we, ram_ok, ram_cs, main_ok, main_cs};
        if (rst) begin
            as_d <= 1'b0; ramv_d <= 1'b0; waiting <= 1'b0; answered <= 1'b0;
            pc <= 32'd0; da <= 32'd0; idle <= 32'd0; pre <= 8'd0; nreq <= 32'd0; nans <= 32'd0; va <= 32'd0; vd <= 16'd0; nf <= 32'd0; ni <= 32'd0;
        end else begin
            as_d <= as; ramv_d <= ramv; ra <= ram_addr;
            if (start) begin
                if (fc[1:0] == 2'b10) begin pc <= {5'd0, fc, a}; nf <= nf + 1'd1; end
                else if (fc == 3'd7) ni <= ni + 1'd1;
                else da <= {4'd0, rnw, fc, a};
            end
            if (dtack) begin idle <= 32'd0; pre <= 8'd0; end
            else begin
                pre <= pre + 1'd1;
                if (pre == 8'hFF && idle != 32'hFFFFFFFF) idle <= idle + 1'd1;
            end
            if (vreq) begin nreq <= nreq + 1'd1; va <= {8'd0, a}; waiting <= 1'b1; answered <= 1'b0; end
            else if (!ramv) waiting <= 1'b0;
            else if (waiting && ram_ok) begin nans <= nans + 1'd1; vd <= ram_data; waiting <= 1'b0; answered <= 1'b1; end
        end
    end
    assign q = {ni, nf, buses, {15'd0, answered, vd}, va, nans, nreq, idle, live, da, pc};
endmodule
