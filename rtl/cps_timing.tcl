# S4: timing of the CPS-1 core, the form of cores/neogeo/core_timing.tcl of TRX64U-MultiCore v0.3.6 (Alex/Jondalar). A Tcl script, NOT an XDC file: sourced by mono/build_mono.tcl AFTER
# synth_design, once the cells exist (Vivado's XDC parser drops control commands such as `if`: notes/core-porting-lessons.md "XDC takes no Tcl control flow"). The lines that set
# the constraints are plain lines; `if` is used only to print a warning (and to skip the fx68k multicycles when the cells did not match).
#
# The machine runs on its own PLL (cps_clk: pll_cps, clk48 = CLKOUT0, clk96 = CLKOUT1, both from one 960 MHz VCO). clk48 and clk96 are synchronous to each other (jtcps1_game
# crosses between them on the same edges: timed as related clocks, one group). The pair is asynchronous to every host clock EXCEPT ui_clk (the DDR2 side of cps_mem and cps_pixw):
# those crossings carry data next to a synchronised pointer or toggle, so their data paths must be bounded; rtl/cps_mem_timing.tcl does that (S14, docs/S13-debug.md). A group of
# set_clock_groups would win over set_max_delay (UG903), so ui_clk is in neither group: it is taken from the output of the host DDR2 PLL (host/ddr2_lean.v).
set cps_c48 [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *pll_cps/CLKOUT0}]]
set cps_c96 [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *pll_cps/CLKOUT1}]]
set cps_ui  [get_clocks -of_objects [get_pins -hierarchical -filter {NAME =~ *u_lean/pll/CLKOUT1}]]
set cps_rest [get_property NAME [get_clocks]]
set cps_rest [lsearch -all -inline -not -exact $cps_rest [get_property NAME $cps_c48]]
set cps_rest [lsearch -all -inline -not -exact $cps_rest [get_property NAME $cps_c96]]
set cps_rest [lsearch -all -inline -not -exact $cps_rest [get_property NAME $cps_ui]]
puts "=== S4 timing: clk48 $cps_c48 and clk96 $cps_c96 are one group, asynchronous to [llength $cps_rest] host clocks; ui_clk = $cps_ui stays timed (cps_mem_timing.tcl)"
set_clock_groups -asynchronous -group [concat $cps_c48 $cps_c96] -group [get_clocks $cps_rest]
# the 68000's own paths (rtl/fx68k/hdl/fx68k.sv; upstream constraints of jtframe / the Neo Geo core: fx68k.sdc): its enables (enPhi1 / enPhi2: cen10 and cen10b of jtcps1_main,
# 48 MHz x 5/24) are at least two clk48 apart, so the instruction register to the micro / nano address, the nano latch and the ALU operands to the status flags get two clocks.
# jtcps1_main instantiates fx68k directly as u_main/u_cpu (jtcps1_main.v:540). The two-clock assumption is checked in S11 (timing report), as the Neo Geo core did.
set fx   [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/*}]
if {[llength $fx] > 0} {
  set ir   [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/Ir_reg*}]
  set uadr [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/microAddr_reg*}]
  set nadr [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/nanoAddr_reg*}]
  set nlat [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/nanoLatch_reg*}]
  set oper [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/excUnit/alu/oper_reg*}]
  set pswc [get_cells -quiet -hierarchical -filter {NAME =~ *u_main/u_cpu/excUnit/alu/pswCcr_reg*}]
  puts "=== S4 timing: fx68k cells [llength $fx], Ir [llength $ir], microAddr [llength $uadr], nanoAddr [llength $nadr], nanoLatch [llength $nlat], oper [llength $oper], pswCcr [llength $pswc]"
  if {[llength $ir] && [llength $uadr]} { set_multicycle_path -setup 2 -start -from $ir -to $uadr; set_multicycle_path -hold 1 -start -from $ir -to $uadr }
  if {[llength $ir] && [llength $nadr]} { set_multicycle_path -setup 2 -start -from $ir -to $nadr; set_multicycle_path -hold 1 -start -from $ir -to $nadr }
  if {[llength $nlat] && [llength $pswc]} { set_multicycle_path -setup 2 -start -from $nlat -to $pswc; set_multicycle_path -hold 1 -start -from $nlat -to $pswc }
  if {[llength $oper] && [llength $pswc]} { set_multicycle_path -setup 2 -start -from $oper -to $pswc; set_multicycle_path -hold 1 -start -from $oper -to $pswc }
} else {
  puts "=== S4: WARNING cps_timing.tcl matched no fx68k cell (name u_main/u_cpu): the 68000's multicycle paths are not set"
}
