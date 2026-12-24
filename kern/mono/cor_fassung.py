#!/usr/bin/env python3
"""Schreibt die Fassung aus kern/VERSION in ein .cor: cor_fassung.py EIN.cor AUS.cor
Nur ansehen und pruefen:                               cor_fassung.py EIN.cor

Der letzte Schritt vor jedem Release, nach cor_pack.py replace-app oder cor_bit.py: beide lassen die
Fassung im Manifest stehen. Die zeigt das Bootmenue des Hosts. Im Menue des Kerns steht dagegen (F8, Build) die
Fassung der Anwendung, die bauen.sh hineinschreibt. Beide muessen gleich sein, sonst bricht das Werkzeug ab. Bis
zum 19.12.2026 trugen alle Fassungen dieselben Angaben (0.0.1 und 0.2.0-dev+135d71b7), niemand konnte sie unterscheiden.

Die Werkzeuge von TRX64U sucht es unter fremd/, sonst dort, wohin TRXTOOLS zeigt (<TRX64U-MultiCore>/tools)."""
import os
import sys

HIER = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.environ.get("TRXTOOLS") or os.path.join(HIER, "../../fremd", os.environ.get("TRXBAUM", "TRX64U-MultiCore"), "tools"))
import cor_pack as cp
import semver
import stamp_version

if len(sys.argv) not in (2, 3):
    sys.exit(__doc__)
soll = semver.read_file(os.path.join(HIER, "../VERSION"))
blob = open(sys.argv[1], "rb").read()
m, saetze = cp.parse(blob)
if m.get("id") != "meridian":
    sys.exit("cor_fassung: das ist nicht der MERIDIAN, sondern %r" % m.get("id"))
app = sorted(set(stamp_version.read(saetze[cp.T_APP])))
print("Manifest: %s   Anwendung: %s   kern/VERSION: %s" % (m["version"], ", ".join(app) or "keine", soll))
if [a.split("+")[0] for a in app] != [soll]:
    sys.exit("cor_fassung: die Anwendung traegt nicht %s - erst bauen.sh und cor_pack.py replace-app" % soll)
if len(sys.argv) == 2:
    sys.exit(0 if m["version"] == soll else "cor_fassung: das Manifest traegt nicht %s" % soll)
neu = cp.retag(blob, soll)
open(sys.argv[2], "wb").write(neu)
print("%s: %d Byte, Fassung %s" % (sys.argv[2], len(neu), soll))
