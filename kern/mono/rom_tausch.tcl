# ROM-Tausch, Schritt 3: neue INIT-Werte (init_neu.tcl aus rom_tausch.py) in den gerouteten Stand setzen und den
# Bitstrom schreiben. Platzierung und Verdrahtung bleiben, das Timing aendert sich nicht - bei 91,8 % LUTs und
# WNS +0,004 (Lauf 28) der Weg, wenn sich NUR ROM-Inhalt aendert. Rund 90 Sekunden statt einer Stunde.
#   set TRX_BUILD=build_mono_meridian28      (Quelle: Ordner mit routed_nach.dcp)
#   set TRX_ZIEL=build_mono_meridian29       (neuer Ordner; eine Laufnummer = ein Bitstrom)
#   vivado -mode batch -source ..\cores\meridian\mono\rom_tausch.tcl    (init_neu.tcl liegt im Arbeitsordner)
set quelle $::env(TRX_BUILD)
set bdir $::env(TRX_ZIEL)
file mkdir $bdir
open_checkpoint $quelle/routed_nach.dcp
source init_neu.tcl
set fh [open $bdir/rom_dump.txt w]
foreach c [lsort [get_cells -hier -filter {REF_NAME =~ RAMB* && NAME =~ *_q_reg*}]] {
  puts $fh "CELL [get_property NAME $c] [get_property REF_NAME $c]"
  foreach p [lsort [list_property $c]] {
    if {[string match INIT_?? $p] || [string match INITP_?? $p] || [string match ram_* $p] || [string match READ_WIDTH_A $p]} { puts $fh "  $p [get_property $p $c]" }
  }
}
close $fh
report_route_status -file $bdir/route_status.rpt
report_timing_summary -max_paths 5 -file $bdir/timing.rpt
report_utilization -file $bdir/utilization.rpt
set p [get_timing_paths -setup -max_paths 1]; set h [get_timing_paths -hold -max_paths 1]
puts "=== ROM-Tausch: WNS [get_property SLACK $p] ns, WHS [get_property SLACK $h] ns"
write_checkpoint -force $bdir/routed_nach.dcp
write_bitstream -force $bdir/meridian_mono.bit
puts "=== bitstream: $bdir/meridian_mono.bit [file size $bdir/meridian_mono.bit] bytes"
