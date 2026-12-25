// Rechnungen der LED-Leiste (Lauf 26), ohne Hardware: so prueft sie auch der Test auf dem Mac (test_meridian.cc).
#pragma once
#include <stdint.h>

// Gegen das Summen: die LEDs dimmen Farbkanaele per PWM, und das summt; das 5-Bit-Feld dimmt still (LIESMICH, Lauf 25).
// Darum steht der hellste Kanal immer GENAU auf 255 (keine PWM), die anderen behalten ihr Verhaeltnis zu ihm (Farbton
// bleibt), und die Helligkeit geht ganz in das Feld: h = gerundet(Maximum * hell / 255), mindestens 1. Die Lichtmenge
// wird dabei auf 32 Stufen gerundet - bei dunklen Farben merklich (h = 1 statt 0,6), dafuer still. Nur die Nebenkanaele
// einer Mischfarbe dimmen noch per PWM; eine reine Farbe (Rot, Gelb, Weiss ...) gar nicht. Rueckgabe h (0: dunkel).
static inline int leiste_normal(uint8_t rgb[3], int hell)
{
    int m = rgb[0] > rgb[1] ? rgb[0] : rgb[1];
    m = m > rgb[2] ? m : rgb[2];
    if (m == 0 || hell == 0) { rgb[0] = rgb[1] = rgb[2] = 0; return 0; }
    int h = (m * hell * 2 + 255) / 510;
    if (h < 1) h = 1;
    for (int k = 0; k < 3; k++) rgb[k] = (uint8_t)((rgb[k] * 255 * 2 + m) / (2 * m));
    return h;
}

// Die Tastatur des C64 Ultimate (WS2812) hat kein Helligkeitsfeld: dort traegt die Farbe selbst die Helligkeit (seit
// 25.12.2026, vorher leuchtete jede Farbe voll). Rueckgabe fuer das Feld der Gehaeuseleiste, die dieselben Farben
// bekommt: voll, sonst waere sie doppelt gedimmt.
static inline int leiste_tastatur(uint8_t rgb[3], int hell)
{
    for (int k = 0; k < 3; k++) rgb[k] = (uint8_t)((rgb[k] * hell * 2 + 31) / 62);
    return rgb[0] || rgb[1] || rgb[2] ? 31 : 0;
}

// Pegel (16 Bit, Bits 22..7 des Betrags) in Viertel-LEDs, hoechstens halb * 4: -42 dB .. 0 dB (0xFFFF) ueber die
// ganze Seite, wie lang die Leiste auch ist (Gegenpruefung 21.11.2026: fest 3,5 dB je LED fuellte eine lange nie). log2 ganzzahlig: Stelle des hoechsten Bits und die vier Bits darunter.
static inline int pegel_viertel(uint16_t v, int halb)
{
    if (!v) return 0;
    int lb = 15;
    while (!(v & (1u << lb))) lb--;
    int frac = lb >= 4 ? (v >> (lb - 4)) & 15 : (v << (4 - lb)) & 15;
    int db16 = (lb * 16 + frac + 1 - 256) * 602 / 100;  // dB * 16, genau 0 bei 0xFFFF
    int viertel = (db16 + 42 * 16) * 4 * halb / (42 * 16);   // -42 dB .. 0 dB auf halb LEDs (bei 12: 3,5 dB je LED)
    if (viertel < 0) viertel = 0;
    if (viertel > halb * 4) viertel = halb * 4;
    return viertel;
}
