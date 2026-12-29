// SPDX-License-Identifier: GPL-3.0-or-later
// The Capcom CPS-1 (jtcps1) descriptor and app code (S10): the game is one MiSTer pre-assembled .rom (jotego's MRA + the mra tool) chosen in the Library; its 64 byte header goes into
// the core's header window, the payload into the DDR2 where the core's bridge reads it (cps1load.cc), the reset is released and the gateware replays the header into the game.
// Settings, DIP bytes, USB pads and Video system are as the other large cores' (cores/neogeo/app/lib/neogeo.cc of MultiCore v0.3.6 is the template; Video system is the
// 60 Hz menu recipe of OldMan2525/rix-multicore-management notes/large-core-60hz-menu-recipe.md). The register block is cores/cps1/rtl/cps_regs.v (docs/regs.md).
// No ROM, no MRA data and no game is part of this application or of the repository.
#include "hk_defaults.h"
#include "ctx.h"
#include "memops.h"
#include "boot.h"
#include "corefolder.h"
#include "cps1_regs.h"
#include "cps1load.h"
#include "cps1dump.h"
#include "engines.h"
#include "mediamounts.h"
#include "picture.h"
#include "pad.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct CpsState {
    char name[FS_NAME_MAX + 1];         // the game now loaded: the .rom file's name without the extension
    char path[FS_PATH_MAX];             // its file
    bool loaded;
    bool starting;                      // the start of a game releases the machine now: a failed release is its answer, not a notice
    char release_why[160];              // why the last release left the machine held, "" when it did not
    CpsPlan plan;
    bool dip_known;                     // the name is in the table of default DIP bytes (cps1dip.h)
    uint8_t dip_game[3];                // A, B, C of the game
    int dip_mode;                       // 0 the game's defaults (0xFF where the name is not known), 1 the nibbles below
    uint8_t nib[6];                     // A high, A low, B high, B low, C high, C low
};

static CpsState *cps_state(CoreCtx *c)
{
    if (!c->state) {
        c->state = new CpsState();
        memset(c->state, 0, sizeof(CpsState));
        CpsState *s = (CpsState *)c->state;
        for (int i = 0; i < 6; i++) {
            s->nib[i] = 0xF;
        }
        s->dip_game[0] = s->dip_game[1] = s->dip_game[2] = 0xFF;
    }
    return (CpsState *)c->state;
}

// ---- settings --------------------------------------------------------------------------------------------------------------
static const char *const vsys_names[]   = { "PAL", "NTSC", "PAL-60" };
static const char *const dipsrc_names[] = { "Game defaults", "Manual" };
static const char *const nib_names[16]  = { "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F" };
static const char *const speed_names[]  = { "10 MHz (as the board)", "12 MHz (turbo)" };
static const char *const pcb_names[]    = { "88617A", "89626A" };
static const char *const off_on[]       = { "Off", "On" };
static const char *const fx_names[]     = { "0", "1", "2", "3" };
static const char *const fm_names[]     = { "50 %", "75 %", "100 %", "150 %", "200 %" };
static const char *const pcm_names[]    = { "50 %", "75 %", "100 %", "125 %", "150 %" };
static const uint8_t fm_bytes[]  = { 0x08, 0x0C, 0x10, 0x18, 0x20 };      // 4.4 gains, 0x10 = 1.0
static const uint8_t pcm_bytes[] = { 0x20, 0x30, 0x40, 0x50, 0x60 };      // 0x40 = 4.0 (the FM and OKI levels of the PCB)
static const char *const swap_names[]   = { "Normal", "Swapped" };
static const char *const padmap_names[] = { "Default", "Custom" };

static const RegBind b_turbo = { CPS_OPT, 0, 1, 0 };
static const RegBind b_pcb   = { CPS_OPT, 1, 1, 0 };
static const RegBind b_test  = { CPS_OPT, 2, 1, 0 };
static const RegBind b_fx    = { CPS_OPT, 4, 3, 0 };
static const RegBind b_fm    = { CPS_AUD_FM, 0, 0xFF, fm_bytes };
static const RegBind b_pcm   = { CPS_AUD_PCM, 0, 0xFF, pcm_bytes };
static const RegBind b_swap  = { CPS_PADCFG, 0, 1, 0 };

