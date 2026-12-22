// S13: the debug dump writer (app/lib/cps1dump.cc) against a model of the registers, the DDR2 and the file system: layout round trip, the choice of the medium, registers that point
// outside the window, a medium that fails. With arguments it also writes the dump, the .rom and the VRAM image of the same synthetic data for a check of scripts/s13.sh.
#include <vector>
#include <string>
#include <stdio.h>
#include "check.h"
#include "fakes.h"
#include "cps1_regs.h"
#include "cps1load.h"
#include "cps1dump.h"

struct DumpIo : FakeIo {
    DumpIo() { ddr.assign(0x01000000, 0); }
    int snaps = 0;
    int echo_bad = 0;                  // 1: the model drops the partial writes; 2: the core never answers
    void echo(uint8_t seed)
    {
        uint8_t exp[32], line[32];
        cps_echo_expect(seed, exp);
        const uint32_t at = cps_rd32(this, CPS_VRAM_BASE) - CPS_DDR_BASE + CPS_ECHO_OFS;
        memcpy(line, exp, 32);
        if (echo_bad == 1) for (int i = 0; i < 8; i++) { line[16 + 2 * i] = (uint8_t)(0xB0 + i); line[17 + 2 * i] = seed; }
        memcpy(&ddr[at], line, 32);
        const uint32_t st = echo_bad == 2 ? 0 : 0x01 | 0x10 | 0x40 | (echo_bad ? 0 : 0xA0) | (uint32_t)seed << 8;
        for (int i = 0; i < 4; i++) regs[CPS_ECHO + i] = (uint8_t)(st >> (8 * i));
        memcpy(&regs[CPS_ECHO_RES], line, 32);
        memcpy(&regs[CPS_ECHO_RES + 32], line, 32);
    }
    // outside the application's window (the dump's alt sections): a pattern made of the address
    virtual void ddr_read(uint32_t off, void *p, uint32_t n)
    {
        if (off < ddr.size()) { FakeIo::ddr_read(off, p, n); return; }
        for (uint32_t i = 0; i < n; i++) ((uint8_t *)p)[i] = (uint8_t)((CPS_DDR_BASE + off + i) >> 12);
    }
    void wr(uint32_t reg, uint8_t v) { if (reg == CPS_PR_SNAP) { snaps++; return; } if (reg == CPS_ECHO) { echo(v); return; } FakeIo::wr(reg, v); }   // PR_SNAP reads 0: done at once
};
struct Rig {
    DumpIo io; FakeFs fs; CoreCtx c;
    Rig() { memset((void *)&c, 0, sizeof(c)); c.io = &io; c.fs = &fs; }
};

static uint32_t get32(const std::vector<uint8_t> &f, size_t o) { return f[o] | f[o + 1] << 8 | f[o + 2] << 16 | (uint32_t)f[o + 3] << 24; }
static void fill(std::vector<uint8_t> &v, size_t at, size_t n, uint32_t seed)
{
    uint32_t x = seed * 2654435761u + 1;
    for (size_t i = 0; i < n; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; v[at + i] = (uint8_t)x; }
}
static void put_file(const char *p, const uint8_t *d, size_t n)
{
    FILE *f = fopen(p, "wb");
    if (!f || fwrite(d, 1, n, f) != n) { printf("FAIL cannot write %s\n", p); g_fails++; }
    if (f) fclose(f);
}

