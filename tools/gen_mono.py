#!/usr/bin/env python3
"""S9 / S14: makes cores/cps1/mono (the flat host copy + the build recipe + core.toml of the CPS-1 large core) out of cores/snes/mono of MultiCore v0.3.7 (the last
tag that has the SNES and the Neo Geo; the tree the core is installed in is v0.4.0):
the host copy with the hdmi_out frame-buffer scan-out and `av_v60` (the large-core video path of notes/large-core-60hz-menu-recipe.md), renamed, with the recipe's fixes.
The Neo Geo's copy (the base up to S11) does not work on the A/V (analogue) port (user, 2026-12-22): its av_rgb / hdmi_out / hdmi_timing differ from the other large cores'.
    python3 -I tools/gen_mono.py <TRX tree root> --tpl <folder with cores/snes/mono and cores/neogeo/mono/stubs of v0.3.7> [--order N]      (scripts/s9.sh makes the folder with git archive)
Idempotent: cores/cps1/mono is rebuilt from the snes copy every time. Every edit must match exactly once, else this stops (the template changed: follow it by hand).
What differs from the template:
  * host/bootrom_pkg.vhd = host/bootrom_core_pkg.vhd of the tree (the CORE boot ROM, T320; git blob 886c4cff07...), NOT the template's fast-start ROM (blob fbd3547c: the host's "FTST" wait for JTAG
    hangs "Core program = Flash"). Checked by git blob hash.
  * host/pins.xdc: CONFIG_MODE SPIx1 + BITSTREAM.CONFIG.CONFIGRATE 16 (the template has them: verified, not edited), host/top.v: no `trng` instance (verified).
  * host/overlay.v: the two $readmemh paths. Every other host file is the SNES's (av_rgb #(.PORT(1)) with block RAM line buffers, AW 7 = 128 words a line; the CPS-1's 384 pixels are 48 words).
  * build_mono.tcl: reads cores/cps1/rtl/files.tcl (scripts/s1.sh) and layer2_cps1.v, the defines and include directories of the machine, sources cps_timing.tcl + cps_mem_timing.tcl after synthesis;
    TRX_STUB (the menu overlay stubbed out, 3.5 block RAM tiles) is added, with the stub of cores/neogeo/mono/stubs (the SNES's build has none).
  * core.toml: id cps1, "Capcom CPS-1", experimental, delivery cfw, order N (default 92).
  * build.sh: renamed; synth_ooc.tcl: written here."""
import hashlib, os, re, shutil, subprocess, sys

args = sys.argv[1:]
order = 92
if "--order" in args:
    i = args.index("--order"); order = int(args[i + 1]); del args[i:i + 2]
tpl = None
if "--tpl" in args:
    i = args.index("--tpl"); tpl = os.path.abspath(args[i + 1]); del args[i:i + 2]
if len(args) != 1 or not tpl:
    sys.exit(__doc__)
root = os.path.abspath(args[0])
src = os.path.join(tpl, "cores/snes/mono")
stub = os.path.join(tpl, "cores/neogeo/mono/stubs/overlay_stub.v")   # the SNES has no stubs; same overlay ports
dst = os.path.join(root, "cores/cps1/mono")
BOOT_BLOB = "886c4cff075681ba3df1a55db1cf78de51772815"     # host/bootrom_core_pkg.vhd of v0.3.6 to v0.4.0 (= v0.3.0's host ROM, the VC-20's): the core boot ROM
FTST_BLOB = "fbd3547c7e8f76670fa5f4fcff2971b01692b5d9"      # the fast-start ROM the neogeo / snes / pet copies carry

def die(m):
    sys.exit("gen_mono: " + m)

def blob(path):
    d = open(path, "rb").read()
    return hashlib.sha1(b"blob %d\0" % len(d) + d).hexdigest()

def sub1(text, a, b, what, regex=False):
    n = len(re.findall(a, text, re.S)) if regex else text.count(a)
    if n != 1:
        die("%s: expected exactly one match, found %d: %r" % (what, n, a[:70]))
    return re.sub(a, lambda m: b, text, flags=re.S) if regex else text.replace(a, b)

if not os.path.isdir(src):
    die("%s missing" % src)
if os.path.isdir(dst):
    shutil.rmtree(dst)
shutil.copytree(src, dst)
if not os.path.isfile(stub):
    die("%s missing" % stub)
os.makedirs(os.path.join(dst, "stubs"), exist_ok=True)
shutil.copyfile(stub, os.path.join(dst, "stubs", "overlay_stub.v"))

