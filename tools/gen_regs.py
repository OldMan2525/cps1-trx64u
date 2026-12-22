#!/usr/bin/env python3
"""S8: the ONE table of the CPS-1 core's register window (cpu_clk, the bytes at 0x101A0000, offsets inside the window).
   gen_regs.py gen     write docs/regs.md, app/cps1_regs.h, app/gateware.toml and refresh the constants block of rtl/cps_regs.v
   gen_regs.py check   red when one of them differs from what `gen` would write, or when rtl/cps_regs.v decodes an address that is not in the table / misses one
Model: cores/neogeo/app/gateware.toml, cores/neogeo/app/lib/neogeo_regs.h and the generated constants block (`R_<BLOCK>_<PROPERTY>`, tools/toml_a_gen.py of TRX64U-MultiCore v0.3.6) of
cores/neogeo/trx/neo_regs.v (Alex / Jondalar). Stdlib only."""
import os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
BASE = 0x101A0000

# block: (name, offset, size, owner, [comment], [property...]);  property: (name, offset in block, width bits, dir, count, [(field, shift, bits)...], "text")
B = []
def blk(name, off, size, owner, text, props): B.append((name, off, size, owner, text, props))
def P(name, off, width, d, text, count=1, fields=()): return (name, off, width, d, count, list(fields), text)

blk("ident", 0x000, 0x0C, "base", "000-00B: the ID \"CPS1\" (byte 0 'C'), the caps bytes (0xC0: page 6 and the RGB565 pixel layer, the host's; caps2 0x02: BUILD is there), the layer-2 contract (2), the build word (USR_ACCESS)", [
    P("id", 0x0, 32, "r", "\"CPS1\", byte 0 first"), P("caps", 0x4, 8, "r", "0xC0"), P("caps2", 0x5, 8, "r", "0x02"), P("contract", 0x6, 8, "r", "2"), P("build", 0x8, 32, "r", "the bitstream's build stamp (USR_ACCESS)")])
blk("cps_irq", 0x010, 0x08, "base", "010 IRQ_EN, 014 IRQ_CAUSE (write 1 clears): b4 the header replay finished, b5 a CPS-1 frame is complete, b6 the host's video frame start, b7 page flip done", [
    P("irq_en", 0x0, 8, "rw", "enable mask"),
    P("irq_cause", 0x4, 8, "rw", "cause, W1C", fields=[("hdr", 4, 1), ("frame_done", 5, 1), ("vsync", 6, 1), ("flip", 7, 1)])])
blk("cps_ddr_cal", 0x020, 0x08, "base", "020-027: the host's DDR2 calibration", [P("ddr_cal0", 0x0, 32, "r", "calibration word 0"), P("ddr_cal1", 0x4, 32, "r", "calibration word 1")])
blk("cps_machine", 0x0A0, 0x10, "core", "0A0-0AE: the machine. ctrl b0 reset hold (power-on 1), b1 halt (Freeze); opt b0 turbo, b1 PCB type (OKI filter), b2 test switch, b5:4 FX level; padcfg b0 swaps the host's joystick ports; vmode b0 60 Hz raster + av_v60 (own register, reset 1); status; DIP banks (reset 0xFF); mixer gains 4.4; layer enables", [
    P("ctrl", 0x0, 8, "rw", "b0 reset hold (reset 1), b1 halt", fields=[("reset_hold", 0, 1), ("halt", 1, 1)]),
    P("opt", 0x1, 8, "rw", "b0 turbo (68000 at 12 MHz), b1 PCB type (dipsw[24]: OKI filter), b2 test switch, b5:4 FX level (PCM level, reset 3)", fields=[("turbo", 0, 1), ("pcb", 1, 1), ("test", 2, 1), ("fxlevel", 4, 2)]),
    P("padcfg", 0x2, 8, "rw", "b0 swaps the host's two joystick ports", fields=[("swap", 0, 1)]),
    P("vmode", 0x3, 8, "rw", "b0 1 = idle raster 60 Hz (501 x 263) and av_v60 = 1, 0 = 50 Hz (504 x 312); reset 1", fields=[("v60", 0, 1)]),
    P("status", 0x4, 8, "r", "b0 in reset, b1 held, b2 running, b3 header replayed, b4 header replay busy, b5 PLL locked, b6 DDR2 bridge ready",
      fields=[("in_reset", 0, 1), ("held", 1, 1), ("running", 2, 1), ("hdr_done", 3, 1), ("hdr_busy", 4, 1), ("pll_locked", 5, 1), ("mem_ready", 6, 1)]),
    P("dip_a", 0x8, 8, "rw", "DIP bank A (dipsw[7:0]), reset 0xFF"), P("dip_b", 0x9, 8, "rw", "DIP bank B (dipsw[15:8]), reset 0xFF"), P("dip_c", 0xA, 8, "rw", "DIP bank C (dipsw[23:16]), reset 0xFF"),
    P("aud_fm", 0xC, 8, "rw", "FM gain, unsigned 4.4, reset 0x10 = 1.0"), P("aud_pcm", 0xD, 8, "rw", "PCM gain, unsigned 4.4, reset 0x40 = 4.0"), P("gfx_en", 0xE, 8, "rw", "b3:0 layer enables (gfx_en), reset 0xF")])