static const Setting settings[] = {
    { "Video system",     vsys_names,   3, 1, WHEN_LIVE,  "cps1.set_vsys" },                       // the 60 Hz menu recipe: picture_set_system + VMODE
    { "68000 speed",      speed_names,  2, 0, WHEN_RESET, 0, &b_turbo },
    { "PCB type",         pcb_names,    2, 0, WHEN_RESET, 0, &b_pcb },
    { "Test switch",      off_on,       2, 0, WHEN_LIVE,  0, &b_test },
    { "DIP source",       dipsrc_names, 2, 0, WHEN_RESET, "cps1.set_dipsrc" },
    { "DIP A high",       nib_names,   16, 15, WHEN_RESET, "cps1.dip_a_hi" },
    { "DIP A low",        nib_names,   16, 15, WHEN_RESET, "cps1.dip_a_lo" },
    { "DIP B high",       nib_names,   16, 15, WHEN_RESET, "cps1.dip_b_hi" },
    { "DIP B low",        nib_names,   16, 15, WHEN_RESET, "cps1.dip_b_lo" },
    { "DIP C high",       nib_names,   16, 15, WHEN_RESET, "cps1.dip_c_hi" },
    { "DIP C low",        nib_names,   16, 15, WHEN_RESET, "cps1.dip_c_lo" },
    { "FM level",         fm_names,     5, 2, WHEN_LIVE,  0, &b_fm, 0, "audio" },
    { "PCM level",        pcm_names,    5, 2, WHEN_LIVE,  0, &b_pcm, 0, "audio" },
    { "FX level",         fx_names,     4, 3, WHEN_LIVE,  0, &b_fx, 0, "audio" },
    { "Joystick ports",   swap_names,   2, 0, WHEN_LIVE,  0, &b_swap, 0, "input" },
    { "Pad map",          padmap_names, 2, 0, WHEN_LIVE,  "pad.set_map", 0, 0, "input" },
};

// The USB pads: PAD1 / PAD2 are the machine's words (cps_pad.v): b0 right, 1 left, 2 down, 3 up, 4-9 buttons 1-6 (on the 6 button panel: top row LP MP HP, bottom row LK MK HK),
// 10 Start, 11 Coin, 12 Service. The default map is by POSITION (pad.h: roles, resolved per pad; an Xbox pad's A B X Y LB RB Back Start): X Y RB = buttons 1 2 3 (the punch row),
// A B LB = buttons 4 5 6 (the kick row; the triggers are no role, "Map buttons" can put RT / LT on a button), Start = Start, Back = Coin, the D-pad and the left stick = the directions.
static const char *const padbtn_names[13] = { "Right", "Left", "Down", "Up", "Button 1", "Button 2", "Button 3", "Button 4", "Button 5", "Button 6", "Start", "Coin", "Service" };
static const uint8_t padbtn_def[13] = { PAD_SRC_RIGHT, PAD_SRC_LEFT, PAD_SRC_DOWN, PAD_SRC_UP,
                                        PAD_ROLE_LEFT, PAD_ROLE_TOP, PAD_ROLE_R,              // X Y RB
                                        PAD_ROLE_BOTTOM, PAD_ROLE_RIGHT, PAD_ROLE_L,          // A B LB
                                        PAD_ROLE_START, PAD_ROLE_SELECT, PAD_SRC_NONE };
static const PadSpec pad_spec = { { CPS_PAD1, CPS_PAD2 }, 13, padbtn_names, padbtn_def };

// ---- video system: picture_set_system ONLY (no C64_VIDEOFORMAT write: sys_clk stays PAL, HDMI 60 Hz is a true 59.8 Hz) and VMODE b0 = the idle raster's 60 Hz / av_v60 (its own register:
// a reg_bind register would be rewritten at the next settings commit). 0 PAL 50, 1 NTSC 60, 2 PAL-60.
static const ArgSpec vsys_arg[] = { ARG_INT("value", 0, 2) };
static int op_set_vsys(CoreCtx *c, const OpArgs &a, OpOut &)
{
    const int v = a.i(0);
    picture_set_system(c, v == 1 ? VID_SYS_NTSC60 : v == 2 ? VID_SYS_PAL60 : VID_SYS_PAL50);
    c->io->wr(CPS_VMODE, v != 0 ? 1 : 0);
    return OPE_OK;
}

