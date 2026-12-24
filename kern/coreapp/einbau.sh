#!/bin/bash
# Baut die Kern-Anwendung des MERIDIAN in einen TRX64U-Checkout ein: ./einbau.sh [Checkout]
# (Vorgabe ../../fremd/TRX64U-MultiCore). Laesst sich wiederholen: was schon drin ist, bleibt, wie es ist.
#
#   coreapp/cores/meridian.cc, meridian_regs.h     der Deskriptor (ID "MERI", passt zu kern/trx/meridian_e2.v)
#   coreapp/cores/meridian_draht.cc                 die DRAHT-Bruecke auf TCP 8160 (nur im Bau fuer die Platine)
#   coreapp/cores/cores.h, coreapp/src/table.cc     angemeldet neben dem 264
#   host-app/.../riscv/coreapp/Makefile             mitgebaut fuer die Elite II (u64ii)
#   coreapp/src/run.cc                              die Sperre des Kerns als g_kern_sperre (fuer die DRAHT-Bruecke)
#   coreapp/src/dmasvc.cc                           neuer Befehl 0xFF90 auf TCP 64: Speicher lesen (fuer werkzeug/e2.py)
#   tests/coreapp/test_meridian.cc, run.sh, cores.txt   der Test laeuft mit der Reihe der anderen
#
# Warum 0xFF90: REST nimmt hoechstens 256 Bytes je Aufruf (OP_DATA_MAX), ein Bild sind 600 KB. Der DMA-Dienst
# hat einen Puffer von 200000 Bytes und schickt die Bytes ohne JSON und Base64 zurueck.
set -euo pipefail
HIER="$(cd "$(dirname "$0")" && pwd)"
ROOT="${1:-$HIER/../../fremd/TRX64U-MultiCore}"; ROOT="$(cd "$ROOT" && pwd)"
fehl() { echo "einbau: $*" >&2; exit 1; }

cp "$HIER/meridian.cc" "$HIER/meridian_regs.h" "$HIER/meridian_leiste.h" "$HIER/meridian_sid.h" "$HIER/meridian_draht.cc" "$HIER/amiga_fern.h" "$ROOT/coreapp/cores/"
cp "$HIER/test_meridian.cc" "$ROOT/tests/coreapp/"

# einfuegen DATEI MARKE ZEILE: ZEILE hinter die (einzige) Zeile mit MARKE, wenn ZEILE noch nicht drin ist
einfuegen() {
    local f="$1" marke="$2" zeile="$3"
    grep -qF -- "$zeile" "$f" && return 0
    [ "$(grep -cF -- "$marke" "$f")" = 1 ] || fehl "$f: '$marke' steht nicht genau einmal darin"
    python3 - "$f" "$marke" "$zeile" <<'EOF'
import sys
f, marke, zeile = sys.argv[1:]
z = open(f).read().split("\n")
i = next(k for k, s in enumerate(z) if marke in s)
z.insert(i + 1, zeile)
open(f, "w").write("\n".join(z))
EOF
    grep -qF -- "$zeile" "$f" || fehl "$f: nicht eingefuegt"
}

einfuegen "$ROOT/coreapp/cores/cores.h" "extern const CoreDesc c264_desc;" "extern const CoreDesc meridian_desc;"
einfuegen "$ROOT/coreapp/src/table.cc" "    &c264_desc," "    &meridian_desc,"
einfuegen "$ROOT/host-app/target/u64ii/riscv/coreapp/Makefile" "			c264.cc \\" "			meridian.cc \\"
# die DRAHT-Bruecke (TCP 8160) nur auf der Platine: sie braucht lwIP und FreeRTOS, die Tests nehmen meridian.cc ohne sie
einfuegen "$ROOT/host-app/target/u64ii/riscv/coreapp/Makefile" "			meridian.cc \\" "			meridian_draht.cc \\"
# die Sperre des Kerns fuer die DRAHT-Bruecke: sie prueft den Halt und schreibt ins DDR2 unter ihr, wie ein Poll (meridian_draht.cc)
einfuegen "$ROOT/coreapp/src/run.cc" '#include "exec.h"' 'CoreLock *g_kern_sperre;                    // MERIDIAN: die DRAHT-Bruecke nimmt die Sperre wie ein Poll (einbau.sh)'
einfuegen "$ROOT/coreapp/src/run.cc" '    static CoreLock core_lock(&board_os);' '    g_kern_sperre = &core_lock;'
einfuegen "$ROOT/tests/coreapp/cores.txt" "c264: c264.cc c264_regs.h" "meridian: meridian.cc meridian_regs.h"
einfuegen "$ROOT/tests/coreapp/run.sh" "run c264 test_c264.cc \$C264" "run meridian test_meridian.cc meridian.cc desc_check.cc \$BASEL"