# ---------------------------------------------------------------- the host copy
hd = os.path.join(dst, "host")
core_rom = os.path.join(root, "host/bootrom_core_pkg.vhd")
if not os.path.isfile(core_rom):
    die("%s missing (the core boot ROM of the host release)" % core_rom)
if blob(core_rom) != BOOT_BLOB:
    die("host/bootrom_core_pkg.vhd is git blob %s, expected %s (v0.3.7): another host release? follow the recipe by hand" % (blob(core_rom)[:10], BOOT_BLOB[:10]))
if blob(os.path.join(hd, "bootrom_pkg.vhd")) != FTST_BLOB:
    print("gen_mono: note: the snes copy's bootrom_pkg.vhd is not the fast-start ROM %s any more (it is %s): replaced all the same" % (FTST_BLOB[:8], blob(os.path.join(hd, "bootrom_pkg.vhd"))[:8]))
shutil.copyfile(core_rom, os.path.join(hd, "bootrom_pkg.vhd"))
if blob(os.path.join(hd, "bootrom_pkg.vhd")) != BOOT_BLOB:
    die("bootrom_pkg.vhd copy differs")
pins = open(os.path.join(hd, "pins.xdc")).read()
for need in ("set_property CONFIG_MODE SPIx1 [current_design]", "set_property BITSTREAM.CONFIG.CONFIGRATE 16 [current_design]"):
    if pins.count(need) != 1:
        die("host/pins.xdc: %r is not there exactly once (the recipe: SPIx1 + CONFIGRATE 16)" % need)
top = open(os.path.join(hd, "top.v")).read()
if re.search(r"\btrng\b", top):
    die("host/top.v instantiates trng: replace it by `assign trng_rdata = 8'h00;` (recipe, v0.3.5 edit 3)")
if not re.search(r"\.av_v60\(av_v60\)", top):
    die("host/top.v does not connect layer 2's av_v60: this is not the large-core scan-out copy")
ov = os.path.join(hd, "overlay.v")                     # the overlay's two $readmemh paths point into this folder (mem/): the copy's own path
t = open(ov).read()
if t.count("../cores/snes/mono/host/mem/") != 2:
    die("host/overlay.v: expected the two $readmemh paths into cores/snes/mono/host/mem/, found %d" % t.count("../cores/snes/mono/host/mem/"))
open(ov, "w").write(t.replace("../cores/snes/mono/host/mem/", "../cores/cps1/mono/host/mem/"))
if "av_rgb #(.PORT(1)) avr (" not in open(os.path.join(hd, "hdmi_out.v")).read():
    die("host/hdmi_out.v: av_rgb #(.PORT(1)) not found (the A/V port's scan-out of the frame buffer)")
m = re.search(r"parameter AW\s*=\s*(\d+)", open(os.path.join(hd, "av_rgb.v")).read())
if not m or (1 << int(m.group(1))) < 48:
    die("host/av_rgb.v: AW does not hold the CPS-1's 48 words a line (384 pixels, 8 per 128 bit word)")
f = os.path.join(hd, "FROM")
t = open(f).read()
note = ("\nCPS-1 core (S9, S14 2026-12-22): this directory is the SNES's copy (cores/snes/mono/host of MultiCore v0.3.7; hdmi_out frame-buffer scan-out + av_v60) made by tools/gen_mono.py of the\n"
      "cps1-trx64u work repo (up to S11 it was the Neo Geo's, whose A/V port does not work). Differences: overlay.v's two $readmemh paths name cores/cps1/mono/host/mem; bootrom_pkg.vhd is\n"
      "host/bootrom_core_pkg.vhd of v0.3.7 (git blob 886c4cff07; the template carries the fast-start ROM, blob fbd3547c: the host's FTST wait hangs Core program = Flash,\n"
      "notes/large-core-60hz-menu-recipe.md). pins.xdc keeps CONFIG_MODE SPIx1 + CONFIGRATE 16, top.v has no trng (both verified). Nothing else differs from the SNES's copy.\n")
t = sub1(t, "\nFiles:\n", note + "\nFiles:\n", "host/FROM")      # before the file list: everything after "Files:" is the list (tools/check_large_copies.py)
open(f, "w").write(t)

