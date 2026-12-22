// Hand-written equivalent of the mem_ports.inc that `jtframe mem cps1` generates (template:
// modules/jtframe/hdl/inc/ports.v) for the TRX64U configuration:
//   CPS1, JTFRAME_MEMGEN, JTFRAME_HEADER=64, JTFRAME_IOCTL_RD=128, no ROMCACHE, CPS_OBJ_LATCH=0,
//   no CPS2 (so no oram/obj0/obj1/qsnd buses), no SRAM, no SDRAM_LARGE/XL, no BRAM buses, no extra ports.
// Source of the bus list: cores/cps1/cfg/sdram.yaml + mem.yaml (clocks, audio.yaml channels).
// Address ranges follow addr_range() in jtframe/src/jtframe/mem/template.go: [aw-1 : log2(bytes per word)].
    // Clock enables made by the wrapper (mem.yaml `clocks:`)
    input           cen_fm, cen_fm2,    // 3.579545 MHz and half of it, from clk48
    input           cen_oki,            // 1 MHz, from clk48
    // Audio channels (cfg/audio.yaml)
    output signed [15:0] fm_l, fm_r,    // jt51
    output signed [13:0] pcm,           // jt6295 (14 bit)
    output        [ 1:0] pcm_rcen,      // OKI filter select (rc_en: two RC pairs)
    // ROM download side (driven by the downloader in jtcps1_game_sdram.v upstream; not used by the game
    // except through header/ioctl_*)
    input  [21:0]   prog_addr,
    input  [ 7:0]   prog_data,
    input           prog_we,
    input  [ 1:0]   prog_ba,
    input  [25:0]   ioctl_addr,         // byte index into the .rom (header: 0..63, cfg bytes 8..39)
    input           prom_we,
    input           header,             // high while ioctl_addr < JTFRAME_HEADER
    input           ioctl_wr,
    output [ 7:0]   ioctl_din,          // EEPROM dump
    input  [ 7:0]   ioctl_dout,
    input           ioctl_ram,          // NVRAM (EEPROM) load/save phase
    input           ioctl_cart,
    // Buses to SDRAM (here: to the DDR2 bridge)
    input  [15:0]   ram_data,   output          ram_cs,  output [20: 1] ram_addr,
    output          ram_we,     output [15:0]   ram_din, output [ 1: 0] ram_dsn,    input ram_ok,
    input  [15:0]   vram_data,  output          vram_cs, output [17: 1] vram_addr,  input vram_ok,
    input  [15:0]   main_data,  output          main_cs, output [21: 1] main_addr,  input main_ok,
    input  [ 7:0]   snd_data,   output          snd_cs,  output [18: 0] snd_addr,   input snd_ok,
    input  [ 7:0]   pcm_data,   output          pcm_cs,  output [17: 0] pcm_addr,   input pcm_ok,
    // obj: always selected (cs: 1'b1 in sdram.yaml), so no obj_cs port
    input  [31:0]   obj_data,                            output [22: 2] obj_addr,   input obj_ok,
    input  [31:0]   scr_data,   output          scr_cs,  output [22: 2] scr_addr,   input scr_ok,
    input  [31:0]   star0_data, output          star0_cs,output [22: 2] star0_addr, input star0_ok,
    input  [31:0]   star1_data, output          star1_cs,output [22: 2] star1_addr, input star1_ok
