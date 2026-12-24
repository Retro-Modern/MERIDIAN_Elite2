# Platzieren mit Vorlage (Lauf 34, 13.12.2026): nimmt opt.dcp eines neuen Laufs und uebernimmt Platzierung und Verdrahtung
# aus einem fertig gerouteten frueheren Lauf, soweit die Zellen gleich heissen. Gedacht fuer kleine Aenderungen an der RTL:
# bei 92 % LUTs entscheidet sonst jedes Mal neu das Glueck, ob das Timing aufgeht.
#   TRX_BUILD=build_mono_meridian34  TRX_VORLAGE=build_mono_meridian32/routed_nach.dcp
#   vivado -mode batch -source ..\cores\meridian\mono\inkrement.tcl
# Ergebnis im Ordner TRX_BUILD: routed_ink.dcp, ink_*.rpt und, wenn das Timing stimmt, meridian_ink.bit
set bdir $::env(TRX_BUILD)
if {[file exists $bdir/opt.dcp]} {
  open_checkpoint $bdir/opt.dcp
} else {
  # nach build_mono.tcl mit TRX_STOP=synth: dieselben Schritte wie dort, ohne den Vollbau (Lauf 36)
  open_checkpoint $bdir/synth.dcp
  opt_design
  opt_design -control_set_merge
  write_checkpoint -force $bdir/opt.dcp
}
read_checkpoint -incremental -directive TimingClosure $::env(TRX_VORLAGE)
report_incremental_reuse -file $bdir/ink_reuse_vor.rpt
place_design
puts "=== ink platziert: WNS [get_property SLACK [get_timing_paths -setup -max_paths 1]]"
phys_opt_design -directive AggressiveExplore
route_design
set p [get_timing_paths -setup -max_paths 1]
puts "=== ink geroutet: WNS [get_property SLACK $p]"
foreach d {AggressiveExplore AlternateReplication AggressiveFanoutOpt} {
  if {[get_property SLACK $p] >= 0} break
  phys_opt_design -directive $d
  set p [get_timing_paths -setup -max_paths 1]
  puts "=== ink phys_opt $d: WNS [get_property SLACK $p]"
}
write_checkpoint -force $bdir/routed_ink.dcp
report_incremental_reuse -file $bdir/ink_reuse.rpt
report_timing_summary -max_paths 5 -file $bdir/ink_timing.rpt
report_route_status -file $bdir/ink_route_status.rpt
report_utilization -file $bdir/ink_utilization.rpt
set wns [get_property SLACK $p]
set whs [get_property SLACK [get_timing_paths -hold -max_paths 1]]
puts "=== ink fertig: WNS $wns WHS $whs"
if {$wns >= 0 && $whs >= 0} {
  write_bitstream -force $bdir/meridian_ink.bit
  puts "=== bitstream: $bdir/meridian_ink.bit [file size $bdir/meridian_ink.bit] bytes"
}
