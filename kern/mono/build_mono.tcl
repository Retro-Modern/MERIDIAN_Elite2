# MERIDIAN 816 als GROSSKERN von TRX64U (PROBEBAU 19.11.2026): Host und Rechner flach in einem Bitstream des XC7A50T,
# nach cores/cpc/mono/build_mono.tcl. Seit 20.11.2026 mit dem Chip-RAM im DDR2 (kern/trx/mer_chipram.v).
# Liegt im TRX64U-Baum unter cores/meridian/mono/; die Host-Dateien kommen aus der Kopie des CPC (cores/cpc/mono/host),
# unveraendert. meridian_core.sv und pinsel.sv sind die gepatchten aus kern/patchen.sh (CHIPRAM_AUSSEN, HOF_BRAM).
set part xc7a50tfgg484-1
set bdir build_mono
if {[info exists ::env(TRX_BUILD)] && $::env(TRX_BUILD) ne ""} { set bdir $::env(TRX_BUILD) }
set stop route
if {[info exists ::env(TRX_STOP)] && $::env(TRX_STOP) ne ""} { set stop $::env(TRX_STOP) }
set fpga_type 2
set core ../vendor/icepi
source ../tools/vivado_lib.tcl
set common ../cores/common
set hd     ../cores/cpc/mono/host
set cpc    ../cores/cpc
set mer    ../cores/meridian
set zx     ../cores/zx
file mkdir $bdir
set ::trx_build $bdir
set ::env(TRX_MONO) 1


# the host's VHDL list (Gideon's blocks, the RISC-V with its caches)
source $hd/gideon_vhdl.tcl
# slip_encoder.vhd (UART zum WLAN-Modul) mit unserer Behebung vom 23.12.2026: Kommen die Daten zu spaet aus dem DDR2, ging das letzte Byte
# mehrfach hinaus und die WLAN-Verbindung riss ab. Gemeldet als Patch 0008 (Jondalar/TRX64U-MultiCore#500); steht er im Checkout, ist die
# Datei dieselbe.
set neu [list]; set n 0
foreach f $gvhdl { if {[file tail $f] eq "slip_encoder.vhd"} { lappend neu $mer/trx/slip_encoder.vhd; incr n } else { lappend neu $f } }
if {$n != 1} { error "slip_encoder.vhd: $n mal in gideon_vhdl.tcl statt einmal" }
set gvhdl $neu
puts "=== slip_encoder.vhd aus $mer/trx"
# Defines: the host's switches from TRX_FEATURES (as the reference core derives them) and the variant's
set trx_on {jtag}
if {[info exists ::env(TRX_FEATURES)] && $::env(TRX_FEATURES) ne ""} { set trx_on [split $::env(TRX_FEATURES) ", "] }
set defs {}
if {"uci" ni $trx_on}     { lappend defs NO_UCI }
if {"jtag" ni $trx_on}    { lappend defs NO_JTAG_DBG }
if {"streams" ni $trx_on} { lappend defs NO_STREAMS }
if {[info exists ::env(TRX_DEFS)]} { foreach d $::env(TRX_DEFS) { lappend defs $d } }
set defs [lsort -unique $defs]
set synth_defs {}
foreach d $defs { lappend synth_defs -verilog_define $d }
puts "=== T164 mono: defines $defs"

create_project -in_memory -part $part
set_property target_language Verilog [current_project]
set_msg_config -id {Project 1-486} -new_severity INFO

