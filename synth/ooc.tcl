# S0: out-of-context synthesis of the jtcps1 machine (top jtcps1_game), xc7a50tfgg484-1, Vivado 2024.1.
# Run through scripts/s0.sh synth (docker). Reads synth/files.f + synth/defines + synth/mem_ports.inc, sources under $JT (default ~/jtcores).
#   vivado -mode batch -source synth/ooc.tcl            env: JT=<jtcores dir>  OUT=<work dir>  TOP=<module, default jtcps1_game>
#   RTL=1: elaborate only (-rtl).  NOFREQ=1: stub jtframe_freqinfo (debug-only frequency meter, see PLAN S1).
set part xc7a50tfgg484-1
set here [file dirname [file normalize [info script]]]
set jt   [expr {[info exists ::env(JT)]  && $::env(JT)  ne "" ? $::env(JT)  : [file normalize "$here/../../jtcores"]}]
set out  [expr {[info exists ::env(OUT)] && $::env(OUT) ne "" ? $::env(OUT) : [file normalize "$here/../s0_out/ooc"]}]
set top  [expr {[info exists ::env(TOP)] && $::env(TOP) ne "" ? $::env(TOP) : "jtcps1_game"}]
file mkdir $out
cd $out

# --- file list
set vfiles {}; set svfiles {}; set vhfiles {}; set incs [list $here]
set fh [open "$here/files.f" r]
while {[gets $fh line] >= 0} {
  set line [string trim $line]
  if {$line eq "" || [string index $line 0] eq "#"} continue
  set tag [lindex $line 0]; set path [lindex $line 1]
  switch -- $tag {
    inc   { lappend incs "$jt/$path" }
    v     { lappend vfiles  "$jt/$path" }
    sv    { lappend svfiles "$jt/$path" }
    xsv   { lappend svfiles "$jt/$path" }
    vhdl  { lappend vhfiles "$jt/$path" }
    local { lappend vfiles  "$here/$path" }
    data  { file copy -force "$jt/$path" $out }       ;# $readmemh/$readmemb look in the run directory
    lint  { }                                         ;# verilator only
  }
}
close $fh
if {[info exists ::env(NOFREQ)] && $::env(NOFREQ) eq "1"} {
  set vfiles [lsearch -all -inline -not -glob $vfiles "*jtframe_freqinfo.v"]
  set f [open "$out/freqinfo_stub.v" w]
  puts $f "module jtframe_freqinfo #(parameter KHZ=1, MFREQ=48000, DIGITS=4)(input rst, clk, pulse, output \[DIGITS*4-1:0\] fave, fworst); assign fave=0; assign fworst=0; endmodule"
  close $f
  lappend vfiles "$out/freqinfo_stub.v"
}

# --- defines (strip // comments)
set defs {}
set fh [open "$here/defines" r]
while {[gets $fh line] >= 0} {
  regsub {//.*$} $line "" line
  set line [string map {" " "" "\t" ""} $line]
  if {$line ne ""} { lappend defs $line }
}
close $fh

create_project -in_memory -part $part
set_property target_language Verilog [current_project]
read_verilog -sv $vfiles
read_verilog -sv $svfiles
if {[llength $vhfiles]} { read_vhdl -library work $vhfiles }

set args [list -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt -include_dirs $incs]
foreach d $defs { lappend args -verilog_define $d }
if {[info exists ::env(RTL)] && $::env(RTL) eq "1"} { lappend args -rtl }
set t0 [clock seconds]
eval synth_design $args
puts "S0 synth_design done in [expr {[clock seconds]-$t0}] s"
if {[info exists ::env(RTL)] && $::env(RTL) eq "1"} { puts "S0 rtl: $top elaborated"; return }

write_checkpoint -force $out/jtcps1_ooc.dcp
report_utilization -file $out/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 3 -file $out/utilization_hier.rpt

# --- one-line summary
set lut -1; set ff -1; set r36 -1; set r18 -1; set dsp -1
set fh [open "$out/utilization.rpt" r]
while {[gets $fh line] >= 0} {
  if {[regexp {^\|\s*Slice LUTs\*?\s*\|\s*(\d+)} $line -> v]}          { set lut $v }
  if {[regexp {^\|\s*Slice Registers\s*\|\s*(\d+)} $line -> v]}        { set ff $v }
  if {[regexp {^\|\s*RAMB36/FIFO\*?\s*\|\s*(\d+)} $line -> v]}         { set r36 $v }
  if {[regexp {^\|\s*RAMB18\s*\|\s*(\d+)} $line -> v]}                 { set r18 $v }
  if {[regexp {^\|\s*DSPs\s*\|\s*(\d+)} $line -> v]}                   { set dsp $v }
}
close $fh
puts "S0 synth: LUT $lut FF $ff RAMB36 $r36 RAMB18 $r18 DSP $dsp"
# top of the hierarchical table (depth 3), largest first
set fh [open "$out/utilization_hier.rpt" r]; set rows {}
while {[gets $fh line] >= 0} {
  set f [lmap x [split $line "|"] {string trim $x}]
  if {[llength $f] >= 9 && [string is integer -strict [lindex $f 3]]} {
    lappend rows [list [lindex $f 1] [lindex $f 2] [lindex $f 3] [lindex $f 7]]
  }
}
close $fh
puts "S0 hier (instance, module, total LUT, FF):"
foreach r [lrange [lsort -integer -decreasing -index 2 $rows] 0 24] { puts "S0h [format %-34s %-26s %6d %6d [lindex $r 0] [lindex $r 1] [lindex $r 2] [lindex $r 3]]" }
puts "S0 reports: $out/utilization.rpt $out/utilization_hier.rpt"
