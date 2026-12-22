# S3b / S14: timing of the crossings between the machine's clocks (clk48 / clk96) and the host's ui_clk (75 MHz), for the build script to source AFTER synth_design, right after
# cps_timing.tcl, whose variables cps_c48 / cps_c96 / cps_ui it uses (a Tcl script, not XDC; plain lines).
# What crosses (rtl/cps_mem.v, rtl/cps_pixw.v):
#   - gray-coded 3-bit pointers into a synchroniser (c_rwpg, e_rwpg, wf_wpg -> ui; c_swpg, e_swpg, wf_rpg -> clk) and pixw's toggles (ln_tgl -> ln_s, ack_r -> ack_s);
#   - data stored next to them: request queues c_rqd / e_rqd / wf_d (written by clk, read by ui), answer rings c_rs / e_rs (written by ui, read by clk), pixw's ln_row / ln_wb /
#     ln_half. The reader takes them one destination clock after the pointer has arrived (CDC_EXTRA in cps_mem, ln_s[2] in cps_pixw).
# set_max_delay -datapath_only over ALL paths between these clocks (so none is missed, and none is timed against the accidental edge relation of the two PLLs): no clock skew or
# uncertainty in the check, the bound is the period of the faster clock of the pair (ui_clk 13.333 ns against clk48, clk96 10.416 ns against ui_clk).
# No set_false_path on these paths: the first flip-flops of the pointer synchronisers keep the bound (the gray code needs the bits to arrive within one period of each other).
# The only false paths are into flip-flops whose source is a level or static: inv_s (the 2-flop synchroniser of `inval`) and the region bases (written while the machine is held).
set_max_delay -datapath_only -from $cps_c48 -to $cps_ui 13.333
set_max_delay -datapath_only -from $cps_ui -to $cps_c48 13.333
set_max_delay -datapath_only -from $cps_c96 -to $cps_ui 10.416
set_max_delay -datapath_only -from $cps_ui -to $cps_c96 10.416
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *mem/inv_s_reg[0]}]
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *mem/bl_main_reg* || NAME =~ *mem/bl_snd_reg* || NAME =~ *mem/bl_pcm_reg* || NAME =~ *mem/bl_gfx_reg* || NAME =~ *mem/bl_vram_reg*}]
puts "=== S3b timing: clk48 / clk96 <-> ui_clk bounded by set_max_delay -datapath_only (13.333 / 10.416 ns)"
