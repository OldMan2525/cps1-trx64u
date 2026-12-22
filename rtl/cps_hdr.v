// S8: the 64-byte .rom header (written by the app into the window 0x200-0x23F of cps_regs while the machine is held in reset) replayed into jtcps1_game's header port after the reset is released, byte
// by byte in order 0..63, one `ioctl_wr` pulse every 4 clk48 (docs/S0-analysis.md d, "timing trap": jtcps1_mmr.v:238 shifts the CPS-B configuration register chain (header bytes 8..39) on the RISING EDGE of
// cfg_we, which jtcps1_romcfg.v makes high for one clock after every ioctl_wr with `header` and 8 <= addr < 40; pulses closer than 2 clocks merge two bytes and the configuration is shifted wrong).
// Bytes 39 (pang3, bit 7) and 40 (joymode, bits 1:0) are decoded by jtcps1_header.v from the same pulses.
// The machine stays in reset (`rst_game`) until the last byte is in (+ 8 clocks for the register chain), so the 68000 never runs with a half-loaded configuration. The replay starts on the falling edge of
// `rst_req` (cps_clk's rst48: PLL unlocked / CTRL b0 hold) and is restarted from byte 0 if the request comes back. `done` is a level (set when a replay completed, cleared by the next reset request);
// `done_tgl` toggles at completion (an IRQ event for the app through cps_regs).
// The header RAM is 64 x 8 distributed RAM with the write port on cpu_clk (app), an asynchronous read port on cpu_clk (readback through cps_regs) and one on clk48 (replay). The app writes it only while the
// machine is held, so no clock-domain handshake is needed for the replay's read. Reset contents 0xFF (jtframe fills the header with 0xFF). Written for this project.
`timescale 1ns / 1ps
module cps_hdr (
    input  wire        clk,            // clk48
    input  wire        rst_req,        // rst48 of cps_clk (synchronous to clk): the machine is being held
    output wire        rst_game,       // reset of jtcps1_game: rst_req or a replay in progress
    // app side (cpu_clk)
    input  wire        cpu_clk,
    input  wire        we,
    input  wire [5:0]  waddr,
    input  wire [7:0]  wdata,
    input  wire [5:0]  raddr,
    output wire [7:0]  rdata,
    // jtcps1_game's header port
    output reg  [5:0]  ioctl_addr = 6'd0,
    output reg  [7:0]  ioctl_dout = 8'd0,
    output reg         ioctl_wr = 1'b0,
    output reg         header = 1'b0,
    // status
    output reg         busy = 1'b0,
    output reg         done = 1'b0,
    output reg         done_tgl = 1'b0
);
    (* ram_style = "distributed" *) reg [7:0] mem [0:63];
    integer i;
    initial for (i = 0; i < 64; i = i + 1) mem[i] = 8'hFF;
    always @(posedge cpu_clk) if (we) mem[waddr] <= wdata;
    assign rdata = mem[raddr];

    reg        rq_d = 1'b1;
    reg [5:0]  idx = 6'd0;
    reg [1:0]  ph = 2'd0;
    reg [3:0]  tail = 4'd0;
    reg        last = 1'b0;
    always @(posedge clk) begin
        rq_d <= rst_req;
        ioctl_wr <= 1'b0;
        if (rst_req) begin
            busy <= 1'b0; header <= 1'b0; done <= 1'b0; last <= 1'b0; idx <= 6'd0; ph <= 2'd0; tail <= 4'd0;
        end else if (rq_d && !busy && !done) begin       // the request just fell: start
            busy <= 1'b1; header <= 1'b1; idx <= 6'd0; ph <= 2'd0; last <= 1'b0; tail <= 4'd0;
        end else if (busy) begin
            if (!last) begin
                case (ph)
                    2'd0: begin ioctl_addr <= idx; ioctl_dout <= mem[idx]; end
                    2'd2: ioctl_wr <= 1'b1;
                    2'd3: begin idx <= idx + 6'd1; if (idx == 6'd63) last <= 1'b1; end
                    default: ;
                endcase
                ph <= ph + 2'd1;
            end else begin                               // let the last cfg_we and the register chain settle
                tail <= tail + 4'd1;
                if (tail == 4'd7) begin busy <= 1'b0; header <= 1'b0; done <= 1'b1; done_tgl <= ~done_tgl; end
            end
        end
    end
    assign rst_game = rst_req | busy | (rq_d & ~done);   // also the clock after the request fell, before busy is set
endmodule
