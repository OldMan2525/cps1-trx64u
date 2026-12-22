// The CPS-1 .rom loader: see cps1load.h.
#include "cps1load.h"
#include "cps1_regs.h"
#include "cps1dip.h"
#include <ctype.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>

void cps_wr32(CoreIo *io, uint32_t reg, uint32_t v)
{
    for (int i = 0; i < 4; i++) {
        io->wr(reg + (uint32_t)i, (uint8_t)(v >> (8 * i)));
    }
}

uint32_t cps_rd32(CoreIo *io, uint32_t reg)
{
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) {
        v |= (uint32_t)io->rd(reg + (uint32_t)i) << (8 * i);
    }
    return v;
}

static uint32_t le16(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8;
}

int cps_plan(const uint8_t *hdr, uint64_t file_size, CpsPlan *out, char *msg, int msglen)
{
    memset(out, 0, sizeof(*out));
    memcpy(out->hdr, hdr, 64);
    if (file_size < 64 + 4096) {
        snprintf(msg, msglen, "Not a CPS-1 .rom: %u bytes is too small (a .rom is a 64 byte header and the game)", (unsigned)fs_size32(file_size));
        return 1;
    }
    if (file_size - 64 > CPS_ROM_MAX) {
        snprintf(msg, msglen, "This .rom is %u MB: the CPS-1 core holds %u MB", (unsigned)((file_size + (1u << 20) - 1) >> 20), (unsigned)(CPS_ROM_MAX >> 20));
        return 1;
    }
    out->payload = (uint32_t)(file_size - 64);
    const uint32_t a = le16(hdr + 0), o = le16(hdr + 2), g = le16(hdr + 4);
    if (a == 0xFFFF || o == 0xFFFF || g == 0xFFFF) {
        snprintf(msg, msglen, "Not a CPS-1 .rom: its header has no region offsets (the file has to come from the MRA with the mra tool, header 64 bytes)");
        return 1;
    }
    const uint32_t kb = out->payload >> 10;
    if (a == 0 || a > o || o > g || g >= kb) {
        snprintf(msg, msglen, "Not a CPS-1 .rom: the header's regions (audio %u KB, OKI %u KB, graphics %u KB) do not fit a %u KB payload", (unsigned)a, (unsigned)o, (unsigned)g, (unsigned)kb);
        return 1;
    }
    out->rom_base = CPS_DDR_BASE + CPS_W_ROM;
    out->snd_off = a << 10;
    out->pcm_off = o << 10;
    out->gfx_off = g << 10;
    out->odd_entries = le16(hdr + 6) != 0xFFFF || le16(hdr + 8) != 0xFFFF;
    return 0;
}

// What is read back of a chunk written to the DDR2: four pieces of 32 bytes (first, a third, two thirds, last), 16 byte aligned inside the chunk
static bool verify_chunk(CoreIo *io, uint32_t off, const uint8_t *data, uint32_t n16, char *msg, int msglen)
{
    uint8_t back[32];
    const uint32_t pos[4] = { 0, (n16 / 3) & ~15u, (2 * (n16 / 3)) & ~15u, n16 >= 32 ? n16 - 32 : 0 };
    for (int k = 0; k < 4; k++) {
        const uint32_t m = n16 - pos[k] < 32 ? n16 - pos[k] : 32;
        if (!m) {
            continue;
        }
        io->ddr_read(CPS_W_ROM + off + pos[k], back, m);
        if (memcmp(back, data + pos[k], m)) {
            uint32_t i = 0;
            while (back[i] == data[pos[k] + i]) {
                i++;
            }
            snprintf(msg, msglen, "CPS-1 FATAL: the DDR2 does not hold what was written at 0x%08X (wrote %02X, read %02X)",
                     (unsigned)(CPS_DDR_BASE + CPS_W_ROM + off + pos[k] + i), (unsigned)data[pos[k] + i], (unsigned)back[i]);
            return false;
        }
    }
    return true;
}

#define CPS_CHUNK 65536u
alignas(4) static uint8_t g_chunk[CPS_CHUNK + 16];

