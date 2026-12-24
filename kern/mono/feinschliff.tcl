# Feinschliff (Lauf 36, 24.12.2026): ein fertig verdrahteter Stand, der das Timing nur knapp verfehlt. Statt neu zu
# platzieren werden die Netze der verletzten Pfade geloest und neu verdrahtet, dazwischen phys_opt_design.
#   TRX_BUILD=build_mono_meridian36  TRX_STAND=build_mono_meridian36/routed_nach.dcp
#   vivado -mode batch -source ..\cores\meridian\mono\feinschliff.tcl
# Ergebnis: routed_fein.dcp, fein_*.rpt und, wenn Setup, Hold und Verdrahtung stimmen, meridian_fein.bit
set bdir $::env(TRX_BUILD)
open_checkpoint $::env(TRX_STAND)
proc wns {} { return [get_property SLACK [get_timing_paths -setup -max_paths 1]] }
proc whs {} { return [get_property SLACK [get_timing_paths -hold -max_paths 1]] }
puts "=== fein Anfang: WNS [wns] WHS [whs]"
set best [wns]; write_checkpoint -force $bdir/routed_fein.dcp
foreach schritt {AggressiveExplore netze Explore netze AddRetime netze AggressiveFanoutOpt netze} {
  if {$best >= 0} break
  if {[catch {
    if {$schritt eq "netze"} {
      set pf [get_timing_paths -setup -max_paths 200 -nworst 1 -slack_lesser_than 0.05]
      set n [get_nets -of_objects $pf -filter {TYPE == SIGNAL}]
      route_design -unroute -nets $n
      route_design -directive AggressiveExplore
    } else { phys_opt_design -directive $schritt }
  } fehler]} { puts "=== fein $schritt: gescheitert ($fehler)"; close_design; open_checkpoint $bdir/routed_fein.dcp; continue }
  set w [wns]; set h [whs]; puts "=== fein $schritt: WNS $w WHS $h"
  if {$w > $best && $h >= 0} { set best $w; write_checkpoint -force $bdir/routed_fein.dcp }
}
close_design; open_checkpoint $bdir/routed_fein.dcp
report_timing_summary -max_paths 5 -file $bdir/fein_timing.rpt
report_route_status -file $bdir/fein_route_status.rpt
report_utilization -file $bdir/fein_utilization.rpt
puts "=== fein fertig: WNS [wns] WHS [whs]"
if {[wns] >= 0 && [whs] >= 0} {
  write_bitstream -force $bdir/meridian_fein.bit
  puts "=== bitstream: $bdir/meridian_fein.bit [file size $bdir/meridian_fein.bit] bytes"
}