// ---- DIP switches: the settings keep a source and six nibbles; the three bytes are written into the core at every release (the machine is held then)
static const ArgSpec dipsrc_arg[] = { ARG_INT("value", 0, 1) };
static const ArgSpec nib_arg[] = { ARG_INT("value", 0, 15) };
static int op_set_dipsrc(CoreCtx *c, const OpArgs &a, OpOut &)
{
    cps_state(c)->dip_mode = a.i(0);
    return OPE_OK;
}
static int set_nib(CoreCtx *c, int k, const OpArgs &a)
{
    cps_state(c)->nib[k] = (uint8_t)a.i(0);
    return OPE_OK;
}
static int op_dip_a_hi(CoreCtx *c, const OpArgs &a, OpOut &) { return set_nib(c, 0, a); }
static int op_dip_a_lo(CoreCtx *c, const OpArgs &a, OpOut &) { return set_nib(c, 1, a); }
static int op_dip_b_hi(CoreCtx *c, const OpArgs &a, OpOut &) { return set_nib(c, 2, a); }
static int op_dip_b_lo(CoreCtx *c, const OpArgs &a, OpOut &) { return set_nib(c, 3, a); }
static int op_dip_c_hi(CoreCtx *c, const OpArgs &a, OpOut &) { return set_nib(c, 4, a); }
static int op_dip_c_lo(CoreCtx *c, const OpArgs &a, OpOut &) { return set_nib(c, 5, a); }

static void dip_bytes(CpsState *st, uint8_t out[3])
{
    for (int i = 0; i < 3; i++) {
        out[i] = st->dip_mode ? (uint8_t)(st->nib[2 * i] << 4 | st->nib[2 * i + 1]) : st->dip_game[i];
    }
}

// ---- control ---------------------------------------------------------------------------------------------------------------
static int cps_init(CoreCtx *c, char *, int)
{
    c->io->wr(CPS_CTRL, CPS_CTRL_RESET_HOLD);
    c->io->mode_reset(true);
    cps_wr32(c->io, CPS_VRAM_BASE, CPS_DDR_BASE + CPS_W_VRAM);
    return 0;
}

// the machine stays held. release_core (boot.cc) does not pass the answer on: the start of a game takes it from release_why, every other release puts it up as the notice.
static int release_failed(CoreCtx *c, char *msg, int msglen, const char *why)
{
    CpsState *st = cps_state(c);
    if (why) {
        snprintf(msg, msglen, "%s", why);
    }
    snprintf(st->release_why, sizeof(st->release_why), "%s. The machine stays held.", msg);
    printf("[cps1] release: %s\n", st->release_why);
    c->io->wr(CPS_CTRL, CPS_CTRL_RESET_HOLD);
    if (!st->starting) {
        snprintf(c->notice, sizeof(c->notice), "%s", st->release_why);
        c->notice_pending = true;
    }
    return 1;
}

static bool wait_status(CoreCtx *c, uint8_t mask, uint32_t ms)
{
    const uint32_t t0 = c->io->now_ms();
    while (!(c->io->rd(CPS_STATUS) & mask)) {
        if (c->io->now_ms() - t0 > ms) {
            return false;
        }
        c->io->delay_ms(1);
    }
    return true;
}

