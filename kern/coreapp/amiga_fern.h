// Fernsteuerung fuer den Amiga-Kern von TRX64U (Amiga 500 und 1200) auf der Elite II: Tasten, Maus und Bild von aussen.
// Eingebaut von einbau.sh in coreapp/cores/amiga.cc (statt der leeren MemMap und hinter amiga.mount_reset).
//
// Warum: FABULA/Amiga soll auf einem echten AGA-Rechner laufen, den man von aussen bedienen und ansehen kann. Die Gateware hat
// alles schon (AM_RAWKEY, AM_MOUSE_*, drei 32-Bit-Bildpuffer im DDR2, T136); es fehlte nur der Weg von REST und vom DMA-Dienst
// dorthin. Der Kern selbst bleibt unveraendert, der Bitstrom kommt aus dem Release (cor_pack.py replace-app).
//
//   amiga.keys(events)            je Ereignis zwei Hexziffern: Bit 7 losgelassen, Bit 6..0 der Amiga-Rohcode
//   amiga.mouse(dx, dy, buttons)  eine Bewegung (je -127..127) und die Tasten (Bit 0 links, Bit 1 rechts, Bit 2 Mitte)
//   amiga.bild                    der neueste Puffer: Adresse fuer machine.read_mem / e2.py lesen, Groesse, Folge
//   machine.read_mem ab 0x01000000  die drei Bildpuffer (nur der A1200 schreibt dort; 720 x 540, 4 Bytes {x, R, G, B} je Punkt)
//
// Die Amiga-RAMs selbst bleiben unerreichbar (eigenes SDRAM des Kerns), wie es TRX64U sagt.
#ifndef AMIGA_FERN_H
#define AMIGA_FERN_H

#include "ops_glue.h"

#define AF_A_FB      0x01000000u                         // Adresse der Puffer fuer machine.read_mem (jenseits der 24 Bit des Amiga)
#define AF_FB_W      720u
#define AF_FB_H      540u

static const MemRegion amiga_regions[] = {
    { AF_A_FB, 3 * AM_FB32_STRIDE, MK_DDR, AM_FB32_ADDR - 0x01000000u, 0, "frame buffers (A1200)" },
};
static const MemMap amiga_mem = { amiga_regions, 1, false, 0 };

static int af_hex(char ch)
{
    if (ch >= '0' && ch <= '9') return ch - '0';
    if (ch >= 'a' && ch <= 'f') return ch - 'a' + 10;
    if (ch >= 'A' && ch <= 'F') return ch - 'A' + 10;
    return -1;
}

// Die Gateware nimmt acht Ereignisse und gibt sie selbst im Takt der Amiga-Tastatur weiter (Quittung des CIA). Mehr als acht
// warten hier, bis wieder Platz ist - hoechstens zwei Sekunden, dann ist etwas falsch (Kern angehalten, Menue offen).
static int op_af_keys(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    const char *s = a.s(0);
    size_t n = strlen(s);
    if (!n || n % 2) {
        snprintf(o.msg, o.msglen, "events: two hex digits per event (bit 7 release, bits 6..0 raw code)");
        return OPE_ARG;
    }
    for (size_t i = 0; i < n; i++) {
        if (af_hex(s[i]) < 0) {
            snprintf(o.msg, o.msglen, "events: '%c' is not a hex digit", s[i]);
            return OPE_ARG;
        }
    }
    uint32_t t0 = c->io->now_ms();
    for (size_t i = 0; i < n; i += 2) {
        while (!(c->io->rd(AM_RAWKEY) & 1)) {
            if (c->io->now_ms() - t0 > 2000) {
                snprintf(o.msg, o.msglen, "keys: the core took no key for 2 s (%u of %u sent)", (unsigned)(i / 2), (unsigned)(n / 2));
                return OPE_FAILED;
            }
            c->io->delay_ms(5);
        }
        c->io->wr(AM_RAWKEY, (uint8_t)(af_hex(s[i]) << 4 | af_hex(s[i + 1])));
    }
    return OPE_OK;
}
static const ArgSpec af_keys_arg[] = { ARG_STRING("events", 252) };

static int op_af_mouse(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    (void)o;
    c->io->wr(AM_MOUSE_BTN, (uint8_t)(a.i(2) & 7));
    c->io->wr(AM_MOUSE_DX, (uint8_t)(int8_t)a.i(0));
    c->io->wr(AM_MOUSE_DY, (uint8_t)(int8_t)a.i(1));      // sends the pair
    return OPE_OK;
}
static const ArgSpec af_mouse_arg[] = { ARG_INT("dx", -127, 127), ARG_INT("dy", -127, 127), ARG_INT("buttons", 0, 7) };

static const char *st_af_bild(CoreCtx *c)
{
    static char text[200];
    uint8_t l = c->io->rd(AM_FB_LATEST);
    unsigned fr = c->io->rd(AM_FRAMES) | (c->io->rd(AM_FRAMES + 1) << 8);
    snprintf(text, sizeof(text), "gueltig=%d puffer=%d folge=%u bilder=%u adresse=0x%X breite=%u hoehe=%u format=xrgb32",
             l >> 7, l & 3, (unsigned)c->io->rd(AM_FRAME_SEQ), fr, (unsigned)(AF_A_FB + (l & 3) * AM_FB32_STRIDE), AF_FB_W, AF_FB_H);
    return text;
}

// Der Netzdienst (DMA-Dienst auf TCP 64, Ident, Syslog) kommt nur ueber net.fx in Gang (netops.cc -> netsvc_apply), und das bindet
// der Amiga-Kern nicht ein. Einmal aus amiga.poll angestossen: net.fx schreibt nur Werte, die der Kern als Einstellung kennt
// (keine beim Amiga), und startet dann die Dienste. Ohne Netz (Pruefstand auf dem Mac) gibt es net.fx nicht - dann nichts.
static void amiga_fern_dienst(CoreCtx *c)
{
    static bool getan;
    if (getan || !c->started) {
        return;
    }
    getan = true;
    static OpResult r;
    OpIn in = in_int("value", 1);                        // net.fx verlangt den Wert der Einstellung, die es ausloest; er wird nicht benutzt
    ops_call_direct(c, "net.fx", &in, 1, &r);
}

static void amiga_fern_register(OpRegistry &r)
{
    r.add_op("amiga.keys", af_keys_arg, 1, op_af_keys);
    r.add_op("amiga.mouse", af_mouse_arg, 3, op_af_mouse);
    r.add_state("amiga.bild", st_af_bild);
}

#endif