# Tests und Werkzeuge, die table.cc mitbauen, brauchen den Deskriptor, den table.cc jetzt nennt
python3 - "$ROOT/tests/coreapp/run.sh" <<'EOF'
import sys
f = sys.argv[1]
z = open(f).read().split("\n")
for k, s in enumerate(z):
    # DESCS: gen_romreq (Einheit romreq der Gruppe shared) baut table.cc gegen diese Liste
    if (s.startswith("run ") and " table.cc " in s or s.startswith("DESCS=")) and " meridian.cc " not in s:
        assert " c264.cc " in s, s[:60]
        z[k] = s.replace(" c264.cc ", " c264.cc meridian.cc ", 1)
open(f, "w").write("\n".join(z))
EOF

# der DMA-Dienst: 0xFF90 = Adresse (4 Bytes), Laenge (4 Bytes) -> Anzahl (4 Bytes), dann so viele Bytes
D="$ROOT/coreapp/src/dmasvc.cc"
einfuegen "$D" "#define CMD_DEBUG_REG 0xFF76" "#define CMD_READMEM 0xFF90         // MERIDIAN (kern/coreapp/einbau.sh): Speicher ueber machine.read_mem, in Bloecken"
if ! grep -q "case CMD_READMEM:" "$D"; then
    python3 - "$D" <<'EOF'
import sys
f = sys.argv[1]
s = open(f).read()
marke = "    case CMD_DEBUG_REG: {\n"
assert s.count(marke) == 1, "case CMD_DEBUG_REG nicht genau einmal"
neu = r'''    case CMD_READMEM: {
        // Adresse und Laenge stehen vorn im Puffer, die Antwort wird dahinter gesammelt (nach den 4 Bytes der Anzahl).
        // Was machine.read_mem ablehnt, beendet die Antwort: die Anzahl sagt, wie weit es ging.
        static OpResult r;
        uint32_t adr = 0, n = 0, got = 0;
        if (len >= 8) {
            adr = buf[0] | (buf[1] << 8) | (buf[2] << 16) | ((uint32_t)buf[3] << 24);
            n = buf[4] | (buf[5] << 8) | (buf[6] << 16) | ((uint32_t)buf[7] << 24);
        }
        if (n > BUFFER_SIZE - 4) {
            n = BUFFER_SIZE - 4;
        }
        while (got < n) {
            uint32_t k = n - got > OP_DATA_MAX ? OP_DATA_MAX : n - got;
            OpIn in[2] = { in_int("address", (int32_t)(adr + got)), in_int("length", (int32_t)k) };
            if (ops_call(g_c, "machine.read_mem", in, 2, &r) || r.ndata != (int)k) {
                break;
            }
            memcpy(buf + 4 + got, r.data, k);
            got += k;
        }
        buf[0] = (uint8_t)got; buf[1] = (uint8_t)(got >> 8); buf[2] = (uint8_t)(got >> 16); buf[3] = (uint8_t)(got >> 24);
        write_socket(fd, buf, (int)(4 + got));
        break;
    }
'''
s = s.replace(marke, neu + marke)
open(f, "w").write(s)
EOF
fi
grep -q "case CMD_READMEM:" "$D" || fehl "$D: CMD_READMEM nicht eingebaut"