int main(int argc, char **argv)
{
    const uint32_t gfx_off = 0x90000;
    Rig r;
    fill(r.io.ddr, CPS_W_VRAM, CPS_DUMP_VRAM, 1);
    for (int b = 0; b < 4; b++) fill(r.io.ddr, CPS_W_FB + b * CPS_FB_STRIDE_B, CPS_DUMP_FB, 10 + b);
    fill(r.io.ddr, CPS_W_ROM, 0x100000, 3);
    cps_wr32(&r.io, CPS_ROM_BASE, CPS_DDR_BASE + CPS_W_ROM);
    cps_wr32(&r.io, CPS_GFX_OFF, gfx_off);
    cps_wr32(&r.io, CPS_VRAM_BASE, CPS_DDR_BASE + CPS_W_VRAM);
    cps_wr32(&r.io, CPS_FB_BASE, CPS_DDR_BASE + CPS_W_FB);
    cps_wr32(&r.io, CPS_FB_STRIDE, CPS_FB_STRIDE_B);
    r.io.regs[CPS_FB_LATEST] = 0x82;
    r.io.regs[CPS_STATUS] = 0x6C;
    for (int i = 0; i < 64; i++) r.io.regs[CPS_HDR + i] = (uint8_t)(0xA0 + i);
    r.fs.put("/usb0/cps1dump.bin", std::vector<uint8_t>(2000000, 0x55));          // an older, longer dump: replaced

    char path[64], msg[200] = "";
    uint32_t bytes = 0;
    CHECK_EQ(cps_vram_marker(&r.c, msg, sizeof(msg)), 0);
    CHECK_EQ(get32(r.io.ddr, CPS_W_VRAM + CPS_MARKER_OFS + 4 * 4095), CPS_MARKER_WORD(4095));
    const uint32_t t0 = r.io.now_ms();
    int rc = cps_dump(&r.c, path, sizeof(path), &bytes, msg, sizeof(msg));
    CHECK_EQ(rc, 0);
    if (rc) { printf("  %s\n", msg); return 1; }
    CHECK(!strcmp(path, "/usb0/cps1dump.bin"));
    CHECK_EQ(r.fs.open_files, 0);
    std::vector<uint8_t> f = r.fs.files["/usb0/cps1dump.bin"];
    CHECK_EQ(f.size(), bytes);
    CHECK_EQ(bytes, CPS_DUMP_HDR + 2 * CPS_DUMP_REGS + 2 * CPS_DUMP_VRAM + CPS_DUMP_FB + CPS_DUMP_VEC + CPS_DUMP_GFX + CPS_DUMP_ALT_N * CPS_DUMP_ALT);
    CHECK(!memcmp(f.data(), "CPS1DUMP", 8));
    CHECK_EQ(get32(f, 8), CPS_DUMP_VERSION);
    CHECK_EQ(get32(f, 12), CPS_DUMP_HDR);
    CHECK_EQ(get32(f, 16), bytes);
    CHECK_EQ(get32(f, 20), 12u);
    CHECK_EQ(get32(f, 32 + 10 * CPS_DUMP_ENTRY + 12), 0u);      // no echo test yet: empty sections
    CHECK_EQ(get32(f, 32 + 11 * CPS_DUMP_ENTRY + 12), 0u);
    CHECK_EQ(get32(f, 24), CPS_DUMP_F_FB_VALID | CPS_DUMP_F_MARKER);
    CHECK_EQ(r.io.snaps, 2);
    CHECK(r.io.now_ms() - t0 >= CPS_DUMP_VRAM_GAP_MS);
    const char *names[10] = { "regs", "vram", "vram2", "fb", "vec", "gfx", "alt0", "alt1", "alt2", "regs2" };
    uint32_t off[10], size[10], ddr[10], aux[10];
    for (int i = 0; i < 10; i++) {
        const size_t e = 32 + i * CPS_DUMP_ENTRY;
        CHECK(!strncmp((const char *)&f[e], names[i], 8));
        off[i] = get32(f, e + 8); size[i] = get32(f, e + 12); ddr[i] = get32(f, e + 16); aux[i] = get32(f, e + 20);
        CHECK(off[i] + (uint64_t)size[i] <= f.size());
    }
    CHECK(!memcmp(&f[off[0]], r.io.regs, CPS_DUMP_REGS));
    CHECK_EQ(f[off[0] + CPS_HDR + 63], 0xA0 + 63);
    CHECK(!memcmp(&f[off[9]], r.io.regs, CPS_DUMP_REGS));
    CHECK(!memcmp(&f[off[1]], &r.io.ddr[CPS_W_VRAM], CPS_DUMP_VRAM));
    CHECK(!memcmp(&f[off[2]], &r.io.ddr[CPS_W_VRAM], CPS_DUMP_VRAM));
    CHECK(aux[1] != 0);
    CHECK(aux[2] >= CPS_DUMP_VRAM_GAP_MS);
    CHECK(!memcmp(&f[off[3]], &r.io.ddr[CPS_W_FB + 2 * CPS_FB_STRIDE_B], CPS_DUMP_FB));
    CHECK_EQ(ddr[3], 0x01D80000u);
    CHECK_EQ(aux[3], 2u);
    CHECK(!memcmp(&f[off[4]], &r.io.ddr[CPS_W_ROM], CPS_DUMP_VEC));
    CHECK(!memcmp(&f[off[5]], &r.io.ddr[CPS_W_ROM + gfx_off], CPS_DUMP_GFX));
    CHECK_EQ(aux[5], gfx_off);
    CHECK_EQ(ddr[6], 0x02100000u); CHECK_EQ(ddr[7], 0x02000000u); CHECK_EQ(ddr[8], 0x00800000u);
    for (int i = 6; i < 9; i++) CHECK_EQ(f[off[i] + 0x1000], (uint8_t)((ddr[i] + 0x1000) >> 12));
    if (argc > 3) {                                                                // for scripts/s13.sh: the .rom whose payload the DDR2 holds, the VRAM image
        std::vector<uint8_t> rom(64, 0xFF);
        rom.insert(rom.end(), &r.io.ddr[CPS_W_ROM], &r.io.ddr[CPS_W_ROM] + 0x100000);
        rom[4] = (gfx_off >> 10) & 255; rom[5] = gfx_off >> 18;
        put_file(argv[1], f.data(), f.size());
        put_file(argv[2], rom.data(), rom.size());
        put_file(argv[3], &r.io.ddr[CPS_W_VRAM], CPS_DUMP_VRAM);
    }

    // nothing loaded: garbage registers must not make it read outside the window
    {
        Rig z;
        cps_wr32(&z.io, CPS_FB_BASE, 0xFFFFF000u);
        CHECK_EQ(cps_dump(&z.c, path, sizeof(path), &bytes, msg, sizeof(msg)), 0);
        std::vector<uint8_t> g = z.fs.files["/usb0/cps1dump.bin"];
        CHECK_EQ(get32(g, 24), CPS_DUMP_F_BAD_FB | CPS_DUMP_F_BAD_VRAM | CPS_DUMP_F_BAD_ROM | CPS_DUMP_F_MARKER);   // the marker test of above
        CHECK_EQ(get32(g, 32 + 4 * CPS_DUMP_ENTRY + 12), 0u);
        CHECK_EQ(g.size(), bytes);
    }
    // the echo test: good, partial writes lost, no answer; the records and the snapshot end up in the dump
    {
        Rig z;
        cps_wr32(&z.io, CPS_VRAM_BASE, CPS_DDR_BASE + CPS_W_VRAM);
        cps_echo_snapshot(&z.io);
        CHECK_EQ(cps_echo_run(&z.c, msg, sizeof(msg)), 0);
        CHECK(!strcmp(msg, "Echo: full wr OK, part wr OK, e rd OK, c rd OK, app rd OK"));
        z.io.echo_bad = 1;
        CHECK_EQ(cps_echo_run(&z.c, msg, sizeof(msg)), 1);
        CHECK(!strcmp(msg, "Echo: full wr OK, part wr BAD, e rd OK, c rd OK, app rd OK"));
        if (argc > 3) {
            CHECK_EQ(cps_dump(&z.c, path, sizeof(path), &bytes, msg, sizeof(msg)), 0);
            std::vector<uint8_t> g = z.fs.files["/usb0/cps1dump.bin"];
            put_file((std::string(argv[1]) + ".echo").c_str(), g.data(), g.size());
        }
        z.io.echo_bad = 2;
        CHECK_EQ(cps_echo_run(&z.c, msg, sizeof(msg)), 1);
        CHECK(strstr(msg, "no answer"));
        CHECK_EQ(cps_dump(&z.c, path, sizeof(path), &bytes, msg, sizeof(msg)), 0);
        std::vector<uint8_t> g = z.fs.files["/usb0/cps1dump.bin"];
        CHECK(get32(g, 24) & CPS_DUMP_F_ECHO);
        CHECK_EQ(get32(g, 32 + 10 * CPS_DUMP_ENTRY + 12), CPS_DUMP_REGS);
        CHECK_EQ(get32(g, 32 + 11 * CPS_DUMP_ENTRY + 12), CPS_ECHO_RECS * CPS_ECHO_REC);
        CHECK_EQ(get32(g, 32 + 11 * CPS_DUMP_ENTRY + 20), 3u);
    }
    // the first medium that takes a file
    {
        Rig z;
        z.fs.deny_prefix = "/usb0";
        CHECK_EQ(cps_dump(&z.c, path, sizeof(path), &bytes, msg, sizeof(msg)), 0);
        CHECK(!strcmp(path, "/usb1/cps1dump.bin"));
    }
    {
        Rig z;
        z.fs.read_only = true;
        CHECK_EQ(cps_dump(&z.c, path, sizeof(path), &bytes, msg, sizeof(msg)), 1);
        CHECK(strstr(msg, "no USB stick"));
    }
    // the stick fails in the middle: a reason, and no half file left
    {
        Rig z;
        z.fs.write_fail_at = 3;
        CHECK_EQ(cps_dump(&z.c, path, sizeof(path), &bytes, msg, sizeof(msg)), 1);
        CHECK(strstr(msg, "could not be written"));
        CHECK_EQ(z.fs.open_files, 0);
        CHECK_EQ(z.fs.files.count("/usb0/cps1dump.bin"), 0u);
    }
    DONE("test_cps1dump");
}
