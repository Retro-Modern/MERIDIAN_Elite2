#!/usr/bin/env python3
"""Dasselbe .cor mit einem anderen Bitstrom: cor_bit.py ALT.cor NEU.bit AUS.cor

Tauscht nur den Bitstrom (Satz T_BIT) und im Manifest bit_size und bit_sha256.
Anwendung, Bild, Menü und alles andere bleiben Byte für Byte – so wie
cor_pack.py replace-app es für die Anwendung macht. Gedacht für Läufe, die nur
ROM-Inhalte tauschen (rom_tausch.py)."""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../fremd", os.environ.get("TRXBAUM", "TRX64U-MultiCore"), "tools"))
import cor_pack as cp

alt, bit, aus = sys.argv[1:4]
blob, neu = open(alt, "rb").read(), open(bit, "rb").read()
assert blob[:8] == cp.MAGIC, "kein .cor"
saetze, pos = [], 12
while pos < len(blob):
    t, n = struct.unpack("<II", blob[pos:pos + 8])
    saetze.append([t, blob[pos + 8:pos + 8 + n]])
    pos += 8 + n
assert saetze[0][0] == cp.T_MANIFEST and [s[0] for s in saetze].count(cp.T_BIT) == 1
idcode, _ = cp.scan_config(cp.bit_config_data(neu))
m = json.loads(saetze[0][1])
assert "%08x" % idcode == m["idcode"], (idcode, m["idcode"])
m.update(bit_size=len(neu), bit_sha256=cp.sha(neu))
saetze[0][1] = json.dumps(m, sort_keys=True, separators=(",", ":")).encode()
for s in saetze:
    if s[0] == cp.T_BIT:
        s[1] = neu
body = b"".join(cp.rec(t, v) for t, v in saetze)
open(aus, "wb").write(cp.MAGIC + struct.pack("<I", len(body)) + body)
print(f"{aus}: {12 + len(body)} Byte, Bitstrom {m['bit_sha256'][:8]}…")
