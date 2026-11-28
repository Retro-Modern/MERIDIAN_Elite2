#!/bin/bash
# Baut und startet test_meridian.cc nativ auf dem Mac, gegen die Quellen des TRX64U-Checkouts
# (Vorgabe: ../../fremd/TRX64U-MultiCore). Kein RISC-V noetig. ./test.sh [Checkout]
set -euo pipefail
HIER="$(cd "$(dirname "$0")" && pwd)"
ROOT="${1:-$HIER/../../fremd/TRX64U-MultiCore}"; ROOT="$(cd "$ROOT" && pwd)"
TST="$ROOT/tests/coreapp"
# die Liste der Grundquellen so, wie run.sh sie fuehrt (BASEL), damit sie mit dem Checkout mitgeht
BASEL="$(sed -n 's/^BASEL="\(.*\)"$/\1/p' "$TST/run.sh")"
DIRS=("$ROOT/coreapp/src" "$ROOT/coreapp/cores" "$ROOT/app/loaders" "$ROOT/app/video" "$ROOT/app/lib/cbm1541" "$ROOT/app/edit" "$ROOT/host-app/software/hostapp" "$TST")
src() { for d in "${DIRS[@]}"; do [ -f "$d/$1" ] && { echo "$d/$1"; return; }; done; echo "fehlt: $1" >&2; exit 2; }
FILES=("$HIER/meridian.cc")
for f in $BASEL desc_check.cc; do FILES+=("$(src "$f")"); done
INC=(-DGOLDEN_DIR=\"$TST/golden\" -DCOREAPP_DIR=\"$ROOT/coreapp\" -DVIDEOMODE_NO_BOARD=1 -I"$HIER" -I"$ROOT/host-app/software/io/c64")
for d in "${DIRS[@]}" "$ROOT/uicore" "$TST/ftpstub" "$TST/hidstub" "$ROOT/host-app/software/io/usb"; do INC+=(-I"$d"); done
OUT="${TMPDIR:-/tmp}/test_meridian.$$"
c++ -std=gnu++11 -Wall -Wno-unused-function -Wno-inconsistent-missing-override -Wno-unused-private-field -fno-exceptions -pthread "${INC[@]}" -o "$OUT" "$HIER/test_meridian.cc" "${FILES[@]}"
"$OUT"; rc=$?; rm -f "$OUT"; exit $rc
