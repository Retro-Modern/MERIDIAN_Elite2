#!/bin/bash
# Baut die Kern-Anwendung von TRX64U samt MERIDIAN fuer die Elite II (u64ii) nativ auf dem Mac:
#   ./bauen.sh [Checkout]      (Vorgabe ../../fremd/TRX64U-MultiCore)
# Ergebnis: <Checkout>/host-app/target/u64ii/riscv/coreapp/result/coreapp.{bin,app,elf}
#
# Warum nicht im Container u64-build-env, wie TRX64U es vorsieht: auf diesem Mac gibt es kein Docker.
# Die Werkzeugkette ist xPack riscv-none-elf-gcc 14.2 unter werkzeug/riscv/ (nicht im Repo). Vier Stellen, an denen der Bau sonst still oder laut scheitert:
#   * AR muss das ar der Werkzeugkette sein. Mit dem ar des Mac entsteht ein leeres liblwip.a, und der
#     Fehler zeigt sich erst beim Binden als hundert fehlende Symbole.
#   * GCC 14 trennt die CSR-Befehle ab: ohne zicsr scheitert FreeRTOS an `csrc mstatus`.
#   * Die Makefiles rufen `python`, den es auf dem Mac nur als python3 gibt.
#   * checksum und hex2bin (vendor/gideon/tools) muessen fuer den Mac uebersetzt sein.
set -euo pipefail
HIER="$(cd "$(dirname "$0")" && pwd)"
ROOT="${1:-$HIER/../../fremd/TRX64U-MultiCore}"; ROOT="$(cd "$ROOT" && pwd)"
TC="$(ls -d "$HIER"/../../werkzeug/riscv/xpack-riscv-none-elf-gcc-*/bin 2>/dev/null | tail -1)"
[ -x "$TC/riscv-none-elf-gcc" ] || { echo "bauen: keine Werkzeugkette unter werkzeug/riscv/" >&2; exit 1; }
command -v gmake >/dev/null || { echo "bauen: gmake fehlt (brew install make)" >&2; exit 1; }

PYDIR="$(mktemp -d)"; trap 'rm -rf "$PYDIR"' EXIT
ln -s "$(command -v python3)" "$PYDIR/python"
export PATH="$PYDIR:$TC:$PATH"
M=(CROSS=riscv-none-elf- AR=riscv-none-elf-ar)

"$HIER/einbau.sh" "$ROOT"

make -C "$ROOT/vendor/gideon/tools" checksum hex2bin >/dev/null
for w in checksum hex2bin; do
    [ -e "$ROOT/host-app/tools/$w" ] || ln -s "../../vendor/gideon/tools/$w" "$ROOT/host-app/tools/$w"
done

gmake -C "$ROOT/host-app/target/libs/riscv/lwip" "${M[@]}"
gmake -C "$ROOT/host-app/target/libs/riscv/lvgl" "${M[@]}"
# ein leeres Archiv ist der Fehler von oben (AR)
[ "$(riscv-none-elf-ar t "$ROOT/host-app/target/libs/riscv/lwip/result/liblwip.a" | wc -l)" -gt 10 ] ||
    { echo "bauen: liblwip.a ist leer" >&2; exit 1; }

A="$ROOT/host-app/target/u64ii/riscv/coreapp"
# Fassung aus kern/VERSION, dahinter der Stand von TRX64U; Datum des letzten Commits hier (nicht das von TRX64U). Eine
# Anwendung fuer fremde Kerne (MER_OHNE_STROEME=1, siehe einbau.sh) behaelt Alex' Angaben.
F=(MER_FASSUNG= MER_DATUM=)
if [ "${MER_OHNE_STROEME:-0}" != 1 ]; then
    FASSUNG="$(python3 "$ROOT/tools/semver.py" get "$HIER/../VERSION")"
    DATUM="$(git -C "$HIER" log -n 1 --format=%cd --date=format:'%F %R' -- .. 2>/dev/null || true)"
    F=("MER_FASSUNG=$FASSUNG+trx.$(git -C "$ROOT" rev-parse --short=8 HEAD)" "MER_DATUM=${DATUM:-$(date '+%F %R')}")
fi
gmake -C "$A" gitinfo "${F[@]}"
gmake -C "$A" -j8 "${M[@]}" MARCH=rv32im_zicsr_zifencei "${F[@]}"
python3 "$ROOT/tools/stamp_version.py" read "$A/result/coreapp.bin" | sort -u | sed 's/^/bauen: Fassung /'

# Pruefen, was hier pruefbar ist: der Deskriptor ist drin, der Lesebefehl auch, das Abbild passt
E="$A/result/coreapp.elf"
# ohne -q: grep -q hoert beim ersten Treffer auf, nm bekommt SIGPIPE, und mit pipefail gilt das als Fehlschlag (20.11.2026 einmal passiert)
riscv-none-elf-nm "$E" | grep ' meridian_desc$' >/dev/null || { echo "bauen: meridian_desc fehlt im ELF" >&2; exit 1; }
grep -q "MERIDIAN 816" "$A/result/coreapp.bin" || { echo "bauen: MERIDIAN fehlt im .bin" >&2; exit 1; }
riscv-none-elf-size "$E"
ls -l "$A/result/"
echo "bauen: fertig, $A/result/coreapp.bin"

# Die Host-App bekommt dieselbe Behebung der Tastatur (einbau.sh, enable_scan), sonst geht im Bootmenue keine Taste.
# Gebaut wird sie hier nur; ins Flash kommt sie als .txu ueber den Dateibrowser des Hosts (Handbuch 9.3), und das ist
# Flashen. Zwischen v0.2.0 und dem Checkout hat sich unter host-app/software/hostapp nichts geaendert
# (20.11.2026 nachgesehen), die gebaute App ist also die installierte 0.2.0 plus die zwei Zeilen.
H="$ROOT/host-app/target/u64ii/riscv/hostapp"
gmake -C "$H" gitinfo
gmake -C "$H" -j8 "${M[@]}" MARCH=rv32im_zicsr_zifencei
riscv-none-elf-nm "$H/result/hostapp.elf" | grep ' _ZN13Hw_I2C_Driver11enable_scanEbb$' >/dev/null ||
    { echo "bauen: enable_scan fehlt in der Host-App" >&2; exit 1; }
riscv-none-elf-size "$H/result/hostapp.elf"
echo "bauen: fertig, $H/result/hostapp.app"
