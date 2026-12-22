// S13: "Save debug dump": the state of the real board in one file on a USB stick (docs/S13-debug.md), read with scripts/s13.sh. Pure: CoreFs and CoreIo only, so a bench runs it
// against a model. Registers over the core window (the probes of cps_mem after a PR_SNAP, S14), memory over the application's own DDR2 window. And the VRAM marker test.
#ifndef CPS1_DUMP_H
#define CPS1_DUMP_H

#include "ctx.h"

#define CPS_DUMP_NAME    "cps1dump.bin"
#define CPS_DUMP_VERSION 3u
#define CPS_DUMP_HDR     512u             // file header with the section table
#define CPS_DUMP_ENTRY   32u              // bytes of one section entry, the first at offset 32
#define CPS_DUMP_REGS    0x2D0u           // register window 000-2CF (header window 200-23F, echo test 240-28F, 68000 probes 2A0-2CB)
#define CPS_DUMP_VRAM    0x40000u         // the 256 KB of video RAM that cps_mem uses
#define CPS_DUMP_FB      (384u * 224u * 2u)
#define CPS_DUMP_VEC     0x1000u          // at rom_base (68000 vectors and start)
#define CPS_DUMP_GFX     0x10000u         // at rom_base + gfx_off

// version 2 (S14)
#define CPS_DUMP_VRAM_GAP_MS 2000u        // vram2 is read this long after vram
#define CPS_DUMP_ALT_N       3            // sections alt0..2: places the core's VRAM writes could have gone instead: 0x02100000 (vram_base of builds before S11b), vram_base x 2, vram_base / 2
#define CPS_DUMP_ALT         0x4000u
#define CPS_MARKER_OFS       0x3C000u     // VRAM offset of the marker: the top 16 KB, never written by the game (docs/S13-debug.md)
#define CPS_MARKER_BYTES     0x4000u
#define CPS_MARKER_WORD(i)   (0x4B4D0000u | (i))      // 32 bit word i of the marker

// version 3 (S15): section "pre" = the register window as it was before the last echo test held the machine (empty when it was not running); section "echo" = the last
// CPS_ECHO_RECS echo tests, oldest first (aux = how many): u32 app time ms, u32 vram_base, u32 status, u32 run number, 64 bytes of the core's results, the 32 bytes of
// the two lines as the application reads them at once, and again CPS_ECHO_AGAIN_MS later
#define CPS_ECHO_RECS        4
#define CPS_ECHO_REC         160u
#define CPS_ECHO_OFS         0x3E000u     // VRAM offset of the two lines (never written by the game)
#define CPS_ECHO_AGAIN_MS    200u
#define CPS_ECHO_DONE        0x01u        // status bits of the ECHO register
#define CPS_ECHO_REFUSED     0x04u
#define CPS_ECHO_TIMEOUT     0x08u
#define CPS_ECHO_E_A         0x10u
#define CPS_ECHO_E_B         0x20u
#define CPS_ECHO_C_A         0x40u
#define CPS_ECHO_C_B         0x80u

#define CPS_DUMP_F_ECHO      0x20u        // an echo test ran before this dump

#define CPS_DUMP_F_FB_VALID  0x1u         // FB_LATEST b7 was set
#define CPS_DUMP_F_BAD_FB    0x2u         // fb_base / fb_stride pointed outside the window: the application's defaults were read
#define CPS_DUMP_F_BAD_VRAM  0x4u         // vram_base did: default
#define CPS_DUMP_F_BAD_ROM   0x8u         // rom_base / gfx_off did: sections vec / gfx are empty
#define CPS_DUMP_F_MARKER    0x10u        // the VRAM marker test ran before this dump (section vram: aux = app time of the test)

// Writes the marker into the top 16 KB of the VRAM window and reads it back. 0, or 1 when words read back differently; the result in msg.
int cps_vram_marker(CoreCtx *c, char *msg, int msglen);

// The two lines of the echo test as they have to end up (seed = the run's): line A written whole, line B by 16-bit and single-byte writes (rtl/cps_mem.v).
void cps_echo_expect(uint8_t seed, uint8_t out[32]);
// Keeps the register window of the running machine for the dump's section "pre" (call before the machine is held for the echo test).
void cps_echo_snapshot(CoreIo *io);
// Runs the core's echo test (the machine must be held), reads the lines back itself, keeps the record for the dump. 0 when every path is good, else 1; the verdict in msg.
int cps_echo_run(CoreCtx *c, char *msg, int msglen);

// Writes the file into the root of the first medium that takes it (/usb0 .. /usb3, /sd), replacing an older one. 0 with the path in `path`, or 1 with a reason in msg.
int cps_dump(CoreCtx *c, char *path, int pathlen, uint32_t *bytes, char *msg, int msglen);

#endif
