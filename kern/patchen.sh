#!/bin/sh
# Erzeugt die Fassungen von meridian_core.sv und pinsel.sv fuer den Elite II (Chip-RAM im DDR2,
# Leuchthof im Block-RAM) aus dem aktuellen meridian/rtl. Alles steht hinter `ifdef CHIPRAM_AUSSEN
# bzw. HOF_BRAM; ohne die Defines sind die Dateien gleichwertig zum Original.
#   kern/patchen.sh [ziel]     (Vorgabe: sim/rtl)
set -e
hier=$(cd "$(dirname "$0")/.." && pwd)
quelle="${MERIDIAN_RTL:-$hier/../meridian/rtl}"   # MERIDIAN_RTL: rtl/ eines Klons von MERIDIAN_MiSTer
ziel=${1:-"$hier/sim/rtl"}
mkdir -p "$ziel"
for d in meridian_core pinsel kran; do   # kran: Spaltenkopie fuer SCHUB (aus dem MiSTer-Kern mit SCHUB)
    cp "$quelle/$d.sv" "$ziel/$d.sv"
    patch -s --no-backup-if-mismatch "$ziel/$d.sv" < "$hier/kern/rtl-patch/$d.patch"
done
echo "gepatcht nach $ziel"