# Tastatur des Elite II (20.11.2026, auf der Platine: keine Taste, nirgends; nur C= beim Einschalten wirkte).
# Die Matrix der klassischen Tastatur liest der FPGA selbst ueber den I2C-Expander 0x21 (host/c64u_keyboard.v). Den Bus teilt
# er mit dem I2C-Master der Anwendung (host/app_i2c.v): der erste Befehl der Anwendung bei scan_enable = 0 parkt den Scanner,
# zurueck bekommt er den Bus erst mit scan_enable = 1. Gideons Treiber schreibt das bei i2c_unlock() aber nur, wenn vorher
# einmal enable_scan(true, false) lief (hw_i2c_drv.cc, `scanning`) - bei Gideon tut das U64Config (u64_config.cc), hier
# tat es niemand. custom_hardware_init() spricht vor dem Scheduler Codec, Hub und Expander an, und von da an stand der
# Scanner: die Matrix behielt, was er bis dahin gesehen hatte (deshalb ging C= beim Einschalten). Auf der C64U faellt das
# nicht auf, deren Tastatur kommt seriell ueber J8 (bling_keyboard.v). Eingeschaltet wird am Anfang von ultimate_main:
# erst dort laeuft der Scheduler, und enable_scan(false) im Lock wartet mit vTaskDelay. Alle spaeteren Zugriffe sperren.
# Vor dem Freigeben beide Ports des Expanders auf Eingang (Gegenpruefung 20.11.2026): Der Scanner parkt vor einem START,
# auch mitten in einer Zeile (vor dem Schreiben der Ausgabe oder dem Lesen), und custom_hardware_init stellt danach Port 0
# auf Ausgang mit 0x00. Liefe er in Richtung 1 (Zeilen treiben, Port 0 lesen) dort weiter, laese er 0x00, und eine ganze
# Zeile galte gut 11 ms als gedrueckt - in der Host-App kann das ein C= sein (Zeile 5), das den Direktstart abbricht, im
# Kern acht Phantomtasten. Mit beiden Ports auf Eingang liest der Rest der Zeile in beiden Richtungen "keine Taste"; die
# naechste Zeile stellt die Richtungen selbst ein. i2c_lock/unlock schreiben hier noch nichts (`scanning` ist noch nicht gesetzt).
for f in "$ROOT/coreapp/src/coreapp.cc" "$ROOT/host-app/software/hostapp/hostapp.cc"; do
    einfuegen "$f" '#include "startlog.h"' '#include "i2c_drv.h"                     // MERIDIAN-Einbau: Tastenscanner (einbau.sh)'
    einfuegen "$f" '    STARTLOG("phase main: the scheduler runs, the app starts");' \
        '    i2c->enable_scan(true, false);              // MERIDIAN-Einbau: den Bus dem Tastenscanner zurueckgeben (einbau.sh)'
    einfuegen "$f" '    STARTLOG("phase main: the scheduler runs, the app starts");' \
        '    i2c->i2c_lock("MERIDIAN-Einbau"); i2c->set_channel(I2C_CHANNEL_1V8);   // MERIDIAN-Einbau: Expander 0x21 erst ganz auf Eingang (einbau.sh)'
    einfuegen "$f" '    i2c->i2c_lock("MERIDIAN-Einbau"); i2c->set_channel(I2C_CHANNEL_1V8);' \
        '    i2c->i2c_write_byte(0x42, 0x06, 0xFF); i2c->i2c_write_byte(0x42, 0x07, 0xFF); i2c->i2c_unlock();   // MERIDIAN-Einbau: keine Phantomzeile beim Freigeben'
done
# Vor der Uebergabe an eine volle Firmware (Gideon) den Scanner wieder abschalten: legacy_clocks sperrt den Bus, setzt CDCE
# open und schreibt die Taktbausteine; mit `scanning` gesetzt schriebe i2c_unlock danach scan_enable = 1, das loescht CDCE
# open und laesst den Scanner bis zum Umladen des FPGA laufen. Manuell abgeschaltet schreibt unlock nichts, und der erste
# Befehl in legacy_clocks parkt ihn wie in 0.2.0. (Nicht ganz wie 0.2.0: der Expander steht beim IPROG dort, wo der Scanner
# war, nicht in Gideons Grundstellung - Gideons Firmware schreibt ihn ohnehin neu.)
einfuegen "$ROOT/host-app/software/hostapp/legacy.cc" '    cfw_iprog_seq(p->flash_addr, seq);' \
    '    i2c->enable_scan(false, false);             // MERIDIAN-Einbau: Scanner aus, wieder geparkt wie in 0.2.0 (einbau.sh)'