# ---------------------------------------------------------------- build_mono.tcl
p = os.path.join(dst, "build_mono.tcl")
s = open(p).read()
s = sub1(s, r"\A(?:#[^\n]*\n)+(?=set part)",
         "# CPS-1: the Capcom CP System (jtcps1, jotego/jtcores) as a LARGE core - one full bitstream of the XC7A50T, no partition. GENERATED by tools/gen_mono.py of cps1-trx64u(-dev) from\n"
         "# @TPL@/mono/build_mono.tcl of MultiCore v0.3.7 (the flow of cores/zxnext/mono/build_mono.tcl, the generic flat build): the host top (mono/host/top.v, unchanged copy) and layer2_cps1\n"
         "# (as the module \"layer2\" top.v instantiates) in ONE design: no HD.RECONFIGURABLE, no pb_l1 / pb_l2 pblocks, no out-of-context checkpoints, no ICAP swap. Pins and timing constraints are the\n"
         "# host's own (mono/host/*.xdc); the core's own are cores/cps1/cps_timing.tcl + cps_mem_timing.tcl, applied after synthesis (the machine's 48 / 96 MHz clocks are the core's own PLLE2,\n"
         "# asynchronous to the host's clocks; the 68000 core's two-clock paths). Nothing under host/ is edited: Vivado's working directory is host/ and this script is read from cores/cps1/mono/.\n"
         "#\n"
         "# Environment (all optional):\n"
         "#   TRX_BUILD     output directory under host/ (default build_mono)\n"
         "#   TRX_STOP      synth | place | route (default route = also writes the bitstream)\n"
         "#   TRX_FEATURES  host blocks: a list of uci, jtag, streams (default \"jtag\": the DFX build's host)\n"
         "#   TRX_DEFS      extra Verilog defines for the whole design, space separated\n"
         "#   TRX_STUB      host modules replaced by a port-compatible stub (cores/cps1/mono/stubs): overlay (the generic core application never writes it: 3.5 block RAM tiles)\n"
         "# T164 3a Q1 (Alex, 2026-11-01: \"Copies instead.\"): the host files this build reads are this core's OWN COPY in cores/cps1/mono/host/ ($hd; mono/host/FROM says where they come from and what was edited).\n"
         "# Vivado's working directory stays host/ for the output directory and the ../vendor, ../tools, ../cores paths; no host file is read from it. Where a comment below says host/X, it means mono/host/X.\n",
         "header", regex=True)
s = sub1(s, "set snes   ../cores/snes\n", "set cps    ../cores/cps1\n", "set snes")
# TRX_STUB (not in the SNES's script): the host's file list into a variable, a named file replaced by its stub
m = re.findall(r"read_verilog \[list \$hd/top\.v .*?\$hd/dfx_decouple\.v\]\n", s, re.S)
if len(m) != 1:
    die("build_mono.tcl: the host's read_verilog list not found exactly once")
if "$hd/trx_tone.v" not in m[0]:
    die("build_mono.tcl: the host list has no trx_tone.v")
s = s.replace(m[0], "set host_v " + m[0][len("read_verilog "):] +
              "# a variant may leave a host block out: its file is replaced by a stub with the same ports\n"
              "if {[info exists ::env(TRX_STUB)]} {\n"
              "  foreach m $::env(TRX_STUB) {\n"
              "    set k [lsearch -exact $host_v $hd/$m.v]\n"
              "    if {$k < 0} { error \"TRX_STUB: no host file $m.v\" }\n"
              "    set host_v [lreplace $host_v $k $k $cps/mono/stubs/${m}_stub.v]\n"
              "    puts \"=== CPS1 mono: host block $m stubbed\"\n"
              "  }\n"
              "}\n"
              "read_verilog $host_v\n")
# layer 2: the machine's lists, the glue, layer2_cps1 as "layer2"
s = sub1(s, r"# layer 2: the machine as tools/snes_gen\.py makes it.*?read_verilog \[concat \[list \$snes/gen/snes\.v\][^\n]*\n",
         "# layer 2: the CPS-1 machine (cores/cps1/rtl/files.tcl, written by scripts/s1.sh: the vendored jtcps1 files, T80 as VHDL, fx68k's microcode tables and the colour LUT copied to the working\n"
         "# directory; cps_inc / cps_defs: include directories and defines of the machine), our glue (trx/), layer2_cps1.v becomes the module \"layer2\" that top.v instantiates (top.v passes no\n"
         "# parameters; REU_BASE keeps its default)\n"
         "source $cps/rtl/files.tcl\n"
         "foreach f $cps_mem { file copy -force $f [pwd] }\n"
         "set fh [open $cps/layer2_cps1.v]; set txt [read $fh]; close $fh\n"
         "set n [regsub {module layer2_cps1 } $txt {module layer2 } txt]\n"
         "if {$n != 1} { error \"layer2_cps1.v: 'module layer2_cps1 ' not found exactly once\" }\n"
         "set fh [open $bdir/layer2_mono.v w]; puts -nonewline $fh $txt; close $fh\n"
         "read_verilog -sv [concat $cps_v $cps_sv $cps_trx [list $bdir/layer2_mono.v]]\n"
         "read_vhdl -library work $cps_vhdl\n"
         "foreach d $cps_defs { lappend synth_defs -verilog_define $d }\n", "layer 2 block", regex=True)
