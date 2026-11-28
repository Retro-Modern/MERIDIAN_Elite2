// MERIDIAN auf dem Elite II: die SID-Sockel, soweit es Entscheidungen sind (ohne Register; meridian.cc und der Test).
// Regeln nach Gideons Firmware (vendor/gideon/software/u64/u64_config.cc: U64SidSockets::detect, effectuate_settings) und
// TRX64U (coreapp/src/sid_decide.h, u64cfg.cc write_sid_sockets).
#ifndef MERIDIAN_SID_H
#define MERIDIAN_SID_H

#include <stdint.h>

enum { MER_SID_KEINER = 0, MER_SID_6581 = 1, MER_SID_8580 = 2 };
enum { MER_SID_AUTO = 0, MER_SID_AUS = 1 };                         // die Einstellung je Sockel

// p: je Runde das erste und das zweite Lesen von OSC3 (p[0..15], p[16..31]). Wie sid_osc3_type: Runde 0 zaehlt nicht,
// die Runden 1..15 muessen alle gleich sein. Das zweite Lesen ist bei jedem echten SID 2; das erste 0 (8580) oder 1 (6581).
static inline int mer_sid_typ(const uint8_t *p)
{
    int t = MER_SID_KEINER;
    if (p[17] == 2 && p[1] == 0) {
        t = MER_SID_8580;
    } else if (p[17] == 2 && p[1] == 1) {
        t = MER_SID_6581;
    }
    for (int i = 2; i < 16 && t; i++) {
        if (p[i] != p[1] || p[16 + i] != p[17]) {
            t = MER_SID_KEINER;
        }
    }
    return t;
}

// Drei Durchgaenge zu 16 Runden: ein Typ gilt nur, wenn ALLE drei ihn nennen. 8580 und 6581 unterscheiden sich in der Probe
// um einen einzigen Zyklus (sim/sid/gegenproben.sh, k2: ein Zyklus Versatz, und der 8580 liest sich als 6581) - ein
// Widerspruch oder ein einzelner Aussetzer heisst deshalb "keiner", nicht "der erste Treffer".
static inline int mer_sid_einig(const int *t)
{
    return (t[0] && t[0] == t[1] && t[1] == t[2]) ? t[0] : MER_SID_KEINER;
}

// Das Halbbyte des Sockels am I2C-Baustein 0x40: b0 Spannung (1: die hoehere, fuer den 6581), b1 Regler an, b2 Shunt 1 kOhm,
// b3 Kondensatoren (1: 470 pF, 0: 22 nF). 0 = aus.
//   8580: 2 (Regler an, niedrige Spannung, 22 nF, kein Shunt) - der Wert, den Gideon fuer alles schreibt, was kein
//         bestaetigter 6581 ist
//   6581: 0xF (hoehere Spannung, Shunt, 470 pF) - NUR mit frei = true: jemand hat diesen Sockel in DIESER Sitzung von Hand
//         freigegeben (meridian.sid_12v), nachdem die Erkennung dort einen 6581 fand. Die Freigabe ist keine Einstellung
//         und wird nicht gespeichert; nach jedem Start des Kerns und jedem neuen Einrichten ist sie weg. Sonst bleibt der
//         Sockel aus. Die hoehere Spannung zerstoert einen 8580.
//   nichts erkannt, oder die Einstellung "Off": aus
static inline uint8_t mer_sid_halbbyte(int typ, int modus, bool frei)
{
    if (modus != MER_SID_AUTO) {
        return 0;
    }
    if (typ == MER_SID_8580) {
        return 0x2;
    }
    if (typ == MER_SID_6581 && frei) {
        return 0xF;
    }
    return 0;
}

#endif
