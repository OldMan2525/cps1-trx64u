// The CPS-1 debug dump: see cps1dump.h and docs/S13-debug.md. The machine is not held for it.
#include "cps1dump.h"
#include "cps1load.h"
#include "cps1_regs.h"
#include <stdio.h>
#include <string.h>

#define CPS_DUMP_CHUNK 32768u
#define CPS_WIN_BYTES  0x01000000u        // the application's DDR2 window (16 MB from CPS_DDR_BASE)

enum { S_REGS, S_VRAM, S_VRAM2, S_FB, S_VEC, S_GFX, S_ALT0, S_ALT1, S_ALT2, S_REGS2, S_PRE, S_ECHO, S_N };
static const char *const sec_names[S_N] = { "regs", "vram", "vram2", "fb", "vec", "gfx", "alt0", "alt1", "alt2", "regs2", "pre", "echo" };
static uint8_t g_pre[CPS_DUMP_REGS];
static bool g_pre_ok = false;
static uint8_t g_echo[CPS_ECHO_RECS * CPS_ECHO_REC];
static int g_echo_n = 0;                   // records in g_echo
static uint32_t g_echo_runs = 0;
static uint32_t g_marker_ms = 0;           // app time of the last marker test; 0: none
static_assert(32 + S_N * CPS_DUMP_ENTRY <= CPS_DUMP_HDR, "section table");

struct DumpSec {
    uint32_t off;                          // in the file
    uint32_t size;
    uint32_t ddr;                          // absolute DDR2 byte address; 0: the register window
    uint32_t aux;                          // fb: buffer index; vec / gfx: byte offset in the .rom payload
};

alignas(16) static uint8_t g_dump[CPS_DUMP_CHUNK];

static bool in_window(uint64_t addr, uint32_t n)
{
    return addr >= CPS_DDR_BASE && addr + n <= (uint64_t)CPS_DDR_BASE + CPS_WIN_BYTES;
}

static void put32(uint8_t *p, uint32_t v)
{
    for (int i = 0; i < 4; i++) {
        p[i] = (uint8_t)(v >> (8 * i));
    }
}

// the DDR2 address of the video RAM as the core's register says, or the application's default when that is nowhere it can be
static uint32_t vram_addr(CoreIo *io, uint32_t *flags)
{
    const uint32_t vram = cps_rd32(io, CPS_VRAM_BASE);
    if (!in_window(vram, CPS_DUMP_VRAM)) {
        *flags |= CPS_DUMP_F_BAD_VRAM;
        return CPS_DDR_BASE + CPS_W_VRAM;
    }
    return vram;
}

static void read_regs(CoreIo *io, uint8_t *out)
{
    io->wr(CPS_PR_SNAP, 1);                 // the probes of the VRAM write path: a new snapshot
    for (int i = 0; i < 100 && (io->rd(CPS_PR_SNAP) & 1); i++) {
        io->delay_us(10);
    }
    for (uint32_t r = 0; r < CPS_DUMP_REGS; r++) {
        out[r] = io->rd(r);
    }
}

// header, then every section at its offset, in order
static bool write_all(CoreIo *io, CoreFile *f, uint8_t *hdr, const DumpSec *sec, const uint8_t *regs)
{
    uint32_t t_vram = 0;
    if (!f->write(0, hdr, CPS_DUMP_HDR)) {
        return false;
    }
    for (int i = 0; i < S_N; i++) {
        if (i == S_VRAM2) {
            while (io->now_ms() - t_vram < CPS_DUMP_VRAM_GAP_MS) {
                io->delay_ms(10);
            }
            put32(hdr + 32 + S_VRAM2 * CPS_DUMP_ENTRY + 20, io->now_ms() - t_vram);      // aux: ms between the two copies
            if (!f->write(0, hdr, CPS_DUMP_HDR)) {
                return false;
            }
        }
        for (uint32_t o = 0; o < sec[i].size; o += CPS_DUMP_CHUNK) {
            const uint32_t n = sec[i].size - o > CPS_DUMP_CHUNK ? CPS_DUMP_CHUNK : sec[i].size - o;
            if (i == S_REGS) {
                memcpy(g_dump, regs + o, n);
            } else if (i == S_PRE) {
                memcpy(g_dump, g_pre + o, n);
            } else if (i == S_ECHO) {
                memcpy(g_dump, g_echo + o, n);
            } else if (i == S_REGS2) {
                read_regs(io, g_dump);          // after the memory: what moved while the dump was taken (frame_seq)
            } else {
                io->ddr_read(sec[i].ddr - CPS_DDR_BASE + o, g_dump, n);
            }
            if (!f->write(sec[i].off + o, g_dump, n)) {
                return false;
            }
        }
        if (i == S_VRAM) {
            t_vram = io->now_ms();
        }
    }
    return f->sync();
}