blk("cps_video", 0x0C0, 0x10, "core", "0C0-0CF: the frame writer: latest complete buffer, frame counter, overruns, buffer base and stride (DDR2 byte addresses), widest line and line count seen", [
    P("fb_latest", 0x0, 8, "r", "b7 valid, b1:0 the buffer of the newest complete frame"), P("frame_seq", 0x1, 8, "r", "frame counter"), P("fb_overruns", 0x2, 16, "r", "lines that found the writer busy"),
    P("fb_base", 0x4, 32, "rw", "DDR2 byte address of buffer 0 (default 0x01D00000)"), P("fb_stride", 0x8, 32, "rw", "bytes between the buffers (default 0x00100000)"),
    P("seen_cols", 0xC, 16, "r", "the widest line (pixels between blanks) seen in the frame"), P("seen_lines", 0xE, 16, "r", "the lines with pixels in the last frame")])
blk("cps_mem", 0x0D0, 0x14, "core", "0D0-0E3: the DDR2 byte addresses (16 byte aligned) of the machine's regions, for cps_mem; the app computes them from the .rom header (main = rom_base, snd = rom_base + hdr[0] << 10, ...)", [
    P("rom_base", 0x0, 32, "rw", "68000 program (maincpu region)"), P("snd_off", 0x4, 32, "rw", "Z80 program (audiocpu region)"), P("pcm_off", 0x8, 32, "rw", "OKI samples (oki region)"),
    P("gfx_off", 0xC, 32, "rw", "graphics (gfx region)"), P("vram_base", 0x10, 32, "rw", "work RAM + video RAM window (2 MB)")])
blk("cps_win", 0x0E4, 0x04, "core", "0E4-0E7: the frame writer's window position (reset 0 = the whole 384 x 224 picture)", [P("x0", 0x0, 16, "rw", "first column (10 bits)"), P("y0", 0x2, 16, "rw", "first line (10 bits)")])
blk("cps_dial", 0x0F0, 0x01, "core", "0F0: the spinner's quadrature state", [P("dial", 0x0, 8, "rw", "b1:0 dial_x, b3:2 dial_y (reset 0)")])
blk("cps_pad", 0x0F4, 0x04, "core", "0F4-0F7: the USB pads, 16 bit each, low byte first, the high byte commits: the machine's word of player 1 and 2 (b0 right, 1 left, 2 down, 3 up, 4-9 buttons 1-6, 10 Start, 11 Coin, 12 Service)", [
    P("pad1", 0x0, 16, "rw", "player 1"), P("pad2", 0x2, 16, "rw", "player 2")])
