// S17: the host half of the pad path with the base's own code (v0.3.6): a GIP input message of an Xbox One / Series pad -> xinput.cc -> hidpad.cc -> pad.cc (our pad_spec of
// lib/cps1.cc, default map) -> the register writes of one pad.poll. Every direction (8 + none) with every button, held together, and the sequences that press / release one
// while the other stays. Writes the writes and the expected machine inputs for sim/padchain/tb_pad_chain.v. usage: test_pad_chain <vectors out>
#include <stdio.h>
#include <string.h>
#include "desc.h"
#include "ctx.h"
#include "io.h"
#include "pad.h"
#include "xinput.h"
extern const CoreDesc cps1_desc;

struct Io : CoreIo {
    int n = 0; unsigned reg[8]; unsigned val[8];
    uint8_t rd(uint32_t) override { return 0; }
    void wr(uint32_t r, uint8_t v) override { if (n < 8) { reg[n] = r; val[n] = v; } n++; }
    void ddr_write(uint32_t, const void *, uint32_t) override { }
    void ddr_read(uint32_t, void *, uint32_t) override { }
    void rom_write(uint32_t, const void *, uint32_t) override { }
    void rom_read(uint32_t, void *, uint32_t) override { }
    void ram_write(uint32_t, const void *, uint32_t) override { }
    void ram_read(uint32_t, void *, uint32_t) override { }
    uint32_t now_ms() override { return 0; }
    void delay_ms(uint32_t) override { }
    void mode_reset(bool) override { }
    void stop(bool) override { }
    void delay_us(uint32_t) override { }
};

// GIP input message: byte 4 = sync/-/menu/view/A/B/X/Y (b2 start, b3 back, b4 A, b5 B, b6 X, b7 Y), byte 5 = dpad up/down/left/right (b0-3), LB b4, RB b5
struct Dir { const char *name; uint8_t dpad; int lx, ly; uint32_t j; };      // j: machine bits b0 right, 1 left, 2 down, 3 up
struct Btn { const char *name; uint8_t b4, b5; int bit; };                    // bit: machine bit of the default map (cps1.cc), -1: none
static const Dir dirs[] = {
    { "-", 0, 0, 0, 0 }, { "up", 1, 0, 0, 8 }, { "down", 2, 0, 0, 4 }, { "left", 4, 0, 0, 2 }, { "right", 8, 0, 0, 1 },
    { "up-left", 5, 0, 0, 10 }, { "up-right", 9, 0, 0, 9 }, { "down-left", 6, 0, 0, 6 }, { "down-right", 10, 0, 0, 5 },
    { "stick left", 0, -32000, 0, 2 }, { "stick right", 0, 32000, 0, 1 }, { "stick up", 0, 0, 32000, 8 }, { "stick down-right", 0, 32000, -32000, 5 },
};
static const Btn btns[] = {
    { "-", 0, 0, -1 }, { "X", 0x40, 0, 4 }, { "Y", 0x80, 0, 5 }, { "RB", 0, 0x20, 6 }, { "A", 0x10, 0, 7 }, { "B", 0x20, 0, 8 }, { "LB", 0, 0x10, 9 },
    { "X+Y", 0xC0, 0, -2 }, { "Start", 0x04, 0, 10 }, { "Back", 0x08, 0, 11 },
};

int main(int argc, char **argv)
{
    FILE *f = fopen(argc > 1 ? argv[1] : "pad_vectors.txt", "w");
    if (!f) return 2;
    static Io io;
    static CoreCtx c;
    c.desc = &cps1_desc; c.io = &io; c.settings = 0;
    int len; const uint8_t *d = xinput_descriptor(&len);
    int key = 0;
    if (!pad_attach(&key, "Xbox controller", 0x045E, 0x0B12, d, len)) { printf("FAIL: pad not attached\n"); return 1; }
    XiSession s; s.start(XI_GIP, 0, 0);
    int errs = 0, steps = 0; uint8_t seq = 0;
    unsigned lo = 0, hi = 0;
    auto step = [&](const Dir &dr, const Btn &b) {
        uint8_t m[18] = { 0x20, 0x00, ++seq, 0x0E };
        m[4] = b.b4; m[5] = (uint8_t)(b.b5 | dr.dpad);
        m[10] = (uint8_t)dr.lx; m[11] = (uint8_t)(dr.lx >> 8); m[12] = (uint8_t)dr.ly; m[13] = (uint8_t)(dr.ly >> 8);
        uint8_t rep[XI_REPORT_LEN];
        if (!s.data(m, 18, rep)) { printf("FAIL: no report\n"); errs++; return; }
        pad_report(&key, rep, XI_REPORT_LEN);
        io.n = 0;
        pad_pace(&c);
        uint32_t want = dr.j | (b.bit >= 0 ? 1u << b.bit : b.bit == -2 ? 0x30u : 0u);
        // a change writes both bytes, low first; no change writes nothing
        for (int i = 0; i < io.n && i < 8; i++) {
            if (io.reg[i] == c.desc->pad->reg[0]) lo = io.val[i];
            if (io.reg[i] == c.desc->pad->reg[0] + 1u) hi = io.val[i];
            fprintf(f, "W %03X %02X\n", io.reg[i], io.val[i]);
        }
        if (((hi << 8) | lo) != want) { printf("FAIL: %s + %s: word %04X want %04X\n", dr.name, b.name, (hi << 8) | lo, (unsigned)want); errs++; }
        // the machine's inputs, active low: joystick1[9:0], start 1, coin 1
        fprintf(f, "E %03X %X %X\n", (unsigned)(~want & 0x3FF), (want >> 10) & 1 ? 0 : 1, (want >> 11) & 1 ? 0 : 1);
        steps++;
    };
    // the first pace also writes the second player's zero word
    pad_pace(&c);
    for (int i = 0; i < io.n && i < 8; i++) fprintf(f, "W %03X %02X\n", io.reg[i], io.val[i]);
    for (const Dir &dr : dirs)
        for (const Btn &b : btns) {
            step(dr, btns[0]);      // direction held
            step(dr, b);            // + button
            step(dirs[0], b);       // direction let go, button held
            step(dr, b);            // direction again
            step(dr, btns[0]);      // button let go
        }
    fclose(f);
    printf("test_pad_chain: %d steps, %s\n", steps, errs ? "FAIL" : "PASS");
    return errs != 0;
}
