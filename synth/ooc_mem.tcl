# S3b: out-of-context synthesis of the memory bridge (cps_mem) and of each glue module on its own, xc7a50tfgg484-1, Vivado 2024.1.
# Run through scripts/s3.sh ooc (docker).   env: HERE_RTL (rtl dir)  JT (jtcores checkout, only for jtframe_gated_cen)  OUT (work dir)  TOPS (default list below)
# Each top is synthesised on its own (flatten rebuilt) and gets one line "S3 ooc <top>: LUT n LUTRAM n FF n RAMB36 n RAMB18 n"; cps_mem also gets a
# depth-2 hierarchy ("S3h") and report_ram_utilization (S3 ram: ...), the sum of the glue modules is printed last ("S3 ooc glue sum").
set part xc7a50tfgg484-1
set rtl  $::env(HERE_RTL)
set jt   $::env(JT)
set out  $::env(OUT)
set tops [expr {[info exists ::env(TOPS)] && $::env(TOPS) ne "" ? $::env(TOPS) : {cps_mem cps_regs cps_pixw cps_raster cps_audio cps_pad cps_hdr cps_cfgsync cps_cen}}]
file mkdir $out
cd $out

create_project -in_memory -part $part
set_property target_language Verilog [current_project]
foreach f {cps_mem cps_cache cps_regs cps_pixw cps_raster cps_audio cps_pad cps_hdr cps_cfgsync cps_cen} { if {[catch {read_verilog -sv "$rtl/$f.v"} e]} { puts "S3 ooc note: read $f failed: $e" } }
set gc "$jt/modules/jtframe/hdl/clocking/jtframe_gated_cen.v"
foreach gc [list $gc "$jt/modules/jtframe/hdl/clocking/jtframe_freqinfo.v" "$jt/modules/jtframe/hdl/jtframe_bcd_cnt.v"] {
  if {[file exists $gc]} { read_verilog -sv $gc } else { puts "S3 ooc note: $gc missing, cps_cen will fail" }
}

# one line of numbers out of report_utilization (text), parsed by splitting on '|' (no regexp over the table layout)
proc grab {rpt} {
  array set v {lut -1 lram -1 ff -1 r36 -1 r18 -1}
  set fh [open $rpt r]
  while {[gets $fh line] >= 0} {
    set f [lmap x [split $line "|"] {string trim $x}]
    if {[llength $f] < 3} continue
    set k [lindex $f 1]; set n [lindex $f 2]
    if {![string is integer -strict $n]} continue
    switch -glob -- $k {
      "Slice LUTs*"      { set v(lut) $n }
      "LUT as Memory*"   { set v(lram) $n }
      "Slice Registers"  { set v(ff) $n }
      "RAMB36/FIFO*"     { set v(r36) $n }
      "RAMB18"           { set v(r18) $n }
    }
  }
  close $fh
  return [list $v(lut) $v(lram) $v(ff) $v(r36) $v(r18)]
}

set sum_l 0; set sum_r 0; set sum_f 0; set sum_ok 1
foreach top $tops {
  if {[catch {
    synth_design -top $top -part $part -mode out_of_context -flatten_hierarchy rebuilt
    report_utilization -file "$out/util_$top.rpt"
    report_utilization -hierarchical -hierarchical_depth 2 -file "$out/util_hier_$top.rpt"
    if {$top eq "cps_mem"} { report_ram_utilization -file "$out/ram_$top.rpt" }
  } err]} {
    puts "S3 ooc $top: FAILED ($err)"
    if {$top ne "cps_mem"} { set sum_ok 0 }
    catch {close_design}
    continue
  }
  lassign [grab "$out/util_$top.rpt"] lut lram ff r36 r18
  puts [format "S3 ooc %s: LUT %d LUTRAM %d FF %d RAMB36 %d RAMB18 %d" $top $lut $lram $ff $r36 $r18]
  if {$top ne "cps_mem"} { incr sum_l $lut; incr sum_r $lram; incr sum_f $ff }
  if {$top eq "cps_mem"} {
    set fh [open "$out/util_hier_$top.rpt" r]
    while {[gets $fh line] >= 0} {
      set f [lmap x [split $line "|"] {string trim $x}]
      if {[llength $f] >= 9 && [string is integer -strict [lindex $f 3]]} {
        puts [format "S3h %-34s %-26s LUT %6d LUTRAM %5d FF %6d RAMB36 %3s RAMB18 %3s" [lindex $f 1] [lindex $f 2] [lindex $f 3] [lindex $f 5] [lindex $f 7] [lindex $f 8] [lindex $f 9]]
      }
    }
    close $fh
    # RAM inference: every line of the table that names a RAM (type and where it went)
    set fh [open "$out/ram_$top.rpt" r]
    while {[gets $fh line] >= 0} { if {[string match "|*" $line] && ![string match "*---*" $line]} { puts "S3 ram: [regsub -all {\s+} $line { }]" } }
    close $fh
  }
  close_design
}
puts [format "S3 ooc glue sum%s: LUT %d LUTRAM %d FF %d" [expr {$sum_ok ? "" : " (some failed)"}] $sum_l $sum_r $sum_f]