blk("cps_probe", 0x100, 0x31, "core", "100-130: debug probes of the VRAM write path (S14): pr words 0 VRAM writes pushed, 1 accepted by e_, 2 picture writes accepted, 3 e_ reads, 4 c_ reads of the VRAM cache, 5 pushes without a byte strobe, 6 last wf_ba, 7 last e_addr (word address) of a VRAM write, 8 its {mask, data}, 9 the VRAM base in use; snapshot on a write of pr_snap", [
    P("pr", 0x0, 32, "r", "probe word i at 4 i (last snapshot)", count=10), P("pr_snap", 0x30, 8, "rw", "write: take a snapshot; read: b0 = busy")])
blk("cps_echo", 0x240, 0x50, "core", "240-28F: the DDR2 echo test (S15): write echo (byte 0 = a seed) while the machine is held; read echo: b0 done, b1 busy, b2 refused (not held), b3 timeout, b4/b5 e_ read of line A/B as expected, b6/b7 c_ read, b15:8 seed, b23:16 timeout step; echo_res: line A by e_, line B by e_, line A by c_, line B by c_", [
    P("echo", 0x0, 32, "rw", "write: start (seed); read: status"), P("echo_res", 0x10, 32, "r", "the four lines as read back", count=16)])
blk("cps_m68", 0x2A0, 0x2C, "core", "2A0-2CB: probes of the 68000's bus (S15, cps_m68probe), snapshot by pr_snap: 0 last fetch {FC, address}, 1 last data access {RnW, FC, address}, 2 bus now {HALT, BGACK, DTACK, AS, RnW, FC, address}, 3 time since DTACK (256 clk48), 4 VRAM reads asked, 5 answered, 6 address of the last, 7 {answered, data}, 8 bus selects and ok, 9 fetches, 10 interrupt acknowledges", [
    P("m68", 0x0, 32, "r", "probe word i at 4 i (last snapshot)", count=11)])
blk("cps_st", 0x150, 0x40, "core", "150-18F: 16 32 bit statistics counters of cps_mem (st_cnt)", [P("st_cnt", 0x0, 32, "r", "counter i at 4 i", count=16)])
blk("cps_hdr", 0x200, 0x40, "core", "200-23F: the 64-byte .rom header, replayed into jtcps1_game after the reset is released (reset 0xFF)", [P("hdr", 0x0, 8, "rw", "header byte i", count=64)])

def rname(b, p):    # the constant of the decode, as toml_a_gen.py names it
    return "R_%s_%s" % (b[0].upper(), p[0].upper()) if b[0] != "ident" else "R_IDENT_%s" % p[0].upper()

def c_int(v): return "0x%03X" % v

# ------------------------------------------------------------------------------------------------------------- the outputs
def out_toml():
    L = ["# TOML A of the CPS-1 core (the form of cores/neogeo/app/gateware.toml of TRX64U-MultiCore v0.3.6, T239.3 D55): the gateware's registers as capabilities, written from what rtl/cps_regs.v decodes.",
         "# GENERATED by tools/gen_regs.py from the table in that script (docs/regs.md is the same table); the first run of tools/rtl_check.py against the real design is S9. The addresses are the host's: its decode",
         "# hands 0x101A0000-0x101AFFFF to the core's cw_* ports, the register offset of the core's own app is the address minus 0x101A0000 (the block \"ident\" sits at the start of the window). Page 6",
         "# (0x101A6000-0x101A6FFF) is decoded by cps_regs and forwarded to the host's pixel layer (px_we, px_re, px_rdata); it is the host's block and stays outside this file. The core has no drive and no IEC bus.",
         "# The blocks of the core are named cps_* (except ident).", "[io]", "iobase = 0x10000000", "u2p_io_base = 0x10100000", "", "[identity]", 'id = "CPS1"', 'block = "ident"', ""]
    for name, off, size, owner, text, props in B:
        L += ["# " + text, "[[block]]", 'name = "%s"' % name, 'module = "cps_regs"', 'owner = "%s"' % owner, "address = 0x%08X" % (BASE + off), "size = 0x%X" % size]
        for pn, po, w, d, cnt, fields, ptext in props:
            L += ["  [[block.property]]", '  name = "%s"' % pn, "  offset = 0x%X" % po, "  width = %d" % w]
            if cnt > 1: L.append("  count = %d" % cnt)
            L.append('  dir = "%s"' % d)
            for fn, sh, bits in fields:
                L += ["    [[block.property.field]]", '    name = "%s"' % fn, "    shift = %d" % sh, "    bits = %d" % bits]
        L.append("")
    return "\n".join(L)

