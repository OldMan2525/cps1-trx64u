// The MiSTer pre-assembled .rom of a CPS-1 game (jotego's MRA + the mra tool, JTFRAME_HEADER = 64): what the header says, where the payload goes in the DDR2
// and what the core is told (S10; the layout is docs/S0-analysis.md section d). Pure: CoreFs and CoreIo only, so a bench runs it against a model of the register block and the DDR2.
//
// File: 64 header bytes, then the payload = maincpu (68000 program, 16 bit words as the core reads them), audiocpu (Z80), oki (MSM6295 samples), gfx (8 ROM slices interleaved
// into 64 bit words by the tool). Header bytes 0-5 are the starts of audiocpu, oki and gfx in the payload, little endian 16 bit, in units of 1 KB; bytes 6-9 are 0xFFFF
// (entries 3 and 4: absent); bytes 16-39 the CPS-B configuration, 39 b7 pang3, 40 b1:0 joymode: the core replays the 64 bytes into the game after its reset.
// The payload goes into the DDR2 unchanged: byte n of the payload at rom_base + n (what jtframe's SDRAM loader makes of it, SWAB = 1), no conversion.
#ifndef CPS1_LOAD_H
#define CPS1_LOAD_H

#include "ctx.h"

// The DDR2 map of the application (offsets from the DDR2 window at 0x01000000; the CPU writes below 0x03F00000, all of this is inside)
#define CPS_DDR_BASE   0x01000000u
#define CPS_W_ROM      0x00100000u     // rom_base: payload byte 0 (the 1 MB below holds the game's video RAM, CPS_W_VRAM)
#define CPS_ROM_MAX    0x00C00000u     // 12 MB: the payload ends where the frame buffers start
#define CPS_W_FB       0x00D00000u     // four frame buffers 256 KB apart (jtcps1's frame is 384 x 224 x 2 = 172 KB), 0x01D00000..0x01DFFFFF
#define CPS_FB_STRIDE_B 0x00040000u
#define CPS_W_VRAM     0x00000000u     // video RAM of the game (vram_base; cps_mem uses 256 KB of it), 0x01000000..0x010FFFFF
#define CPS_VRAM_BYTES 0x00100000u
// Everything stays below 0x02000000: the C64U firmware keeps its RAM disk "Temp" at 0x02000000 (16 MB, docs/ultimate-app-hw-spec.md 3a).
// Board run 2 (2026-12-21) had VRAM at 0x02100000 and the last frame buffer at 0x02000000: inside it. Moved.

struct CpsPlan {
    uint8_t hdr[64];                   // the file's header, byte for byte
    uint32_t payload;                  // payload bytes (file size - 64)
    uint32_t rom_base;                 // DDR2 byte address of payload byte 0 (absolute: window base + CPS_W_ROM)
    uint32_t snd_off, pcm_off, gfx_off;// bytes from rom_base (header bytes 0-5 << 10), the values of the registers SND_OFF, PCM_OFF, GFX_OFF (cps_mem adds rom_base)
    bool odd_entries;                  // header bytes 6-9 are not 0xFFFF: not a plain CPS-1 YM2151 image (QSound / CPS-2 / CPS-1.5): loaded anyway, the caller says so
};

// The header of a file of `file_size` bytes against what this core can run. 0, or a reason in msg.
int cps_plan(const uint8_t *hdr64, uint64_t file_size, CpsPlan *out, char *msg, int msglen);

// Reads the file, checks its header, writes the payload into the DDR2 in chunks and reads samples of every chunk back (a mismatch is an error, the reason names the address).
// The machine must be held. Does not touch the core's registers. 0, or a reason in msg. `ms` (may be null) gets the milliseconds it took.
int cps_load(CoreCtx *c, const char *path, CpsPlan *plan, char *msg, int msglen, uint32_t *ms);

// The plan into the core: region registers, vram_base, the 64 header bytes (read back). 0, or a reason in msg.
int cps_write_plan(CoreIo *io, const CpsPlan &plan, char *msg, int msglen);

void cps_wr32(CoreIo *io, uint32_t reg, uint32_t v);
uint32_t cps_rd32(CoreIo *io, uint32_t reg);

// The DIP bytes of a game: the table of cps1dip.h by the .rom file's name without extension. True when the name is in it; out[0..2] = A, B, C (0xFF each when it is not).
bool cps_dip_lookup(const char *name, uint8_t out[3]);

#endif