int cps_load(CoreCtx *c, const char *path, CpsPlan *plan, char *msg, int msglen, uint32_t *ms)
{
    CoreIo *io = c->io;
    const uint32_t t0 = io->now_ms();
    CoreFile *f = c->fs->open(path, false);
    if (!f) {
        snprintf(msg, msglen, "Cannot open %s", path);
        return 1;
    }
    uint8_t hdr[64];
    int rc = 0;
    if (!f->read(0, hdr, 64)) {
        snprintf(msg, msglen, "Cannot read %s (the medium is gone?)", path);
        rc = 1;
    } else {
        rc = cps_plan(hdr, f->size(), plan, msg, msglen);
    }
    for (uint32_t off = 0; !rc && off < plan->payload; off += CPS_CHUNK) {
        const uint32_t n = plan->payload - off > CPS_CHUNK ? CPS_CHUNK : plan->payload - off;
        if (!f->read(64ull + off, g_chunk, n)) {
            snprintf(msg, msglen, "Cannot read %s at %u KB (the medium is gone?)", path, (unsigned)(off >> 10));
            rc = 1;
            break;
        }
        const uint32_t n16 = (n + 15u) & ~15u;
        memset(g_chunk + n, 0, n16 - n);
        io->ddr_write(CPS_W_ROM + off, g_chunk, n16);
        if (!verify_chunk(io, off, g_chunk, n16, msg, msglen)) {
            rc = 1;
        }
    }
    c->fs->close(f);
    if (ms) {
        *ms = io->now_ms() - t0;
    }
    return rc;
}

int cps_write_plan(CoreIo *io, const CpsPlan &plan, char *msg, int msglen)
{
    cps_wr32(io, CPS_ROM_BASE, plan.rom_base);
    cps_wr32(io, CPS_SND_OFF, plan.snd_off);
    cps_wr32(io, CPS_PCM_OFF, plan.pcm_off);
    cps_wr32(io, CPS_GFX_OFF, plan.gfx_off);
    cps_wr32(io, CPS_VRAM_BASE, CPS_DDR_BASE + CPS_W_VRAM);
    for (int i = 0; i < CPS_HDR_BYTES; i++) {
        io->wr(CPS_HDR + (uint32_t)i, plan.hdr[i]);
    }
    for (int i = 0; i < CPS_HDR_BYTES; i++) {
        if (io->rd(CPS_HDR + (uint32_t)i) != plan.hdr[i]) {
            snprintf(msg, msglen, "CPS-1 FATAL: header byte %d did not reach the core (wrote %02X, read %02X)", i, (unsigned)plan.hdr[i], (unsigned)io->rd(CPS_HDR + (uint32_t)i));
            return 1;
        }
    }
    if (cps_rd32(io, CPS_ROM_BASE) != plan.rom_base || cps_rd32(io, CPS_GFX_OFF) != plan.gfx_off || cps_rd32(io, CPS_SND_OFF) != plan.snd_off || cps_rd32(io, CPS_PCM_OFF) != plan.pcm_off) {
        snprintf(msg, msglen, "CPS-1 FATAL: the region registers did not take their values");
        return 1;
    }
    return 0;
}

// letters and digits only, lower case, from the start of a string: a name compared the way a person reads it ("Street Fighter II: The World" = "street fighter ii the world")
static void norm(const char *s, char *out, int n)
{
    int k = 0;
    for (; *s && k < n - 1; s++) {
        if (isalnum((unsigned char)*s)) {
            out[k++] = (char)tolower((unsigned char)*s);
        }
    }
    out[k] = 0;
}

bool cps_dip_lookup(const char *name, uint8_t out[3])
{
    char stem[96], set[96], title[96];
    char raw[96];
    snprintf(raw, sizeof(raw), "%s", name);
    char *dot = strrchr(raw, '.');
    if (dot && !strcasecmp(dot, ".rom")) {
        *dot = 0;
    }
    norm(raw, stem, sizeof(stem));
    out[0] = out[1] = out[2] = 0xFF;
    for (int pass = 0; pass < 2; pass++) {                       // the set name wins over a title that starts the same
        for (int i = 0; i < CPS1_NDIPS; i++) {
            const Cps1Dip &d = cps1_dips[i];
            norm(d.set, set, sizeof(set));
            norm(d.title, title, sizeof(title));
            const bool hit = pass == 0 ? !strcmp(stem, set) : (title[0] && !strncmp(stem, title, strlen(title)));
            if (hit) {
                out[0] = d.a; out[1] = d.b; out[2] = d.c;
                return true;
            }
        }
    }
    return false;
}
