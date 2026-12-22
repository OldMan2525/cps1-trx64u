// S7: the host's controllers into jtcps1_game's cabinet inputs: both C64 joystick ports (up, down, left, right, fire = button 1), the C64 keyboard (the buttons and switches a one-button stick has not)
// and the application's USB pads (`app1` / `app2`: the registers PAD1 / PAD2 of cps_regs, 16 bit words in the machine's own layout), OR-ed. The outputs are what the game takes, ACTIVE LOW (jtframe: 0 = pressed;
// jtcps1_main.v:339-370 forwards joystick1/2[7:0] and cab_1p / coin / service straight into the C-board's input ports, which are active low like the real board).
// Derived from cores/neogeo/trx/neo_pad.v of TRX64U-MultiCore v0.3.6 (Alex/Jondalar): the same synchronisers and key indices; the CPS-1 layout and keys are new.
// The machine's word (also the PAD1 / PAD2 bit layout, the app's pad_names order): b0 right, b1 left, b2 down, b3 up, b4 button 1, b5 button 2, b6 button 3, b7 button 4, b8 button 5, b9 button 6,
// b10 Start, b11 Coin, b12 Service (b15:13 unused). Buttons 1-3 are the punches / the three-button games' buttons (SF2: LP MP HP), 4-6 the kicks (LK MK HK); a 2- or 3-button game uses the first ones.
//   player 1: port 1 (a stick: fire = button 1);  button 2 = SPACE, 3 = Z, 4 = X, 5 = C, 6 = V,  Start = F1, Coin = F5, Service = F3
//   player 2: port 2;                              button 2 = RIGHT SHIFT, 3 = /, 4 = ",", 5 = ".", 6 = ":",  Start = F7, Coin = "+", Service = "="
//   (the Service key of either player is the machine's single service input; there is no tilt: jtcps1_game ties it)
// The C64 key indices are those of cores/neogeo/trx/neo_pad.v / nes_pad.v / zxn_keys.v (host-app/software/io/c64/keyboard_c64.cc keymap_normal; keys[col*8 + row]).
// The host's joystick and keys come from cpu_clk, the application's words are quasi static: two flip-flops each, as neo_pad. The port swap (PADCFG b0) exchanges the two sticks only; the app's pads do not
// move (the first pad plugged is player 1).
`timescale 1ns / 1ps
module cps_pad (
    input  wire        clk,                 // the machine clock (48 MHz)
    input  wire [4:0]  joy1,                // the host's joystick 1: [0] up, [1] down, [2] left, [3] right, [4] fire (1 = pressed), cpu_clk
    input  wire [4:0]  joy2,
    input  wire [63:0] keys,                // the C64 matrix, keys[col*8 + row] = 1 while that key is down
    input  wire        swap,                // the ports exchanged
    input  wire [15:0] app1,                // the application's USB pads, the machine's word (above), cpu_clk
    input  wire [15:0] app2,
    output reg  [9:0]  joystick1 = 10'h3FF, // active low: b0 right, 1 left, 2 down, 3 up, 4..9 buttons 1..6
    output reg  [9:0]  joystick2 = 10'h3FF,
    output reg  [3:0]  cab_1p = 4'hF,       // active low: [0] player 1 Start, [1] player 2 Start ([3:2] not used by CPS-1: inactive)
    output reg  [3:0]  coin = 4'hF,         // active low: [0] coin 1, [1] coin 2
    output reg         service = 1'b1       // active low
);
    localparam integer K_F7 = 3, K_F1 = 4, K_F3 = 5, K_F5 = 6, K_C = 20, K_Z = 12, K_X = 23, K_V = 31, K_PLUS = 40, K_PERIOD = 44, K_COLON = 45, K_COMMA = 47,
                       K_EQ = 53, K_RSHIFT = 52, K_SLASH = 55, K_SPACE = 60;
    (* ASYNC_REG = "TRUE" *) reg [4:0]  j1_s1 = 5'd0, j1_s2 = 5'd0, j2_s1 = 5'd0, j2_s2 = 5'd0;
    (* ASYNC_REG = "TRUE" *) reg [15:0] k_s1 = 16'd0, k_s2 = 16'd0;
    (* ASYNC_REG = "TRUE" *) reg [15:0] a1_s1 = 16'd0, a1_s2 = 16'd0, a2_s1 = 16'd0, a2_s2 = 16'd0;
    // player 1: b2 SPACE, b3 Z, b4 X, b5 C, b6 V, start F1, coin F5, service F3
    wire [7:0]  k1_raw = {keys[K_F3], keys[K_F5], keys[K_F1], keys[K_V], keys[K_C], keys[K_X], keys[K_Z], keys[K_SPACE]};
    // player 2: b2 RSHIFT, b3 /, b4 ",", b5 ".", b6 ":", start F7, coin +, service =
    wire [7:0]  k2_raw = {keys[K_EQ], keys[K_PLUS], keys[K_F7], keys[K_COLON], keys[K_PERIOD], keys[K_COMMA], keys[K_SLASH], keys[K_RSHIFT]};
    always @(posedge clk) begin
        j1_s1 <= swap ? joy2 : joy1;  j1_s2 <= j1_s1;
        j2_s1 <= swap ? joy1 : joy2;  j2_s2 <= j2_s1;
        k_s1  <= {k2_raw, k1_raw};    k_s2  <= k_s1;
        a1_s1 <= app1;                a1_s2 <= a1_s1;
        a2_s1 <= app2;                a2_s2 <= a2_s1;
    end
    wire [7:0] k1 = k_s2[7:0], k2 = k_s2[15:8];       // [0] b2, [1] b3, [2] b4, [3] b5, [4] b6, [5] start, [6] coin, [7] service
    // joy: [0] up, [1] down, [2] left, [3] right, [4] fire
    wire [12:0] w1 = {k1[7], k1[6], k1[5], k1[4:0], j1_s2[4], j1_s2[0], j1_s2[1], j1_s2[2], j1_s2[3]} | a1_s2[12:0];
    wire [12:0] w2 = {k2[7], k2[6], k2[5], k2[4:0], j2_s2[4], j2_s2[0], j2_s2[1], j2_s2[2], j2_s2[3]} | a2_s2[12:0];
    // w: [0] right, [1] left, [2] down, [3] up, [4] b1, [5..9] b2..b6, [10] start, [11] coin, [12] service
    always @(posedge clk) begin
        joystick1 <= ~w1[9:0];
        joystick2 <= ~w2[9:0];
        cab_1p    <= {2'b11, ~w2[10], ~w1[10]};
        coin      <= {2'b11, ~w2[11], ~w1[11]};
        service   <= ~(w1[12] | w2[12]);
    end
endmodule
