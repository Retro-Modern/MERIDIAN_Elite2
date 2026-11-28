# ROM-Tausch, Schritt 1: die Block-RAMs eines ROMs aus dem fertig gerouteten Stand auslesen.
#   set TRX_BUILD=build_mono_meridian28      (Ordner mit routed_nach.dcp)
#   set ROM_ZELLEN=*werk_q*                  (werk_q dos_q song_q brom_q rom_q; Vorgabe werk_q)
#   set ROM_AUSZUG=rom_dump_dos.txt          (Name des Auszugs im Ordner; Vorgabe rom_dump.txt - der Ordner eines
#                                            Laufs haelt schon den Auszug nach seinem eigenen Tausch)
#   vivado -mode batch -source ..\cores\meridian\mono\rom_dump.tcl      -> <Ordner>/rom_dump.txt
set bdir $::env(TRX_BUILD)
set muster "*werk_q*"
if {[info exists ::env(ROM_ZELLEN)] && $::env(ROM_ZELLEN) ne ""} { set muster $::env(ROM_ZELLEN) }
set auszug "rom_dump.txt"
if {[info exists ::env(ROM_AUSZUG)] && $::env(ROM_AUSZUG) ne ""} { set auszug $::env(ROM_AUSZUG) }
open_checkpoint $bdir/routed_nach.dcp
set fh [open $bdir/$auszug w]
foreach c [lsort [get_cells -hier -filter "REF_NAME =~ RAMB* && NAME =~ $muster"]] {
  puts $fh "CELL [get_property NAME $c] [get_property REF_NAME $c]"
  foreach p [lsort [list_property $c]] {
    if {[string match INIT_?? $p] || [string match INITP_?? $p] || [string match ram_* $p] || [string match READ_WIDTH_A $p]} { puts $fh "  $p [get_property $p $c]" }
  }
}
close $fh
puts "=== rom_dump: $bdir/$auszug"