s = sub1(s, "set incs [list $core $hd]", "set incs [list $core $hd {*}$cps_inc]", "include dirs")
s = sub1(s, "source $snes/core_timing.tcl\n", "source $cps/cps_timing.tcl\nsource $cps/cps_mem_timing.tcl\n", "timing")
s = sub1(s, "# the machine's multicycle paths (cells exist after synthesis): patterns begin with * and match .../snes/m/*\n",
         "# the core's clock group, the 68000's multicycle paths and the DDR2 bridge's crossings (the cells exist after synthesis; plain Tcl lines: the XDC parser drops control commands)\n", "timing comment")
# the rest of the names
s = s.replace("$snes/", "$cps/").replace("snes_mono.bit", "cps1_mono.bit").replace("cores/snes", "cores/cps1")
s = s.replace("=== T142 mono", "=== CPS1 mono").replace("@TPL@", "cores/snes")   # the header names the template by its path
left = re.findall(r"[^\n]*(?:snes|Super Nintendo|T142)[^\n]*", s.replace("cores/snes/mono/build_mono.tcl of MultiCore", ""))
if left:
    die("build_mono.tcl: names of the template are left: %r" % left[:3])
open(p, "w").write(s)

# ---------------------------------------------------------------- build.sh
p = os.path.join(dst, "build.sh")
s = open(p).read()
s = sub1(s, "CORE=snes\n", "CORE=cps1\n", "CORE")
s = s.replace("Build the Super Nintendo as a LARGE core (T142)", "Build the Capcom CPS-1 as a LARGE core (S9)").replace("the generic application (coreapp.bin of tools/build_coreapp.sh)", "the CPS-1's own app (cores/cps1/app)")
s = s.replace("snes", "cps1").replace("Super Nintendo", "CPS-1").replace("<coreapp.bin>", "<cps1.app>")
if re.search(r"snes|Super Nintendo|T142", s):
    die("build.sh: names of the template are left")
open(p, "w").write(s)
os.chmod(p, 0o755)

# ---------------------------------------------------------------- synth_ooc.tcl (rewritten: the file lists are the CPS-1's)
open(os.path.join(dst, "synth_ooc.tcl"), "w").write(
"""# CPS-1: a quick measurement of the machine + glue alone: synthesis out of context (no host, no pins), then the utilisation by module. Not a build step of the pipeline; the numbers it prints are the
# core's cost before the host is added (cores/cps1/mono/build_mono.tcl is the real build).
#   cd host && vivado -mode batch -source ../cores/cps1/mono/synth_ooc.tcl     (env TRX_TOP: module to synthesise, default cps_core; TRX_BUILD: output directory; TRX_RTL=1: elaborate only)
set part xc7a50tfgg484-1
set bdir synth_ooc_cps1
if {[info exists ::env(TRX_BUILD)] && $::env(TRX_BUILD) ne ""} { set bdir $::env(TRX_BUILD) }
set top cps_core
if {[info exists ::env(TRX_TOP)] && $::env(TRX_TOP) ne ""} { set top $::env(TRX_TOP) }
file mkdir $bdir
source ../cores/cps1/rtl/files.tcl
foreach f $cps_mem { file copy -force $f [pwd] }
create_project -in_memory -part $part
set_property target_language Verilog [current_project]
read_verilog -sv $cps_v
read_verilog -sv $cps_sv
read_vhdl -library work $cps_vhdl
read_verilog -sv $cps_trx
set args [list -top $top -part $part -mode out_of_context -include_dirs $cps_inc]
foreach d $cps_defs { lappend args -verilog_define $d }
if {[info exists ::env(TRX_RTL)] && $::env(TRX_RTL) eq "1"} {
  synth_design {*}$args -rtl
  puts "=== CPS1 ooc: $top elaborated"
  return
}
synth_design {*}$args
puts "=== CPS1 ooc: $top synthesised"
report_utilization -file $bdir/utilization_synth.rpt
report_utilization -hierarchical -hierarchical_depth 4 -file $bdir/utilization_hier_synth.rpt
puts "=== CPS1 ooc: reports written"
""")

