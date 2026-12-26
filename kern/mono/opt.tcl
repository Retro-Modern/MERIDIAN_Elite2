# opt_design allein, mit waehlbarer Direktive (Lauf 40, 26.12.2026): nimmt synth.dcp aus TRX_QUELLE (Ordner eines Laufs von
# build_mono.tcl mit TRX_STOP=synth) und schreibt opt.dcp nach TRX_BUILD. Danach nachplatzieren.tcl mit demselben TRX_BUILD.
# Wozu: der Chip ist nach dem gewoehnlichen opt_design zu rund 92 % voll, und ob das Timing aufgeht, haengt dann am Platzieren
# (Lauf 39: sechs Versuche, keiner). TRX_OPT=ExploreArea nahm 226 LUTs heraus, und Explore ging im ersten Durchgang auf.
# ExploreWithRemap macht den Entwurf groesser (+180 LUTs), damit scheiterte jede Platzierung.
#   set TRX_QUELLE=build_mono_meridian   set TRX_BUILD=build_mono_meridian_c   set TRX_OPT=ExploreArea
#   vivado -mode batch -source ..\cores\meridian\mono\opt.tcl
set bdir $::env(TRX_BUILD)
file mkdir $bdir
open_checkpoint $::env(TRX_QUELLE)/synth.dcp
if {[info exists ::env(TRX_OPT)] && $::env(TRX_OPT) ne ""} { opt_design -directive $::env(TRX_OPT) } else { opt_design }
opt_design -control_set_merge
write_checkpoint -force $bdir/opt.dcp
report_utilization -file $bdir/utilization_opt.rpt
puts "=== opt fertig"