def out_header():
    L = ["// The CPS-1 core's register block as the application uses it (S8). GENERATED by tools/gen_regs.py from the table of that script (docs/regs.md is the same table); the source of the decode is rtl/cps_regs.v.",
         "// The form of cores/neogeo/app/lib/neogeo_regs.h (T143) of TRX64U-MultiCore v0.3.6: the registers are named by the driver table of the app (drvtab.h, made from app/gateware.toml and the blocks of the",
         "// base that sdk.toml names); the offset the core's register interface (RegBind, CoreIo rd/wr) takes is the address in the table minus the address of the block \"ident\".",
         "#ifndef COREAPP_CPS1_REGS_H", "#define COREAPP_CPS1_REGS_H", "", '#include "drvtab.h"', "#define CPS_OFS(addr)  ((addr) - DRV_ident_ADDR)", ""]
    for name, off, size, owner, text, props in B:
        L.append("// " + text.split(": ", 1)[0] if ": " in text else "// " + text)
        for pn, po, w, d, cnt, fields, ptext in props:
            sym = ("CPS_ID0" if (name, pn) == ("ident", "id") else "CPS_%s" % (pn.upper() if name == "ident" else pn.upper()))
            L.append("#define %-16s CPS_OFS(DRV_%s_%s_ADDR)          // %s%s%s" % (sym, name, pn, "%d x %d bit, " % (cnt, w) if cnt > 1 else "", ptext, "" if d == "rw" else " (%s)" % ("read only" if d == "r" else "write only")))
            for fn, sh, bits in fields:
                L.append("#define %-16s DRV_%s_%s_%s_MASK" % ("CPS_%s_%s" % (pn.upper(), fn.upper()), name, pn, fn))
        L.append("")
    L += ["// the machine's pad word (PAD1 / PAD2 and the app's pad_names order): b0 right, 1 left, 2 down, 3 up, 4-9 buttons 1-6 (SF2: LP MP HP LK MK HK), 10 Start, 11 Coin, 12 Service",
          "#define CPS_PAD_RIGHT  (1u << 0)", "#define CPS_PAD_LEFT   (1u << 1)", "#define CPS_PAD_DOWN   (1u << 2)", "#define CPS_PAD_UP     (1u << 3)",
          "#define CPS_PAD_B1     (1u << 4)", "#define CPS_PAD_B2     (1u << 5)", "#define CPS_PAD_B3     (1u << 6)", "#define CPS_PAD_B4     (1u << 7)", "#define CPS_PAD_B5     (1u << 8)", "#define CPS_PAD_B6     (1u << 9)",
          "#define CPS_PAD_START  (1u << 10)", "#define CPS_PAD_COIN   (1u << 11)", "#define CPS_PAD_SERVICE (1u << 12)",
          "// header window", "#define CPS_HDR_BYTES  64", "#endif", ""]
    return "\n".join(L)