# ---------------------------------------------------------------- the small files that name the template
for name in ("avid_pins.xdc", os.path.join("stubs", "overlay_stub.v")):
    p = os.path.join(dst, name)
    s = open(p).read()
    s = s.replace("cores/neogeo", "cores/cps1").replace("cores/snes", "cores/cps1").replace("the Neo Geo's flat build", "the CPS-1's flat build").replace("the Super Nintendo's flat build", "the CPS-1's flat build")
    open(p, "w").write(s)

# ---------------------------------------------------------------- core.toml
open(os.path.join(dst, "core.toml"), "w").write(
"""# The Capcom CP System (CPS-1) core (S9 of cps1-trx64u): Jose Tejada's jtcps1 (jotego/jtcores, GPL-3.0-or-later, cores/cps1/rtl/NOTICE) with FX68K, T80, jt51 and jt6295 behind the host's layer-2 socket.
# TREX-internal. A LARGE core: host and core flat in ONE bitstream (cores/cps1/mono/build_mono.tcl), started by the host as a .cfw (T115). GENERATED by tools/gen_mono.py (core.toml too: edit the generator).
# This file is the only descriptor, there is no DFX lane; ci/plan.py, ci/lanes.py and ci/bitstream_mono.sh find the core by cores/cps1/mono/core.toml, lane large-cps1.
id           = "cps1"
name         = "Capcom CPS-1"
short        = "CPS1"
version      = "0.4.0"
app          = "blueprint"     # the generic core application, as the Neo Geo's; the CPS-1's record is cps1_desc, its own app cores/cps1/app (S10)
delivery     = "cfw"           # no partial, no .cor: ci/bitstream_mono.sh builds the full bitstream, tools/pack_cfw_mc.sh makes cps1.cfw
order        = %d              # free: the cores of v0.3.7 used 2..20 (neogeo 16, pet 18, ddt_mandel 20), OldMan2525's cores coleco 22, defender 24, cpm 25, x16 26, atarist 90, macse 91
parts        = ["t50", "t100"]                    # the XC7A50T (C64 Ultimate) and the XC7A100T: one descriptor, a bitstream each
experimental = true            # Ghouls'n Ghosts tested on a C64U, other games not
# All of cores/cps1 (the flat build's own key, ci/lib.sh mono_key, leaves sim/ and mono/reports/ out again; mono/host/ is the core's copy of the host files) and the files the build reads in place.
# host/ is no part of the key (T164 3a Q1, "Copies instead.").
sources      = ["cores/cps1", ":(exclude)cores/cps1/sim", "cores/common"]
# The host's menu overlay (host/overlay.v, 3.5 block RAM tiles) is stubbed out (cores/cps1/mono/stubs/overlay_stub.v), as the Neo Geo's and the C128's: the generic core application draws on the
# pixel layer and never writes the overlay's registers; the tiles are what the 75 of the XC7A50T leave the machine (cores/cps1/mono/build_mono.tcl).
mono_env     = ["TRX_FEATURES=jtag", "TRX_STUB=overlay", "TRX_DEFS=NO_NET NO_C64VIDEO"]   # T164: no Ethernet, no VIC path, no C64 text
# The machine's 60 Hz setting leaves layer 2 for the A/V port's scan-out of the frame buffer (mono/host/hdmi_out.v, T259 D30; layer 2's av_v60 is the register VMODE through two flip-flops).
# The files the user supplies, names only (never in the repository, a release or a .cfw): the games are the user's own MiSTer-style ROM images (one .rom per game, made with the jtframe mra tool).
roms         = []
""" % order)

# ---------------------------------------------------------------- the leftovers
bad = []
for dp, dn, fn in os.walk(dst):
    if os.path.relpath(dp, dst).startswith("host"):
        continue                                           # the host copy keeps its own history ("neogeo" appears in its comments)
    for n in fn:
        if n == "core.toml":
            continue                                       # its comments name the Neo Geo's core.toml and orders on purpose
        t = open(os.path.join(dp, n), errors="replace").read().replace("cores/snes/mono/build_mono.tcl of MultiCore", "")
        if re.search(r"neogeo|Neo Geo|neo_|snes|Super Nintendo", t):
            bad.append(os.path.relpath(os.path.join(dp, n), dst))
if bad:
    die("names of the template are left in: %s" % ", ".join(sorted(bad)))
print("gen_mono: %s written: host copy (boot ROM blob %s, SPIx1 + CONFIGRATE 16, no trng, av_v60 connected), build_mono.tcl, build.sh, synth_ooc.tcl, core.toml (order %d)" % (dst, BOOT_BLOB[:10], order))