# Das Mausrad (13.12.2026): der Haken des USB-Treibers kennt nur Bewegung und Tasten. Die Rasten gehen daneben an
# meridian_mausrad (meridian.cc): wie die Maus sie meldet, nach der eingestellten Drehrichtung, +1 nach vorn. Schwach
# gebunden, weil die Host-App denselben Treiber ohne meridian.cc baut. Andere Kerne zaehlen nur mit, dort liest es niemand.
U="$ROOT/host-app/software/io/usb/usb_hid.cc"
einfuegen "$U" 'extern "C" bool userinterface_any_menu_active(void) __attribute__((weak));' \
    'extern "C" void meridian_mausrad(int rasten) __attribute__((weak));   // MERIDIAN-Einbau: das Mausrad (einbau.sh)'
einfuegen "$U" '        if (usb_hid_mouse_sink) {' \
    '            if (meridian_mausrad && wheel_v) meridian_mausrad(HidMouseInterpreter::applyWheelDirection(wheel_v, reversed_wheel));   // MERIDIAN-Einbau'

# Netzstroeme (stream.start_to): netops.cc baut die Paketkoepfe nach Gideons Karte - U64_UDP_BASE und U64_ETHSTREAM_ENA
# im U64-IO. Im MultiCore-Host kommt dort nichts an (ultimate_sys.vhd behaelt stream_ena fuer sich); die UDP-Sender gehoeren
# dem Kern. Der MERIDIAN fuehrt sie wie der c64u-Kern auf Registerseite 9 (kern/trx/mer_regs.v): Koepfe ab 0x9000, je 64
# Byte, Freigabe in 0x9100. Diese coreapp.bin liegt nur dem MERIDIAN bei, darum darf die Umleitung fuer die ganze Datei gelten.
N="$ROOT/coreapp/src/netops.cc"
# MER_OHNE_STROEME=1 (21.11.2026): eine Anwendung fuer FREMDE Kerne (trx64u.cor mit unserer Tastaturkorrektur, per
# cor_pack.py replace-app). Die behalten Alex' netops.cc unveraendert; die Umleitung oben gilt nur fuer den MERIDIAN.
if [ "${MER_OHNE_STROEME:-0}" = 1 ]; then
    git -C "$ROOT" checkout -- coreapp/src/netops.cc
    echo "einbau: netops.cc wie bei Alex (MER_OHNE_STROEME=1)"
else
einfuegen "$N" '#include "u64.h"' '#undef U64_ETHSTREAM_ENA                    // MERIDIAN-Einbau: Stroeme auf Registerseite 9 des Kerns (einbau.sh)'
einfuegen "$N" '#undef U64_ETHSTREAM_ENA' '#define U64_ETHSTREAM_ENA (*(volatile uint8_t *)(0x101A0000 + 0x9100))'
einfuegen "$N" '#define U64_ETHSTREAM_ENA (*(volatile' '#undef U64_UDP_BASE'
einfuegen "$N" '#undef U64_UDP_BASE' '#define U64_UDP_BASE (0x101A0000 + 0x9000)'
fi

# KEIN Eingriff in coreapp/src/update.cc (ein Versuch vom 20.11.2026 ist wieder heraus): der Host haelt den Kern selbst an,
# bevor ein Update laeuft - update.run_record kommt nur aus dem offenen Menue, und das Menue pausiert den Kern
# (run.cc open_menu -> Freeze::enter -> C64_STOP). Dass der MERIDIAN in der Pause nichts ins Fenster des Updaters
# schreibt, ist Sache seines Kerns (kern/trx/meridian_e2.v: Bildschreiber und BOTE/DRAHT stehen, solange halt_req anliegt).
# Amiga-Kern (A500/A1200): Tasten, Maus und Bild von aussen (amiga_fern.h, 21.11.2026). Die leere MemMap weicht der aus
# amiga_fern.h (die Bildpuffer ab 0x01000000), die Adressbreite waechst dafuer auf 25 Bit, und die drei Operationen kommen
# hinter amiga.mount_reset. Diese coreapp.bin kommt per cor_pack.py replace-app auch in amiga1200.cor aus dem Release.
A="$ROOT/coreapp/cores/amiga.cc"
python3 - "$A" <<'EOF2'
import sys
f = sys.argv[1]
s = open(f).read()
alt = 'static const MemMap amiga_mem = { 0, 0, false, "The Amiga\'s chip and slow RAM are the core\'s own SDRAM; no window of the application reaches them" };'
if alt in s:
    s = s.replace(alt, '#include "amiga_fern.h"                 // MERIDIAN-Einbau: Fernsteuerung (einbau.sh)')
