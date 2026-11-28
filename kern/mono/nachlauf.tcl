# Nachlauf: Platzieren und Routen noch einmal, aus dem opt.dcp eines fertigen Laufs (build_mono.tcl), mit
# weiteren Platzierungsstrategien. Aufruf im Ordner host/ wie build_mono.tcl, mit TRX_BUILD = Ordner des Laufs:
#   vivado -mode batch -source ../cores/meridian/mono/nachlauf.tcl
#
# Warum: Lauf 11 (20.11.2026) verfehlte das Timing in beiden Durchgaengen von build_mono.tcl knapp (-0,077 und
# -0,049 ns, pix_mmcm, im HDMI-Teil des Hosts), Lauf 10 mit fast derselben Logik hatte +0,104 ns. Das ist
# Streuung der Platzierung, kein Fehler im Entwurf; die Synthese noch einmal zu fahren aendert daran nichts.
# Die Einstellungen des Bitstroms stecken in den Constraints und damit im Checkpoint.
set bdir $::env(TRX_BUILD)
set richtungen {ExtraNetDelay_high Explore ExtraPostPlacementOpt WLDrivenBlockPlacement}
if {[info exists ::env(TRX_PLACE)] && $::env(TRX_PLACE) ne ""} { set richtungen [split $::env(TRX_PLACE) ", "] }

proc durchgang {place_dir} {
  place_design -directive $place_dir
  phys_opt_design -directive AggressiveExplore
  route_design -directive Explore
  phys_opt_design -directive AggressiveExplore
  set p [get_timing_paths -setup -max_paths 1]
  foreach d {AlternateReplication AggressiveFanoutOpt} {
    if {[get_property SLACK $p] >= 0} break
    phys_opt_design -directive $d
    set p [get_timing_paths -setup -max_paths 1]
  }
  set h [get_timing_paths -hold -max_paths 1]
  return [list [get_property SLACK $p] [get_property SLACK $h]]
}

set best -1000.0; set best_dcp ""
foreach dir $richtungen {
  open_checkpoint $bdir/opt.dcp
  lassign [durchgang $dir] w h
  puts "=== nachlauf ($dir): WNS $w ns, WHS $h ns"
  if {$w > $best && $h >= 0} { set best $w; write_checkpoint -force $bdir/routed_nach.dcp; set best_dcp $bdir/routed_nach.dcp }
  if {$best >= 0} break
}
if {$best_dcp eq ""} { puts "=== nachlauf: kein Durchgang ohne Hold-Verletzung"; return }
open_checkpoint $best_dcp
puts "=== nachlauf kept: $best_dcp (WNS $best ns)"
report_utilization -file $bdir/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 8 -file $bdir/utilization_hier.rpt
report_timing_summary -max_paths 5 -file $bdir/timing.rpt
report_route_status -file $bdir/route_status.rpt
report_design_analysis -congestion -file $bdir/congestion.rpt
write_bitstream -force $bdir/meridian_mono_nach.bit
puts "=== bitstream: $bdir/meridian_mono_nach.bit [file size $bdir/meridian_mono_nach.bit] bytes"