// The last things before the machine runs: the PLL and the DDR2 bridge are up, the three DIP bytes in, the hold off; the gateware then replays the 64 header bytes into the game
// (status hdr_done) and the game starts.
static int cps_release(CoreCtx *c, char *msg, int msglen)
{
    CpsState *st = cps_state(c);
    CoreIo *io = c->io;
    st->release_why[0] = 0;
    if (!st->loaded) {
        return release_failed(c, msg, msglen, "CPS-1: no game loaded");
    }
    if (!wait_status(c, CPS_STATUS_PLL_LOCKED, 200)) {
        return release_failed(c, msg, msglen, "CPS-1 FATAL: the 48 MHz clock of the core is not locked");
    }
    // The bridge's tag sweep (mem_ready) only starts once the machine's reset is released (cps_core: rst48 = host reset | CTRL b0), and the header
    // replay waits for mem_ready in gateware. So: DIPs, then release, then wait for mem_ready and hdr_done. (First board run 2026-12-21:
    // waiting for mem_ready BEFORE the release deadlocked: "DDR2 bridge not ready".)
    uint8_t dip[3];
    dip_bytes(st, dip);
    io->wr(CPS_DIP_A, dip[0]);
    io->wr(CPS_DIP_B, dip[1]);
    io->wr(CPS_DIP_C, dip[2]);
    io->wr(CPS_CTRL, 0);
    io->mode_reset(false);
    if (!wait_status(c, CPS_STATUS_MEM_READY, 500)) {
        char buf[96];
        snprintf(buf, sizeof(buf), "CPS-1 FATAL: the DDR2 bridge of the core is not ready (status %02X)", (unsigned)io->rd(CPS_STATUS));
        return release_failed(c, msg, msglen, buf);
    }
    if (!wait_status(c, CPS_STATUS_HDR_DONE, 500)) {
        char buf[96];
        snprintf(buf, sizeof(buf), "CPS-1 FATAL: the header replay did not finish (status %02X)", (unsigned)io->rd(CPS_STATUS));
        return release_failed(c, msg, msglen, buf);
    }
    printf("[cps1] released: DIP %02X %02X %02X (%s)\n", dip[0], dip[1], dip[2], st->dip_mode ? "manual" : st->dip_known ? "the game's defaults" : "all off, the game is not in the table");
    return 0;
}

// ---- games -------------------------------------------------------------------------------------------------------------------
static const char *base_name(const char *path, char *buf, int buflen, bool strip_ext)
{
    const char *s = strrchr(path, '/');
    s = s ? s + 1 : path;
    snprintf(buf, buflen, "%s", s);
    if (strip_ext) {
        char *dot = strrchr(buf, '.');
        if (dot) {
            *dot = 0;
        }
    }
    return buf;
}

// One .rom: hold, load (header + payload, read back), plan into the core, then the shared tail (settings, reset wait, release). 0 or the reason in msg.
static int run_file(CoreCtx *c, const char *path, char *msg, int msglen)
{
    MediaLoading loading(c);
    CpsState *st = cps_state(c);
    CpsPlan plan;
    uint32_t ms = 0;
    cps_init(c, msg, msglen);                                        // from here on the old game is gone
    c->program_loaded = false;
    st->loaded = false;
    st->path[0] = 0;
    c->io->delay_ms(2);
    if (cps_load(c, path, &plan, msg, msglen, &ms) || cps_write_plan(c->io, plan, msg, msglen)) {
        mount_notify(c, 0);                                          // the slot is empty
        return 1;
    }
    base_name(path, st->name, sizeof(st->name), true);
    snprintf(st->path, sizeof(st->path), "%s", path);
    st->plan = plan;
    st->dip_known = cps_dip_lookup(st->name, st->dip_game);
    st->loaded = true;
    c->program_loaded = true;
    printf("[cps1] %s: %u KB in %u ms; Z80 +%X, OKI +%X, graphics +%X; DIP defaults %s (%02X %02X %02X)%s\n", st->name, (unsigned)(plan.payload >> 10), (unsigned)ms,
           (unsigned)plan.snd_off, (unsigned)plan.pcm_off, (unsigned)plan.gfx_off, st->dip_known ? "from the table" : "unknown: all off", st->dip_game[0], st->dip_game[1], st->dip_game[2],
           plan.odd_entries ? "; header entries 3/4 are not empty: not a plain CPS-1 image?" : "");
    st->starting = true;
    st->release_why[0] = 0;
    int rc = boot_finish(c, msg, msglen);
    st->starting = false;
    if (!rc && st->release_why[0]) {
        snprintf(msg, msglen, "%s", st->release_why);
        return 1;
    }
    if (!rc && !st->dip_known && !st->dip_mode) {
        snprintf(msg, msglen, "%s: not in the table of DIP defaults, all switches are off (set DIP source = Manual)", st->name);
    }
    return rc;
}

