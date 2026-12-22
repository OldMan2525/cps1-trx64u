// SPDX-License-Identifier: GPL-3.0-or-later
// S12b: scroll graphics prefetcher ("run-ahead shadow" of jtcps1_scroll / jtcps1_tilemap). The scroll engine has one line for ~90 tiles and
// reads their graphics one after the other: it tolerates ~8 clk48 per read, a DDR2 miss is 20-50. This walker repeats only the ADDRESS
// part of the engine (tile buffer -> code / attribute -> CPS-B bank mapper -> gfx address; upstream jtcps1_tilemap.v, Jose Tejada Gomez,
// GPL-3), about 7 clocks a tile, starting at HS, ~500 clocks before the engine does, and hands one 16-byte line per tile to the scr cache
// as a prefetch. The tile buffer is a copy of jtcps1_dma's, written by the tap of patches/cps1-trx.patch. It only fills a cache: a wrong or
// missed prefetch costs time, never data. Every tile row of every layer lies inside one 16-byte line (8x8: 4 bytes, 16x16: 8, 32x32: 16).
`timescale 1ns / 1ps
module cps_scr_shadow (
    input  wire         clk,            // the game's `clk`
    input  wire         rst,            // the machine's reset
    input  wire [175:0] tap,            // jtcps1_game.scr_tap
    output reg          pf_v = 1'b0,    // a line of the gfx region wanted: held until pf_ack
    output reg  [18:0]  pf_line = 19'd0,// scr_addr[22:4]
    input  wire         pf_ack
);
    wire [2:0]  active;
    wire        wr, wr_bank, VB, preVB, HS, flip;
    wire [7:0]  wr_cnt;
    wire [15:0] wr_din, hpos1, hpos2, hpos3, vpos1, vpos2, vpos3, bank_offset, bank_mask;
    wire [8:0]  vrender;
    wire [5:0]  game;
    assign {active, wr, wr_bank, wr_cnt, wr_din, vrender, VB, preVB, HS, flip, hpos1, hpos2, hpos3, vpos1, vpos2, vpos3, game, bank_offset, bank_mask} = tap;

    // ---- the copy of the tile buffer {bank, address}
    reg [15:0] tmem [0:511];
    reg [15:0] q = 16'd0;
    reg [7:0]  ra = 8'd0;
    integer i;
    // synthesis translate_off
    initial for (i = 0; i < 512; i = i + 1) tmem[i] = 16'd0;
    // synthesis translate_on
    wire rd_bank = !ra[7] ? active[0] : (ra <= 8'd225 ? active[1] : active[2]);
    always @(posedge clk) begin
        if (wr) tmem[{wr_bank, wr_cnt}] <= wr_din;
        q <= tmem[{rd_bank, ra}];
    end

    // ---- the walker
    reg [2:0]  step = 3'd0;
    reg [1:0]  layer = 2'd0;
    reg        run = 1'b0, hs_d = 1'b0;
    reg [2:0]  dly = 3'd0;
    reg [5:0]  left = 6'd0;
    reg [7:0]  ta = 8'd0;
    reg [15:0] code = 16'd0;
    reg        vflip = 1'b0, hflip = 1'b0;

    wire [15:0] vpos = layer == 2'd0 ? vpos1 : layer == 2'd1 ? vpos2 : vpos3;
    wire [10:0] vn = vpos[10:0] + {2'd0, vrender ^ {1'b0, {8{flip}}}};
    wire [19:0] pre = layer == 2'd0 ? {1'b0, code, vn[2:0] ^ {3{vflip}}} :
                      layer == 2'd1 ? {code, vn[3:0] ^ {4{vflip}}} : {code[13:0], vn[4:0] ^ {5{vflip}}, hflip};
    wire [3:0] offset, mask;
    jtcps1_gfx_mappers u_mapper (
        .clk(clk), .rst(rst), .game(game), .bank_offset(bank_offset), .bank_mask(bank_mask),
        .layer({1'b0, layer} + 3'd1), .cin(code[15:6]), .offset(offset), .mask(mask), .unmapped()
    );
    wire [19:0] gfx = {offset, 16'h0} | ({mask, 16'hFFFF} & pre);

    // first buffer index and tiles of a layer (the engine draws until buf_addr 447: at most 50 / 26 / 14 tiles)
    wire [1:0] nl = layer + 2'd1;
    always @(posedge clk) begin
        hs_d <= HS;
        if (rst) begin
            run <= 1'b0; pf_v <= 1'b0; dly <= 3'd0;
        end else if (HS && !hs_d) begin                        // vrender has just advanced and the DMA's bank of this line is complete
            run <= 1'b0; pf_v <= 1'b0; dly <= 3'd7;
        end else if (dly != 3'd0) begin
            dly <= dly - 3'd1;
            // S17: the blank test 7 clocks after HS: at HS itself preVB still belongs to the line before, so the frame's first rendered line was never prefetched
            if (dly == 3'd1) begin run <= !(VB && preVB); step <= 3'd0; layer <= 2'd0; ta <= 8'd0; left <= 6'd50; end
        end else if (run) begin
            case (step)
                3'd0: begin ra <= ta; step <= 3'd1; end
                3'd1: begin ra <= {ta[7:1], 1'b1}; step <= 3'd2; end
                3'd2: begin code <= q; step <= 3'd3; end
                3'd3: begin hflip <= q[5]; vflip <= q[6]; step <= 3'd4; end    // mapper: 1st stage
                3'd4: step <= 3'd5;                                            // mapper: 2nd stage
                3'd5: begin pf_line <= gfx[19:1]; pf_v <= 1'b1; step <= 3'd6; end
                default: if (pf_ack) begin
                    pf_v <= 1'b0; step <= 3'd0; ta <= ta + 8'd2; left <= left - 6'd1;
                    if (left == 6'd1) begin
                        layer <= nl;
                        if (layer == 2'd0) begin ta <= 8'h80 + {1'b0, hpos2[9:4], 1'b0}; left <= 6'd26; end
                        else if (layer == 2'd1) begin ta <= 8'd226; left <= 6'd14; end
                        else run <= 1'b0;
                    end
                end
            endcase
        end
    end
endmodule