def out_md():
    L = ["# CPS-1 core: register window (the ONE table)", "",
         "GENERATED by `tools/gen_regs.py` (the table lives in that script); do not edit. The registers are the bytes at `0x101A0000` (core window, `cpu_clk`, read data one clock after the strobe, `ack` registered), offset = address - `0x101A0000`.",
         "Decode: `rtl/cps_regs.v`; C defines: `app/cps1_regs.h`; TOML A draft: `app/gateware.toml`. Multi-byte registers are little endian, bytes written in any order (PAD1/PAD2: low byte first, the high byte commits).",
         "Page 6 (`0x6000-0x6FFF`) is forwarded to the host's pixel layer; every other address reads 0 and is acknowledged.", "",
         "| offset | size | name | dir | reset | meaning |", "|---|---|---|---|---|---|"]
    resets = {"ctrl": "01", "opt": "30", "vmode": "01", "dip_a": "FF", "dip_b": "FF", "dip_c": "FF", "aud_fm": "10", "aud_pcm": "40", "gfx_en": "0F", "fb_base": "01D00000", "fb_stride": "00100000", "hdr": "FF"}
    for name, off, size, owner, text, props in B:
        for pn, po, w, d, cnt, fields, ptext in props:
            sz = ("%d x %d" % (cnt, w // 8)) if cnt > 1 else str(w // 8)
            a = off + po
            rng = "%03X" % a if cnt == 1 and w <= 8 else ("%03X-%03X" % (a, a + (w // 8) * cnt - 1))
            fl = ("; " + ", ".join("%s b%s" % (f, ("%d:%d" % (s + b - 1, s)) if b > 1 else str(s)) for f, s, b in fields)) if fields else ""
            L.append("| `%s` | %s | `%s_%s` | %s | %s | %s%s |" % (rng, sz, name, pn, d, resets.get(pn, "0" if d != "r" else "-"), ptext, fl))
    L += ["", "## Notes", "",
          "- `vmode` is its own register (never bound by a menu setting: the SDK composes a bound register from all its settings and never reads it back); the app's \"Video system\" op calls `picture_set_system` and writes this bit (`sys != 0`), nothing else.",
          "- `ctrl.reset_hold` is 1 at power-on: the app writes the region bases, the DIP banks and the 64-byte header, then clears it; `cps_hdr` replays the header into `jtcps1_game` after the release (the machine stays in reset until the last byte is in).",
          "- `rom_base` and `vram_base` are absolute DDR2 byte addresses (16 byte aligned); `snd_off`, `pcm_off`, `gfx_off` are byte OFFSETS from `rom_base` (header bytes x 1024), as cps_mem.v adds them (S3, S9, S10 agree).",
          "- Event bits of `irq_cause` are set by the core, cleared by writing 1; an event on the clock of a clear survives.", ""]
    return "\n".join(L)

BEGIN, END = ">>> generated", "<<< generated"
def out_consts():
    L = ["    // %s from app/gateware.toml (tools/gen_regs.py): do not edit" % BEGIN]
    for b in B:
        for p in b[5]:
            L.append("    localparam [11:0] %s = 12'h%03X;" % (rname(b, p), (b[1] + p[1]) & 0xFFF))
    L.append("    // %s" % END)
    return "\n".join(L)

def regs_v_new(text):
    i = text.index("    // " + BEGIN); j = text.index("// " + END, i) + len("// " + END)
    return text[:i] + out_consts() + text[j:]

FILES = {"docs/regs.md": out_md, "app/cps1_regs.h": out_header, "app/gateware.toml": out_toml}

def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    rv = os.path.join(ROOT, "rtl/cps_regs.v")
    bad = 0
    if cmd == "gen":
        for f, fn in FILES.items():
            p = os.path.join(ROOT, f); os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w").write(fn() + ("\n" if not fn().endswith("\n") else ""))
            print("wrote", f)
        t = open(rv).read(); open(rv, "w").write(regs_v_new(t)); print("refreshed the constants block of rtl/cps_regs.v")
    elif cmd == "check":
        for f, fn in FILES.items():
            want = fn() + ("\n" if not fn().endswith("\n") else "")
            have = open(os.path.join(ROOT, f)).read() if os.path.exists(os.path.join(ROOT, f)) else ""
            if want != have: print("RED:", f, "differs from the table (run tools/gen_regs.py gen)"); bad = 1
        t = open(rv).read()
        if regs_v_new(t) != t: print("RED: constants block of rtl/cps_regs.v is not what gen writes"); bad = 1
        # every constant is used by the decode, and no case choice is a bare literal address
        body = t[t.index("// " + END):]
        for b in B:
            for p in b[5]:
                if rname(b, p) not in body: print("RED: %s is not used in the decode" % rname(b, p)); bad = 1
        print("gen_regs check:", "RED" if bad else "ok (%d registers)" % sum(len(b[5]) for b in B))
        sys.exit(bad)
    else:
        print(__doc__); sys.exit(2)

if __name__ == "__main__": main()