static int op_run(CoreCtx *c, const OpArgs &a, OpOut &o) { return run_file(c, a.s(0), o.msg, o.msglen) ? OPE_FAILED : OPE_OK; }
static const ArgSpec run_args[] = { ARG_PATH("path") };

static int op_reload(CoreCtx *c, const OpArgs &, OpOut &o)
{
    CpsState *st = cps_state(c);
    if (!st->path[0]) {
        snprintf(o.msg, o.msglen, "No game loaded: choose a .rom file in Library (F3)");
        return OPE_FAILED;
    }
    char path[FS_PATH_MAX];
    snprintf(path, sizeof(path), "%s", st->path);
    return run_file(c, path, o.msg, o.msglen) ? OPE_FAILED : OPE_OK;
}

// S13: registers, VRAM, the newest frame and two pieces of the .rom as they stand in the DDR2, into one file on the stick (cps1dump.cc; the machine is not touched)
static int op_debug_dump(CoreCtx *c, const OpArgs &, OpOut &o)
{
    char path[64];
    uint32_t bytes = 0;
    if (cps_dump(c, path, sizeof(path), &bytes, o.msg, o.msglen)) {
        printf("[cps1] %s\n", o.msg);
        return OPE_FAILED;
    }
    snprintf(o.msg, o.msglen, "Debug dump written: %s (%u KB)", path, (unsigned)(bytes >> 10));
    printf("[cps1] %s\n", o.msg);
    return OPE_OK;
}

// S14: a pattern of the application's own into the top 16 KB of VRAM, which the game never writes: the dump says whether something else did (cps1dump.cc)
static int op_vram_marker(CoreCtx *c, const OpArgs &, OpOut &o)
{
    const int rc = cps_vram_marker(c, o.msg, o.msglen);
    printf("[cps1] %s\n", o.msg);
    return rc ? OPE_FAILED : OPE_OK;
}

// S15: the DDR2 echo test of the core (cps1dump.cc, rtl/cps_mem.v). The test needs the machine held: a running game's state is kept for the dump, the game is held,
// tested and started again (it begins anew).
static int op_echo_test(CoreCtx *c, const OpArgs &, OpOut &o)
{
    CpsState *st = cps_state(c);
    const bool running = st->loaded && !(c->io->rd(CPS_CTRL) & CPS_CTRL_RESET_HOLD);
    if (running) {
        cps_echo_snapshot(c->io);
    }
    c->io->wr(CPS_CTRL, CPS_CTRL_RESET_HOLD);
    c->io->delay_ms(5);
    const int rc = cps_echo_run(c, o.msg, o.msglen);
    printf("[cps1] %s\n", o.msg);
    if (running) {
        char why[96] = "";
        cps_release(c, why, sizeof(why));                  // a failure puts up its own notice
    }
    return rc ? OPE_FAILED : OPE_OK;
}

static const char *game_name(CoreCtx *c)
{
    CpsState *st = cps_state(c);
    return st->loaded ? st->name : 0;
}

// the game slot for the stored mounts: the .rom file's path; emptying it holds the machine and leaves it with no program
static const char *const slot_names[] = { "Game" };
static const char *slot_spec(CoreCtx *c, int)
{
    CpsState *st = cps_state(c);
    return st->loaded && st->path[0] ? st->path : 0;
}
static int slot_mount(CoreCtx *c, int, const char *spec, char *msg, int msglen)
{
    return run_file(c, spec, msg, msglen);
}
static int slot_eject(CoreCtx *c, int, char *msg, int msglen)
{
    CpsState *st = cps_state(c);
    cps_init(c, msg, msglen);
    c->program_loaded = false;
    st->loaded = false;
    st->path[0] = 0;
    mount_notify(c, 0);
    return 0;
}
static const MountSlots mount_slots = { 1, slot_names, slot_spec, slot_mount, slot_eject };