trx_ip gt_hdmi xilinx.com:ip:gtwizard [list \
  CONFIG.identical_val_tx_line_rate {1.5} \
  CONFIG.identical_val_tx_reference_clock {150.000} \
  CONFIG.identical_val_rx_line_rate {1.5} \
  CONFIG.identical_val_rx_reference_clock {150.000} \
  CONFIG.identical_val_no_rx {true} \
  CONFIG.gt0_val {true} CONFIG.gt1_val {true} CONFIG.gt2_val {true} CONFIG.gt3_val {true} \
  CONFIG.gt0_val_tx_refclk {REFCLK0_Q0} CONFIG.gt1_val_tx_refclk {REFCLK0_Q0} \
  CONFIG.gt2_val_tx_refclk {REFCLK0_Q0} CONFIG.gt3_val_tx_refclk {REFCLK0_Q0} \
  CONFIG.gt0_val_encoding {None} CONFIG.gt0_val_tx_data_width {20} CONFIG.gt0_val_tx_int_datawidth {20} \
  CONFIG.gt0_val_txbuf_en {true} CONFIG.gt0_usesharedlogic {1} CONFIG.gt_val_drp {false} \
]

# host (the file list of host/build.tcl as in cores/amiga1200/mono/build_mono.tcl)
# Fuenf Host-Dateien kommen aus kern/trx (MERIDIAN-Fassungen, Begruendung im Kopf der Dateien):
#   hdmi_timing.v, hdmi_out.v  zwei feste Summen des Bildmodus aus Registern, sonst reicht das Timing bei 150 MHz nicht (Lauf 38)
#   ddr2_port.v  mig_arb laesst den Ausleser des Pixel-Layers gegen c_ (Chip-RAM, ZUSATZ) dran - sonst schwarze Zeilen
#   bling_io.v   die LED-Leisten mit Farbspeicher (Alex hat die Effekte aus dem Bitstrom genommen, ADR 0007); seit Lauf 25 auch
#                die Gehaeuseleiste der Elite II (APA102)
#   top.v        haengt LED_DATA/LED_CLOCK an bling_io statt an 0 (Lauf 25)
read_verilog -sv $hd/hdmi_gtp.v
# T164 G4: the encoder is mono/host/hdmi_enc (six forked files); the three unforked ones come from the vendor tree
read_verilog -sv [list {*}[glob $hd/hdmi_enc/*.sv] $hd/hdmi_enc/hdmi.v $core/hdmi/audio_sample_packet.sv $core/hdmi/audio_info_frame.sv \
  $core/hdmi/source_product_description_info_frame.sv]
read_verilog [list $mer/trx/top.v $hd/vic_scaler.v $hd/pal_ram.v $mer/trx/hdmi_out.v $mer/trx/hdmi_timing.v $hd/mode_req.v $hd/cdce_mode.v $hd/tmds_rep.v $hd/mode_ctl.v $hd/c64u_keyboard.v $hd/bling_keyboard.v $hd/jtag_dbg.v $mer/trx/ddr2_port.v $hd/ddr2_ctrl.v $hd/ddr2_lean.v $hd/cal_seq.v $hd/i2s_out.v $hd/trx_gain.v $hd/trx_tone.v $hd/portlock_clk.v $hd/esp_ctl.v $hd/ui_buttons.v \
  $hd/con_ring.v $hd/pktport_host.v $hd/app_i2c.v $hd/overlay.v $hd/usb_phy.v $common/iec_bus.v \
  $hd/cart_fill.v $common/trx_io.v $common/trx_sys.v $common/dma_win.v $hd/pix_layer.v $hd/c64_text.v $common/trx_engine.v \
  $common/drv_dbg.v $hd/app_input.v $hd/rv_dbg.v $mer/trx/bling_io.v $hd/case_leds.v $hd/reu_ddr_map.v $hd/dfx_decouple.v]
read_vhdl -library work $gvhdl

# Schicht 2: layer2_meridian.v wird das Modul "layer2", das top.v einsetzt
set fh [open $mer/layer2_meridian.v]; set txt [read $fh]; close $fh
set n [regsub {module layer2_meridian } $txt {module layer2 } txt]
if {$n != 1} { error "layer2_meridian.v: 'module layer2_meridian ' nicht genau einmal" }
set fh [open $bdir/layer2_mono.v w]; puts -nonewline $fh $txt; close $fh
# die ROM-Pfade in meridian_e2.v absolut machen ($readmemh liest relativ zum Arbeitsordner)
set romdir [file normalize $mer/rom]
set fh [open $mer/trx/meridian_e2.v]; set txt [read $fh]; close $fh
set txt [string map [list {"rom/} "\"$romdir/"] $txt]
set fh [open $bdir/meridian_e2.v w]; puts -nonewline $fh $txt; close $fh
set cpu $mer/rtl/cpu65c816
read_verilog -sv [list $cpu/P65C816_pkg.sv $cpu/P65C816.sv $cpu/mcode.sv $cpu/AddrGen.sv $cpu/ALU.sv $cpu/AddSubBCD.sv]
read_verilog [list $cpu/BCDAdder.v $cpu/adder4.v $cpu/bit_adder.v]
# meridian_core.sv und pinsel.sv in rtl/ sind die gepatchten (kern/patchen.sh), der Rest unveraendert -
# ausser der ORGEL: die kommt als kleine Fassung aus rtl-neu/ (dieselben Werte, gut 40 % weniger LUTs).
# zusatz.sv fehlt mit Absicht: ZUSATZ_AUSSEN, die SDRAM-Steuerung ersetzt mer_zusatz.v am DDR2
foreach m {meridian_core kobold pinsel pforte bote kran lotse truhe draht} { read_verilog -sv $mer/rtl/$m.sv }
read_verilog -sv $mer/rtl-neu/orgel.sv
# mer_pixw.v statt cores/cpc/trx/cpc_pixw.v: der rechnet den Zeilenabstand fest mit 720, der MERIDIAN braucht 640
read_verilog [list $mer/trx/mer_pixw.v $zx/shared/zxcpc_audio.v $mer/trx/mer_chipram.v $mer/trx/mer_zusatz.v $mer/trx/mer_ddrwahl.v $mer/trx/mer_regs.v $mer/trx/mer_ioctl.v $mer/trx/mer_tasten.v $mer/trx/mer_sid.v $mer/trx/mer_leds.v ../cores/c64u/sid_sock_audio_c64u.v ../cores/c64u/pktport_core_c64u.v ../cores/c64u/udp_stream_c64u.v ../cores/c64u/udp_audio_c64u.v ../cores/c64u/stream_mux_c64u.v $bdir/meridian_e2.v $bdir/layer2_mono.v]
lappend synth_defs -verilog_define CHIPRAM_AUSSEN -verilog_define ZUSATZ_AUSSEN -verilog_define HOF_BRAM -verilog_define SID_AUSSEN
# SCHUB (RV32IM, VexRiscv) nur mit MER_SCHUB=1. Der VexRiscv in schub/ ist seit Lauf 22 mit 32 KiB Befehls- und 16 KiB
# Datencache erzeugt (MiSTer 64 + 32, Lauf 21 16 + 16). 32 + 32 passt nicht: im Block-RAM fehlen zwei Kacheln (Kennungen
# 1024 x 19 passen nicht in einen RAMB18), im verteilten RAM scheitert das Platzieren (Lauf 22a, 21.11.2026). Laut
# Simulation rechnet DOOM in E1M1 mit 32/16 rund 3-4 ms je Bild schneller als mit 16/16 (LIESMICH, Lauf 21). $CD00 gehoert SCHUB,
# die SID-Sockel liegen seit Lauf 21 auf $CE00 (mit und ohne SCHUB). KRAN kommt dann mit der Spaltenkopie (rtl-patch).
if {[info exists ::env(MER_SCHUB)] && $::env(MER_SCHUB) eq "1"} {
    read_verilog -sv [list $mer/schub/schub.sv]
    read_verilog [list $mer/schub/VexRiscv.v]
    lappend synth_defs -verilog_define SCHUB
    puts "=== MERIDIAN mit SCHUB"
}

read_xdc $hd/ddr2_pins.xdc
read_xdc $hd/pins.xdc
read_xdc $hd/gtp_pins.xdc
read_xdc $hd/usb_pins.xdc

set incs [list $core $hd]
# TRX_SYNTH (Lauf 40, 26.12.2026): Direktive fuer die Synthese, z. B. AreaOptimized_high - der Chip ist nach opt zu 92 % voll,
# und ob das Timing aufgeht, haengt dann am Platzieren (Lauf 39: sechs Versuche, keiner). Leer = wie bisher.
set synth_dir {}
if {[info exists ::env(TRX_SYNTH)] && $::env(TRX_SYNTH) ne ""} { set synth_dir [list -directive $::env(TRX_SYNTH)]; puts "=== Synthese mit $synth_dir" }
synth_design -top top -part $part -generic FPGA_TYPE=$fpga_type -include_dirs $incs {*}$synth_defs {*}$synth_dir
set mer_clk [get_clocks -quiet -of_objects [get_pins -quiet -hier -filter {NAME =~ *mer/mmcm/CLKOUT*}]]
puts "=== MERIDIAN-Takte: $mer_clk"
if {[llength $mer_clk]} { set_clock_groups -asynchronous -group $mer_clk }
report_utilization -file $bdir/utilization_synth.rpt
report_utilization -hierarchical -hierarchical_depth 8 -file $bdir/utilization_hier_synth.rpt
write_checkpoint -force $bdir/synth.dcp
puts "=== T164 mono: synthesis done"
if {$stop eq "synth"} { return }

opt_design
opt_design -control_set_merge
write_checkpoint -force $bdir/opt.dcp
report_utilization -file $bdir/utilization_opt.rpt

proc impl_pass {place_dir} {
  place_design -directive $place_dir
  phys_opt_design -directive AggressiveExplore
  if {$::stop eq "place"} { return 1000.0 }
  route_design -directive Explore
  phys_opt_design -directive AggressiveExplore
  set p [get_timing_paths -setup -max_paths 1]
  if {[llength $p] == 0} { return 1000.0 }
  foreach d {AlternateReplication AggressiveFanoutOpt} {
    if {[get_property SLACK $p] >= 0} break
    phys_opt_design -directive $d
    set p [get_timing_paths -setup -max_paths 1]
    puts "=== post-route phys_opt $d: WNS [get_property SLACK $p] ns"
  }
  return [get_property SLACK $p]
}
# pass 1 is the C128's flat flow
set wns [impl_pass ExtraTimingOpt]
puts "=== impl pass 1 (ExtraTimingOpt): WNS $wns ns"
if {$wns < 0 && $stop eq "route"} {
  write_checkpoint -force $bdir/routed_pass1.dcp
  set best $wns; set best_dcp $bdir/routed_pass1.dcp
  foreach dir {AltSpreadLogic_high} {
    open_checkpoint $bdir/opt.dcp
    set w [impl_pass $dir]
    puts "=== impl pass ($dir): WNS $w ns"
    if {$w > $best} { set best $w; write_checkpoint -force $bdir/routed_alt.dcp; set best_dcp $bdir/routed_alt.dcp }
  }
  open_checkpoint $best_dcp
  puts "=== kept: $best_dcp (WNS $best ns)"
}
write_checkpoint -force $bdir/routed.dcp
report_utilization -file $bdir/utilization.rpt
report_utilization -hierarchical -hierarchical_depth 8 -file $bdir/utilization_hier.rpt
report_timing_summary -max_paths 5 -file $bdir/timing.rpt
report_route_status -file $bdir/route_status.rpt
report_design_analysis -congestion -file $bdir/congestion.rpt
puts "=== T164 mono: reports written"
if {$stop eq "route"} {
  write_bitstream -force $bdir/meridian_mono.bit
  puts "=== bitstream: $bdir/meridian_mono.bit [file size $bdir/meridian_mono.bit] bytes"
}