int cps_dump(CoreCtx *c, char *path, int pathlen, uint32_t *bytes, char *msg, int msglen)
{
    CoreIo *io = c->io;
    static uint8_t regs[CPS_DUMP_REGS];
    static uint8_t hdr[CPS_DUMP_HDR];
    read_regs(io, regs);
    uint32_t flags = 0;

    const uint8_t latest = regs[CPS_FB_LATEST];
    if (latest & 0x80) {
        flags |= CPS_DUMP_F_FB_VALID;
    }
    uint64_t fb = (uint64_t)cps_rd32(io, CPS_FB_BASE) + (uint64_t)(latest & 3) * cps_rd32(io, CPS_FB_STRIDE);
    if (!in_window(fb, CPS_DUMP_FB)) {
        flags |= CPS_DUMP_F_BAD_FB;
        fb = CPS_DDR_BASE + CPS_W_FB + (latest & 3) * CPS_FB_STRIDE_B;
    }
    const uint32_t vram = vram_addr(io, &flags);
    if (g_marker_ms) {
        flags |= CPS_DUMP_F_MARKER;
    }
    const uint32_t rom = cps_rd32(io, CPS_ROM_BASE), gfx = cps_rd32(io, CPS_GFX_OFF);
    const bool rom_ok = in_window(rom, CPS_DUMP_VEC) && in_window((uint64_t)rom + gfx, CPS_DUMP_GFX);
    if (!rom_ok) {
        flags |= CPS_DUMP_F_BAD_ROM;
    }

    DumpSec sec[S_N];
    memset(sec, 0, sizeof(sec));
    sec[S_REGS].size = CPS_DUMP_REGS;
    sec[S_VRAM].size = CPS_DUMP_VRAM;                  sec[S_VRAM].ddr = vram;       sec[S_VRAM].aux = g_marker_ms;
    sec[S_VRAM2].size = CPS_DUMP_VRAM;                 sec[S_VRAM2].ddr = vram;
    // below CPS_DDR_BASE the window offset wraps: the CPU reads the DDR2 there all the same (it sees the bottom 64 MB), and nothing is written
    const uint32_t alt[CPS_DUMP_ALT_N] = { 0x02100000u, vram << 1, vram >> 1 };
    for (int i = 0; i < CPS_DUMP_ALT_N; i++) {
        sec[S_ALT0 + i].size = CPS_DUMP_ALT;           sec[S_ALT0 + i].ddr = alt[i];
    }
    sec[S_FB].size = CPS_DUMP_FB;                      sec[S_FB].ddr = (uint32_t)fb;   sec[S_FB].aux = latest & 3;
    sec[S_VEC].size = rom_ok ? CPS_DUMP_VEC : 0;       sec[S_VEC].ddr = rom;
    sec[S_GFX].size = rom_ok ? CPS_DUMP_GFX : 0;       sec[S_GFX].ddr = rom + gfx;     sec[S_GFX].aux = gfx;
    sec[S_REGS2].size = CPS_DUMP_REGS;
    sec[S_PRE].size = g_pre_ok ? CPS_DUMP_REGS : 0;
    if (g_echo_n) {
        flags |= CPS_DUMP_F_ECHO;
        sec[S_ECHO].size = sizeof(g_echo);             sec[S_ECHO].aux = g_echo_n;
    }
    uint32_t total = CPS_DUMP_HDR;
    for (int i = 0; i < S_N; i++) {
        sec[i].off = total;
        total += (sec[i].size + 15u) & ~15u;           // every size is a multiple of 16 already: no gaps
    }

    memset(hdr, 0, sizeof(hdr));
    memcpy(hdr, "CPS1DUMP", 8);
    put32(hdr + 8, CPS_DUMP_VERSION);
    put32(hdr + 12, CPS_DUMP_HDR);
    put32(hdr + 16, total);
    put32(hdr + 20, S_N);
    put32(hdr + 24, flags);
    put32(hdr + 28, io->now_ms());
    for (int i = 0; i < S_N; i++) {
        uint8_t *e = hdr + 32 + i * CPS_DUMP_ENTRY;
        snprintf((char *)e, 8, "%s", sec_names[i]);
        put32(e + 8, sec[i].off);
        put32(e + 12, sec[i].size);
        put32(e + 16, sec[i].ddr);
        put32(e + 20, sec[i].aux);
    }

    static const char *const roots[] = { "/usb0", "/usb1", "/usb2", "/usb3", "/sd" };
    for (unsigned r = 0; r < sizeof(roots) / sizeof(roots[0]); r++) {
        snprintf(path, pathlen, "%s/%s", roots[r], CPS_DUMP_NAME);
        if (!c->fs->save(path, "", 0)) {               // makes or empties the file: the chunks are appended
            continue;
        }
        CoreFile *f = c->fs->open(path, true);
        const bool ok = f && f->writable() && write_all(io, f, hdr, sec, regs);
        if (f) {
            c->fs->close(f);
        }
        if (!ok) {
            c->fs->remove(path);
            snprintf(msg, msglen, "Debug dump failed: %s could not be written (medium full or gone?)", path);
            return 1;
        }
        *bytes = total;
        return 0;
    }
    snprintf(msg, msglen, "Debug dump failed: no USB stick or SD card takes a file");
    return 1;
}

