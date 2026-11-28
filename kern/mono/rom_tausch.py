#!/usr/bin/env python3
"""ROM-Inhalt im gerouteten Stand tauschen: aus dem Auszug der Block-RAMs (rom_dump.tcl)
und der neuen .hex die INIT-Zeilen als Tcl erzeugen. Vorher wird mit der ALTEN .hex
geprüft, dass die Zuordnung stimmt – nur dann wird geschrieben."""
import re, sys
auszug, alt_hex, neu_hex, ziel = sys.argv[1:5]
def lesen(p):
    return [int(z, 16) for z in open(p).read().split()]
alt, neu = lesen(alt_hex), lesen(neu_hex)
assert len(alt) == len(neu) == 16384
zellen, z = {}, None
for zeile in open(auszug):
    if zeile.startswith("CELL "):
        z = zeile.split()[1]; zellen[z] = {}
    elif zeile.startswith("  ") and z:
        t = zeile.split()
        zellen[z][t[0]] = t[1] if len(t) > 1 else ""
def init_aus(daten, e):
    breite = int(e["READ_WIDTH_A"]); lo, hi = int(e["ram_slice_begin"]), int(e["ram_slice_end"])
    a0, a1 = int(e["ram_addr_begin"]), int(e["ram_addr_end"])
    assert hi - lo + 1 == breite and breite in (1, 2, 4), (breite, lo, hi)
    bits = 0
    for i, adr in enumerate(range(a0, a1 + 1)):
        bits |= ((daten[adr] >> lo) & ((1 << breite) - 1)) << (i * breite)
    return {f"INIT_{n:02X}": f"256'h{(bits >> (256 * n)) & ((1 << 256) - 1):064X}" for n in range(128)}
aus = []
for name, e in sorted(zellen.items()):
    soll = init_aus(alt, e)
    falsch = [k for k in soll if soll[k].upper() != e[k].upper()]
    if falsch:
        sys.exit(f"{name}: Zuordnung stimmt NICHT ({len(falsch)} von 128 Zeilen weichen ab, z. B. {falsch[0]}: {e[falsch[0]]} statt {soll[falsch[0]]})")
    nichtnull = [k for k in e if k.startswith("INITP_") and int(e[k].split("h")[1], 16)]
    assert not nichtnull, nichtnull
    neu_init = init_aus(neu, e)
    geaendert = [k for k in neu_init if neu_init[k] != soll[k]]
    print(f"{name}: Bits {e['ram_slice_begin']}..{e['ram_slice_end']}, alter Inhalt stimmt in allen 128 Zeilen; {len(geaendert)} Zeilen ändern sich")
    for k in geaendert:
        aus.append(f"set_property {k} {{{neu_init[k]}}} [get_cells {{{name}}}]")
open(ziel, "w").write("\n".join(aus) + "\n")
print(f"{len(aus)} Zeilen nach {ziel}")
