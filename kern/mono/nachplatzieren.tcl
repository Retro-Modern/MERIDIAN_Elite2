# Nachplatzieren: probiert auf einem fertig synthetisierten Stand (opt.dcp aus build_mono.tcl) weitere
# Platzierungsstrategien, bis eine das Timing schafft, und schreibt dann den Bitstrom.
# Wozu: Bei 86 % LUTs und 97 % Block-RAM haengt es an der Platzierung, ob der HDMI-Teil des Hosts (pix_mmcm, 150 MHz)
# sein Timing schafft (Lauf 21: +0,267 ns, Lauf 22b mit gleicher Logik dort: -0,28 ns). Neu synthetisieren hilft nicht.
#   set TRX_BUILD=build_mono_meridian22b  (Ordner mit opt.dcp)
#   vivado -mode batch -source ..\cores\meridian\mono\nachplatzieren.tcl
set bdir $::env(TRX_BUILD)
set best -1000.0; set best_dcp ""
# Fortsetzen (Lauf 32, 26.11.2026): TRX_BEST = WNS des schon liegenden routed_nach.dcp, TRX_DIRS = nur diese Direktiven.
# Ohne das ueberschriebe ein zweiter Aufruf den besten Stand mit dem ersten, auch schlechteren Ergebnis.
if {[info exists ::env(TRX_BEST)] && $::env(TRX_BEST) ne ""} { set best $::env(TRX_BEST); set best_dcp $bdir/routed_nach.dcp }
set dirs {ExtraPostPlacementOpt ExtraNetDelay_high Explore AltSpreadLogic_medium WLDrivenBlockPlacement SpreadLogic_high}
if {[info exists ::env(TRX_DIRS)] && $::env(TRX_DIRS) ne ""} { set dirs $::env(TRX_DIRS) }
proc pass {dir} {
  open_checkpoint $::bdir/opt.dcp
  place_design -directive $dir
  phys_opt_design -directive AggressiveExplore
  route_design -directive Explore
  phys_opt_design -directive AggressiveExplore
  set p [get_timing_paths -setup -max_paths 1]
  foreach d {AlternateReplication AggressiveFanoutOpt} {
    if {[get_property SLACK $p] >= 0} break
    phys_opt_design -directive $d
    set p [get_timing_paths -setup -max_paths 1]
  }
  return [get_property SLACK $p]
}
foreach dir $dirs {
  # Bei 92 % LUTs scheitert manche Direktive schon am Packen (Lauf 32: ExtraNetDelay_high, "Place 30-487"). Das ist
  # kein Grund, die uebrigen nicht zu versuchen - vorher brach das ganze Skript dort ab.
  if {[catch {set w [pass $dir]} fehler]} { puts "=== nachplatzieren $dir: gescheitert ($fehler)"; catch {close_design}; continue }
  puts "=== nachplatzieren $dir: WNS $w ns"
  if {$w > $best} { set best $w; write_checkpoint -force $bdir/routed_nach.dcp; set best_dcp $bdir/routed_nach.dcp }
  if {$w >= 0} break
}
open_checkpoint $best_dcp
puts "=== kept: $best_dcp (WNS $best ns)"
report_utilization -file $bdir/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 8 -file $bdir/utilization_hier.rpt
report_timing_summary -max_paths 5 -file $bdir/timing.rpt
if {$best >= 0} {
  write_bitstream -force $bdir/meridian_mono.bit
  puts "=== bitstream: $bdir/meridian_mono.bit [file size $bdir/meridian_mono.bit] bytes"
}