int cps_vram_marker(CoreCtx *c, char *msg, int msglen)
{
    CoreIo *io = c->io;
    uint32_t flags = 0;
    const uint32_t addr = vram_addr(io, &flags) + CPS_MARKER_OFS;
    for (uint32_t i = 0; i < CPS_MARKER_BYTES / 4; i++) {
        put32(g_dump + 4 * i, CPS_MARKER_WORD(i));
    }
    io->ddr_write(addr - CPS_DDR_BASE, g_dump, CPS_MARKER_BYTES);
    memset(g_dump, 0, CPS_MARKER_BYTES);
    io->ddr_read(addr - CPS_DDR_BASE, g_dump, CPS_MARKER_BYTES);
    uint32_t bad = 0;
    for (uint32_t i = 0; i < CPS_MARKER_BYTES / 4; i++) {
        uint8_t w[4];
        put32(w, CPS_MARKER_WORD(i));
        if (memcmp(w, g_dump + 4 * i, 4)) {
            bad++;
        }
    }
    g_marker_ms = io->now_ms() | 1u;
    if (bad) {
        snprintf(msg, msglen, "VRAM marker: %u of %u words read back wrong at once (0x%08X)", (unsigned)bad, (unsigned)(CPS_MARKER_BYTES / 4), (unsigned)addr);
        return 1;
    }
    snprintf(msg, msglen, "VRAM marker written and read back (0x%08X): now Save debug dump", (unsigned)addr);
    return 0;
}

void cps_echo_expect(uint8_t seed, uint8_t out[32])
{
    for (int i = 0; i < 8; i++) {
        out[2 * i] = (uint8_t)(0xA0 + i);                       // little endian words: line A is {seed, A0 + i}
        out[2 * i + 1] = seed;
        out[16 + 2 * i] = (i & 1) ? seed : (uint8_t)(0xD0 + i); // line B: the word write {C0 + i, seed}, then one byte: low {D0 + i} on even lanes, high {E0 + i} on odd ones
        out[17 + 2 * i] = (uint8_t)((i & 1) ? 0xE0 + i : 0xC0 + i);
    }
}