assert '#include "amiga_fern.h"' in s, "amiga.cc: MemMap-Zeile nicht gefunden"
s = s.replace('MEM_OPS(r, amiga_mem, 0xFFFFFF);', 'MEM_OPS(r, amiga_mem, 0x01FFFFFF);')
assert 'MEM_OPS(r, amiga_mem, 0x01FFFFFF);' in s
m = '    r.add_op("amiga.mount_reset", mount_reset_arg, 1, op_mount_reset);\n'
if 'amiga_fern_register(r);' not in s:
    assert s.count(m) == 1
    s = s.replace(m, m + '    amiga_fern_register(r);                     // MERIDIAN-Einbau (einbau.sh)\n')
p = 'static int op_am_poll(CoreCtx *c, const OpArgs &, OpOut &o)\n{\n'
if 'amiga_fern_dienst(c);' not in s:
    assert s.count(p) == 1, "amiga.cc: op_am_poll nicht gefunden"
    s = s.replace(p, 'static void amiga_fern_dienst(CoreCtx *c);   // MERIDIAN-Einbau (amiga_fern.h)\n' + p + '    amiga_fern_dienst(c);\n')
open(f, 'w').write(s)
EOF2

# Der DMA-Dienst (TCP 64) startet nur fuer Kerne mit dma.prg (dmasvc.cc). Der Amiga hat keins, braucht aber den Befehl
# 0xFF90 fuer sein Bild (1,5 MB; REST gibt 256 Bytes je Aufruf her). Die uebrigen DMA-Befehle finden dort keine Operation
# und antworten mit einem Fehler.
python3 - "$D" <<'EOF2'
import sys
f = sys.argv[1]
s = open(f).read()
alt = '    if (started || !reg || !reg->find_op("dma.prg")) {'
neu = '    if (started || !reg || (!reg->find_op("dma.prg") && !reg->find_op("amiga.keys"))) {'
if alt in s:
    s = s.replace(alt, neu)
assert neu in s, "dmasvc.cc: Startbedingung nicht gefunden"
open(f, 'w').write(s)
EOF2

# Fassung und Datum der Anwendung (F8, Zeile Build): rules.mk nimmt beides aus dem Commit von TRX64U, darum sahen alle Fassungen
# des MERIDIAN gleich aus. bauen.sh gibt sie jetzt mit (MER_FASSUNG, MER_DATUM); ohne die beiden bleibt alles wie bei Alex.
python3 - "$ROOT/host-app/target/common/rules.mk" <<'EOF2'
import sys
f = sys.argv[1]
s = open(f).read()
for alt, neu in (
    ("""`git log -n 1 --format=%cd --date=format:'%F %R'`""",
     """$(if $(MER_DATUM),$(MER_DATUM),`git log -n 1 --format=%cd --date=format:'%F %R'`)"""),
    ("""`"$$(git rev-parse --show-toplevel)/ci/version.sh" $(VERSION_COMPONENT)`""",
     """$(if $(MER_FASSUNG),$(MER_FASSUNG),`"$$(git rev-parse --show-toplevel)/ci/version.sh" $(VERSION_COMPONENT)`)"""),
):
    if neu not in s:
        assert s.count(alt) == 1, "rules.mk: Stelle nicht genau einmal gefunden: " + alt
        s = s.replace(alt, neu)
open(f, "w").write(s)
EOF2

echo "einbau: MERIDIAN in $ROOT eingebaut"
# test_keywalk geht die Menues aller Kerne der Tabelle ab: mit einem Kern mehr kommen dort Zeilen dazu (20.11.2026:
# 15 in ids.txt, 51 in keywalk.txt, nur MERIDIAN, nichts weg). Die schreibt der Test selbst neu:
echo "einbau: danach einmal  UPDATE_GOLDEN=1 CA_GROUP=cross tests/coreapp/run.sh  (keywalk kennt den neuen Kern noch nicht)"