// ---- menu --------------------------------------------------------------------------------------------------------------------
static const OpBind run_bind[] = { B_FILE("path") };

static const Task tasks[] = {      // Reset and Restart Core are the base's (SDK 0.9.0, T366); their number stands in cps1_desc below
    { "Reload the game",   "cps1.reload",        0, 0, true },
    { "DDR2 echo test",    "cps1.echo_test",     0, 0, false },
    { "VRAM marker test",  "cps1.vram_marker",   0, 0, false },
    { "Save debug dump",   "cps1.debug_dump",    0, 0, false },
    { "Map buttons, pad 1", "menu.pad_map_1",    0, 0, false, 0, 0, false, 0, "input" },
    { "Map buttons, pad 2", "menu.pad_map_2",    0, 0, false, 0, 0, false, 0, "input" },
};
static const FileAction rom_actions[] = { { "Run", "cps1.run", run_bind, 1, true } };
static const FileType filetypes[] = { { ".rom", rom_actions, 1 } };
static const MediaSlot media[] = { { "Game", "cps1.game.image", 0, 0, 0, 0, ".rom", "Run", 0, "Reload the game" } };

static const MemMap cps_mem = { 0, 0, false, "The CPS-1's RAMs are in the core's DDR2 window behind a cache; no window of the application reaches them" };

static void cps_register(OpRegistry &r)
{
    r.contributor("cps1");
    MEM_OPS(r, cps_mem, 0xFFFFFF);
    r.add_op("cps1.set_vsys", vsys_arg, 1, op_set_vsys);
    r.add_op("cps1.set_dipsrc", dipsrc_arg, 1, op_set_dipsrc);
    r.add_op("cps1.dip_a_hi", nib_arg, 1, op_dip_a_hi);
    r.add_op("cps1.dip_a_lo", nib_arg, 1, op_dip_a_lo);
    r.add_op("cps1.dip_b_hi", nib_arg, 1, op_dip_b_hi);
    r.add_op("cps1.dip_b_lo", nib_arg, 1, op_dip_b_lo);
    r.add_op("cps1.dip_c_hi", nib_arg, 1, op_dip_c_hi);
    r.add_op("cps1.dip_c_lo", nib_arg, 1, op_dip_c_lo);
    r.add_op("cps1.run", run_args, 1, op_run);
    r.add_op("cps1.reload", 0, 0, op_reload);
    r.add_op("cps1.debug_dump", 0, 0, op_debug_dump);
    r.add_op("cps1.vram_marker", 0, 0, op_vram_marker);
    r.add_op("cps1.echo_test", 0, 0, op_echo_test);
    r.add_state("cps1.game.image", game_name);
}

static const char *const caps[] = { "cartridge", "pad" };

extern const CoreDesc cps1_desc;
const CoreDesc cps1_desc = {
    { 'C', 'P', 'S', '1' },
    "Capcom CPS-1",
    "Capcom CPS-1",
    "CPS-1",
    "cps1",
    "CPS-1 Settings",
    1,
    0, 0,
    settings, 16,
    tasks, 6,
    filetypes, 1,
    media, 1,
    // 384 x 224 at scale 3 is 1152 x 672, centred on 1920 x 1080; four frame buffers 1 MB apart at the DDR2 window's 13 MB
    { 384, 224, 3, 384, 204, CPS_DDR_BASE + CPS_W_FB, CPS_FB_STRIDE_B, 4, CPS_FB_LATEST, CPS_FRAME_SEQ, CPS_FB_BASE, CPS_FB_STRIDE },
    { CPS_STATUS, CPS_STATUS_HELD, 200 },
    cps_init, cps_release, 0, 20,
    "pad.poll", 16, false,
    "Choose a .rom file in Library (F3)", ".rom",
    cps_register,
    caps, 2,
    false,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,     // id_shared ... own_volume
    &pad_spec,
    0, false,                                  // live_ms, menu_first
    0, 0,                                      // media_flush, media_pending: the game has no save
    &mount_slots,
    &hk_console,
    0, true, 0,                                // alt_video, no_tone, rom_key
    "Video system,DIP source",                 // machine_info
};