void cps_echo_snapshot(CoreIo *io)
{
    read_regs(io, g_pre);
    g_pre_ok = true;
}

// "OK" / "BAD" / "?" of one reader: it has to show every line that somebody saw arrive
static const char *reader(bool wa, bool wb, bool a, bool b)
{
    if (!wa && !wb) {
        return "?";
    }
    return (!wa || a) && (!wb || b) ? "OK" : "BAD";
}

int cps_echo_run(CoreCtx *c, char *msg, int msglen)
{
    CoreIo *io = c->io;
    uint32_t flags = 0;
    const uint32_t vram = vram_addr(io, &flags);
    if (flags) {
        cps_wr32(io, CPS_VRAM_BASE, vram);                     // the core must use the address this function reads
    }
    const uint32_t run = ++g_echo_runs;
    const uint8_t seed = (uint8_t)((io->now_ms() >> 4) + 37 * run);     // different each run: what an earlier run left in the DDR2 does not pass
    io->wr(CPS_ECHO, seed);
    uint32_t st = 0;
    for (int i = 0; i < 1000; i++) {
        st = cps_rd32(io, CPS_ECHO);
        if ((st & CPS_ECHO_DONE) && ((st >> 8) & 0xFF) == seed) {
            break;
        }
        io->delay_us(100);
    }

    if (g_echo_n == CPS_ECHO_RECS) {
        memmove(g_echo, g_echo + CPS_ECHO_REC, (CPS_ECHO_RECS - 1) * CPS_ECHO_REC);
        g_echo_n--;
    }
    uint8_t *rec = g_echo + g_echo_n++ * CPS_ECHO_REC;
    memset(rec, 0, CPS_ECHO_REC);
    put32(rec, io->now_ms());
    put32(rec + 4, vram);
    put32(rec + 8, st);
    put32(rec + 12, run);
    for (uint32_t i = 0; i < 64; i++) {
        rec[16 + i] = io->rd(CPS_ECHO_RES + i);
    }
    uint8_t *app = rec + 80;
    io->ddr_read(vram - CPS_DDR_BASE + CPS_ECHO_OFS, g_dump, 32);
    memcpy(app, g_dump, 32);
    io->delay_ms(CPS_ECHO_AGAIN_MS);
    io->ddr_read(vram - CPS_DDR_BASE + CPS_ECHO_OFS, g_dump, 32);
    memcpy(rec + 112, g_dump, 32);

    if (!(st & CPS_ECHO_DONE) || ((st >> 8) & 0xFF) != seed) {
        snprintf(msg, msglen, "Echo: no answer from the core (status %08X)", (unsigned)st);
        return 1;
    }
    if (st & CPS_ECHO_REFUSED) {
        snprintf(msg, msglen, "Echo: refused, the machine was not held");
        return 1;
    }
    if (st & CPS_ECHO_TIMEOUT) {
        snprintf(msg, msglen, "Echo: TIMEOUT at step %u (status %08X)", (unsigned)((st >> 16) & 0xFF), (unsigned)st);
        return 1;
    }
    uint8_t exp[32];
    cps_echo_expect(seed, exp);
    const bool aa = !memcmp(app, exp, 16), ab = !memcmp(app + 16, exp + 16, 16);
    const bool wa = aa || (st & (CPS_ECHO_E_A | CPS_ECHO_C_A)), wb = ab || (st & (CPS_ECHO_E_B | CPS_ECHO_C_B));
    const char *e = reader(wa, wb, st & CPS_ECHO_E_A, st & CPS_ECHO_E_B);
    const char *cc = reader(wa, wb, st & CPS_ECHO_C_A, st & CPS_ECHO_C_B);
    const char *ap = reader(wa, wb, aa, ab);
    snprintf(msg, msglen, "Echo: full wr %s, part wr %s, e rd %s, c rd %s, app rd %s", wa ? "OK" : "BAD", wb ? "OK" : "BAD", e, cc, ap);
    return wa && wb && !strcmp(e, "OK") && !strcmp(cc, "OK") && !strcmp(ap, "OK") ? 0 : 1;
}
