// MERIDIAN 816 auf der Kern-Anwendung von TRX64U (Elite II / C64U). Die Huelle ist kern/trx/meridian_e2.v.
//
// Am MiSTer erledigt der Linux-Teil, was der Kern nicht selbst kann: tools/senden.py legt Programme ins
// Postfach im DDR3, draht.py bedient das Fenster dahinter, das Rahmenwerk liefert Tasten und Bild. Hier liegt
// dasselbe Postfach im DDR2 (mer_zusatz.v), und diese Datei uebernimmt die Rolle des Linux-Teils:
//
//   dma.prg(path, mode)        eine MER-Datei ins Postfach (der DMA-Dienst auf TCP 64 ruft das fuer
//                              DMA, DMARUN, DMAJUMP; mode 0 laedt nur, 1 und 2 lassen den Autostart des Kopfes)
//   meridian.send(path)        dasselbe fuer eine Datei auf SD/USB; was groesser als ein Postfach ist, geht in Stuecken
//   meridian.keys(events)      PS/2-Ereignisse (je vier Hexziffern: Code, Flags) in festem Abstand
//   machine.read_mem           Chip-RAM, ZUSATZ und - jenseits der 24 Bit der CPU - Rahmenpuffer und Postfach
//   machine.write_mem          in den Speicher der CPU als kleine MER ueber BOTE, sonst direkt
//
// Warum write_mem den Umweg ueber BOTE nimmt: Chip-RAM und ZUSATZ stehen hinter Zwischenspeichern
// (mer_chipram.v, mer_zusatz.v), die nur sehen, was durch den Kern geht. Ein Byte, das die Anwendung
// direkt ins DDR2 schreibt, kaeme bei der CPU nicht an, solange die alte Zeile im Zwischenspeicher steht.
// Lesen geht direkt: beide schreiben durch, das DDR2 ist immer aktuell.
//
// Wann ein Stueck abgeholt ist, sagt der Abfragezaehler (MER_POLL): BOTE liest die Folgenummer alle 65536
// Takte (2,7 ms) und waehrend des Kopierens gar nicht (rtl/bote.sv, N_RUHE). Gezaehlt ab VOR dem Schreiben
// der Folgenummer heisst drei Abfragen: die alte (vielleicht schon unterwegs), die neue, die nach dem Kopieren.
#include <stdlib.h>
#include "ctx.h"
#include "memops.h"
#include "boot.h"
#include "meridian_regs.h"
#include "meridian_leiste.h"
#include "ops_glue.h"
#include "cores.h"
#include "romfind.h"
#include "newfile.h"
#include "mousesink.h"
#include "meridian_sid.h"
#include <stdio.h>
#include <string.h>

#define MER_KEY_MS      20             // Abstand der Tasten-Ereignisse; die Simulation (sim/tb.cpp) haelt 30, laesst 15 Pause
#define MER_KEY_PAUSE   500            // Flags b7: eine halbe Sekunde warten ({WARTE} der Simulation)
#define MER_KEY_PLATZ   256            // so viele Ereignisse warten hoechstens (gut 5 s Tippen)
#define MER_WACH_MS     100            // so lange darf BOTE zwischen zwei Abfragen brauchen (2,7 ms, mit viel Luft)
#define MER_BLOCK       4096

struct Laufwerk {
    CoreFile *f;                       // null: leer (ein Auftrag liest dann Nullen, Schreiben geht ins Leere)
    uint64_t size;
    bool ro;
    char name[56];
};

struct MerState {
    uint8_t key_flip;                  // der Umschalter in MER_KEY_FLAGS b2
    uint16_t kq[MER_KEY_PLATZ];        // wartende Tasten-Ereignisse (Code << 8 | Flags), der Dienst gibt sie aus
    uint16_t kq_w, kq_r, kq_n;
    uint32_t kq_ab;                    // fruehestens dann das naechste (ms)
    bool uhr_gestellt;                 // die Uhr der Anwendung ist einmal an den Rechner gegangen
    uint8_t sid_modus[2];              // die Einstellung je Sockel (MER_SID_AUTO ...)
    uint8_t sid_typ[2];                // was die Erkennung fand
    uint8_t sid_roh[2][2];             // Runde 1 der letzten Erkennung: erstes und zweites Lesen
    uint8_t sid_strom;                 // was am I2C-Baustein steht (0: nie geschrieben oder aus)
    bool sid_neu;                      // einrichten, sobald der Dienst laeuft (eine Einstellung kam)
    bool sid_war;                      // einmal eingerichtet
    bool sid_unsicher;                 // der Baustein antwortete nicht: was anliegt, ist unbekannt
    bool sid_frei[2];                  // die hoehere Spannung ist fuer das naechste Einrichten von Hand freigegeben
    uint32_t sid_wieder;               // naechster Versuch, einen unsicheren Baustein auszuschalten (ms)
    uint32_t sid_frist;                // ohne Einstellung: dann mit den Vorgaben (ms)
    uint32_t stuecke, fehler;          // gelegte und abgeholte Stuecke, gescheiterte Sendungen
    char letzte[56];                   // die zuletzt geschickte Datei
    char modul[56];                    // das steckende Modul ("" keins)
    Laufwerk lw[MER_LAUFWERKE];
    uint32_t auftraege, lw_fehler;     // bediente Auftraege von TRUHE, gescheiterte Lese-/Schreibzugriffe
    char text[160];                    // Puffer fuer die Zustaende
    // LED-Leiste (Lauf 26): was sie zeigen soll, egal wer es zuletzt gesetzt hat (REST oder die Seite $CE80 des Rechners)
    uint8_t led[128][3];               // R G B
    uint8_t led_len, led_ctl, led_hell; // wie 0x900-0x902 von bling_io (Laenge 0 = 128)
    uint8_t led_modus;                 // Einstellung "LED strip": 0 Programme, 1 Pegel, 2 aus
    uint32_t led_bis;                  // bis dahin die Pins treiben (ms, 0: still)
    uint32_t pegel_naechst;            // dann den Pegel wieder lesen (ms)
    uint8_t vu_an[2];                  // so viele LEDs zeigt der Pegel je Seite gerade (mit Hysterese)
    uint8_t aus_led[128][3], aus_len, aus_ctl, aus_hell;   // was zuletzt an bling_io ging (nur bei Aenderung senden)
    bool aus_gueltig;
    uint32_t aus_zahl;                 // so oft wirklich gesendet (fuer den Test)
    int16_t vu[2];                     // angezeigte Pegel in Viertel-LEDs (faellt langsam)
};

static MerState *mer_state(CoreCtx *c)
{
    if (!c->state) {
        c->state = new MerState();
        memset(c->state, 0, sizeof(MerState));
        MerState *n = (MerState *)c->state;
        n->led_len = 24;                           // wie Gideons Firmware es auf dem Pruefgeraet speichert, wie $CE84 nach dem Einschalten
        n->led_hell = 31;
    }
    return (MerState *)c->state;
}

static uint32_t reg32(CoreCtx *c, uint32_t r)
{
    return c->io->rd(r) | (c->io->rd(r + 1) << 8) | (c->io->rd(r + 2) << 16) | ((uint32_t)c->io->rd(r + 3) << 24);
}

// ---- Steuerung ---------------------------------------------------------------------------------------------------------------
static void sid_loeschen(CoreCtx *c, uint8_t maske);
static void leiste_dunkel(CoreCtx *c);
static void leiste_dienst(CoreCtx *c);

static int mer_init(CoreCtx *c, char *, int)
{
    c->io->mode_reset(true);
    sid_loeschen(c, c->io->rd(MER_SID_EN) & 3);     // ein Reset des Rechners erreicht die SID-Chips nicht: sonst bliebe ein Ton stehen
    leiste_dunkel(c);                               // ebenso wenig die Gehaeuseleiste: ein altes Bild loeschen
    return 0;
}

static int mer_release(CoreCtx *c, char *, int)
{
    c->io->mode_reset(false);
    return 0;
}

// ---- Postfach ----------------------------------------------------------------------------------------------------------------
// Der Zaehler laeuft in cpu_clk weiter, waehrend die beiden Bytes gelesen werden: so lange lesen, bis das
// kleine Byte vor und nach dem grossen dasselbe ist.
static uint16_t abfragen(CoreCtx *c)
{
    for (int i = 0; i < 4; i++) {
        uint8_t lo = c->io->rd(MER_POLL_LO), hi = c->io->rd(MER_POLL_HI);
        if (c->io->rd(MER_POLL_LO) == lo) {
            return (uint16_t)(lo | (hi << 8));
        }
    }
    return (uint16_t)(c->io->rd(MER_POLL_LO) | (c->io->rd(MER_POLL_HI) << 8));
}

// BOTE fragt? Nach einem Reset nimmt er die erste Folgenummer, die er liest, nur zur Kenntnis (folge_bekannt) -
// erst eine danach geschriebene gilt. Darum vor jedem Stueck eine Abfrage abwarten.
static bool bote_wach(CoreCtx *c)
{
    uint16_t a = abfragen(c);
    uint32_t t0 = c->io->now_ms();
    while (c->io->now_ms() - t0 < MER_WACH_MS) {
        c->io->delay_ms(1);
        if (abfragen(c) != a) {
            return true;
        }
    }
    return false;
}

// Woher die Daten eines Stuecks kommen: eine offene Datei (ab off) oder ein Puffer.
struct Quelle {
    CoreFile *f;
    uint32_t off;
    const uint8_t *p;
};

static bool quelle_lesen(const Quelle &q, uint32_t pos, uint8_t *buf, uint32_t n)
{
    if (q.f) {
        return q.f->read(q.off + pos, buf, n);
    }
    memcpy(buf, q.p + pos, n);
    return true;
}

static void kopf_bauen(uint8_t k[16], uint32_t lade, uint32_t start, uint8_t flags, uint32_t len)
{
    k[0] = 'M'; k[1] = 'E'; k[2] = 'R'; k[3] = 0x01;
    k[4] = (uint8_t)lade; k[5] = (uint8_t)(lade >> 8); k[6] = (uint8_t)(lade >> 16);
    k[7] = flags;
    k[8] = (uint8_t)start; k[9] = (uint8_t)(start >> 8); k[10] = (uint8_t)(start >> 16);
    k[11] = 0;
    k[12] = (uint8_t)len; k[13] = (uint8_t)(len >> 8); k[14] = (uint8_t)(len >> 16); k[15] = (uint8_t)(len >> 24);
}

// Ein Stueck: Daten, Kopf, Ruecklesen, zuletzt die Folgenummer - wie senden.py. Dann warten, bis BOTE es hat.
static int stueck_legen(CoreCtx *c, const Quelle &q, uint32_t pos, uint32_t n, const uint8_t kopf[16], char *msg, int msglen)
{
    static uint8_t blk[MER_BLOCK], back[MER_BLOCK];
    if (!bote_wach(c)) {
        snprintf(msg, msglen, "BOTE fragt das Postfach nicht ab - laeuft der MERIDIAN (nicht im Reset, nicht angehalten)?");
        return 1;
    }
    for (uint32_t a = 0; a < n; a += MER_BLOCK) {
        uint32_t k = n - a < MER_BLOCK ? n - a : MER_BLOCK;
        if (!quelle_lesen(q, pos + a, blk, k)) {
            snprintf(msg, msglen, "die Datei laesst sich nicht lesen (Datentraeger weg?)");
            return 1;
        }
        c->io->ddr_write(MER_W_POST + MER_POST_DATEN + a, blk, k);
        c->io->ddr_read(MER_W_POST + MER_POST_DATEN + a, back, k);
        if (memcmp(blk, back, k) != 0) {
            snprintf(msg, msglen, "das Postfach im DDR2 haelt die Daten nicht (bei Byte %u)", (unsigned)a);
            return 1;
        }
    }
    c->io->ddr_write(MER_W_POST + MER_POST_KOPF, kopf, 16);
    c->io->ddr_read(MER_W_POST + MER_POST_KOPF, back, 16);
    if (memcmp(kopf, back, 16) != 0) {
        snprintf(msg, msglen, "das Postfach im DDR2 haelt den Kopf nicht");
        return 1;
    }
    uint8_t f[4];
    c->io->ddr_read(MER_W_POST, f, 4);
    uint32_t folge = (uint32_t)(f[0] | (f[1] << 8) | (f[2] << 16) | ((uint32_t)f[3] << 24)) + 1;
    if (!folge) {
        folge = 1;                                          // 0 heisst bei BOTE "nichts da"
    }
    f[0] = (uint8_t)folge; f[1] = (uint8_t)(folge >> 8); f[2] = (uint8_t)(folge >> 16); f[3] = (uint8_t)(folge >> 24);
    uint16_t a0 = abfragen(c);
    c->io->ddr_write(MER_W_POST, f, 4);
    // BOTE kopiert ein Byte je freiem Buszyklus, am MiSTer gut 2 MB/s; hier mit Zwischenspeichern. 1 MB/s als Untergrenze.
    uint32_t t0 = c->io->now_ms(), frist = 300 + n / 1000;
    while ((uint16_t)(abfragen(c) - a0) < 3) {
        if (c->io->now_ms() - t0 > frist) {
            snprintf(msg, msglen, "BOTE hat das Stueck (%u Bytes) nach %u ms nicht abgeholt", (unsigned)n, (unsigned)frist);
            return 1;
        }
        c->io->delay_ms(1);
    }
    mer_state(c)->stuecke++;
    return 0;
}

// Eine Sendung in Stuecken, die ins Postfach passen; nur das letzte traegt die Flags (den Autostart).
static int post_senden(CoreCtx *c, const Quelle &q, uint32_t lade, uint32_t start, uint8_t flags, uint32_t len, char *msg, int msglen)
{
    if (!len) {
        snprintf(msg, msglen, "eine MER ohne Daten nimmt BOTE nicht (er startet dann auch nichts)");
        return 1;
    }
    if (lade > 0xFFFFFF || lade + len > 0xFF0000) {
        snprintf(msg, msglen, "$%06X + %u Bytes reicht in Bank $FF (ROM) - die beschreibt BOTE nicht", (unsigned)lade, (unsigned)len);
        return 1;
    }
    for (uint32_t a = 0; a < len; a += MER_POST_STUECK) {
        uint32_t n = len - a < MER_POST_STUECK ? len - a : MER_POST_STUECK;
        uint8_t kopf[16];
        kopf_bauen(kopf, lade + a, start, a + n >= len ? flags : 0, n);
        if (stueck_legen(c, q, a, n, kopf, msg, msglen)) {
            mer_state(c)->fehler++;
            return 1;
        }
    }
    return 0;
}

// Eine MER-Datei von SD/USB. mode 0: nur laden (der Autostart des Kopfes faellt weg).
static int datei_senden(CoreCtx *c, const char *path, int mode, char *msg, int msglen)
{
    CoreFile *f = c->fs->open(path, false);
    if (!f) {
        snprintf(msg, msglen, "kann %s nicht oeffnen", path);
        return 1;
    }
    uint8_t k[16];
    uint64_t size = f->size();
    if (size < 16 || !f->read(0, k, 16) || memcmp(k, "MER\x01", 4) != 0) {
        c->fs->close(f);
        snprintf(msg, msglen, "%s ist keine MER-Datei (Kopf \"MER\" 01 fehlt)", path);
        return 1;
    }
    uint32_t lade = k[4] | (k[5] << 8) | (k[6] << 16), start = k[8] | (k[9] << 8) | (k[10] << 16);
    uint32_t len = k[12] | (k[13] << 8) | (k[14] << 16) | ((uint32_t)k[15] << 24);
    if ((uint64_t)len + 16 != size) {
        c->fs->close(f);
        snprintf(msg, msglen, "%s: der MER-Kopf nennt %u Bytes, die Datei hat %u", path, (unsigned)len, (unsigned)(size - 16));
        return 1;
    }
    uint8_t flags = mode == 0 ? (uint8_t)(k[7] & ~1) : k[7];
    Quelle q = { f, 16, 0 };
    int rc = post_senden(c, q, lade, start, flags, len, msg, msglen);
    c->fs->close(f);
    if (!rc) {
        const char *slash = strrchr(path, '/');
        snprintf(mer_state(c)->letzte, sizeof(mer_state(c)->letzte), "%s", slash ? slash + 1 : path);
        printf("[meridian] %s: %u Bytes ab $%06X%s\n", path, (unsigned)len, (unsigned)lade, flags & 1 ? ", gestartet" : "");
    }
    return rc;
}

static int op_dma_prg(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    return datei_senden(c, a.s(0), a.i(1), o.msg, o.msglen) ? OPE_FAILED : OPE_OK;
}
static int op_send(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    return datei_senden(c, a.s(0), 1, o.msg, o.msglen) ? OPE_FAILED : OPE_OK;
}
// ---- Laden wie aus dem Menue des MiSTer ------------------------------------------------------------------------------------
// Waehrend das Menue offen ist, haelt der Host den Kern an, und mer_zusatz laesst BOTE und DRAHT nicht ans DDR2 (meridian_e2.v):
// das Postfach bleibt liegen. Der ioctl-Weg geht dagegen durch BOTEs Menue-Teil in den ZUSATZ wie jeder Zugriff des Rechners -
// so laedt der MiSTer aus seinem OSD, und so geht es hier aus dem Menue. Je Wort: zwei Bytes in LD_DATA, dann warten, bis die
// Quittung (STATUS b3) den eigenen Umschalter erreicht hat: mer_ioctl.v gibt das Wort erst weiter, wenn der Kern frei ist, und
// quittiert erst, wenn er es wieder ist. ioctl_wait (b2) selbst taugt nicht dazu - es kommt ueber einen eigenen Weg herueber und
// kann "frei" zeigen, waehrend BOTE noch wartet (Gegenpruefung 20.11.2026; sim/regs zeigt ohne beide Sicherungen verlorene Bytes).
#define MER_LD_FRIST_MS 200            // so lange darf ein Wort brauchen (BOTE wartet auf den ZUSATZ: unter einer Mikrosekunde)

static int ioctl_laden(CoreCtx *c, CoreFile *f, uint32_t len, uint8_t index, int flag_off, uint8_t flag_val, char *msg, int msglen)
{
    static uint8_t blk[MER_BLOCK + 1];
    // Erst aus: mer_ioctl.v laesst dann ein Wort fallen, das ein abgebrochenes Laden zurueckgelassen hat, und die Quittung holt
    // den Umschalter ein. Eine Millisekunde reicht fuer die Stufen hin und zurueck vielfach.
    c->io->wr(MER_LD_CTRL, 0x00);
    c->io->delay_ms(1);
    c->io->wr(MER_MISC_INDEX, index);
    uint8_t echo = c->io->rd(MER_STATUS) & MER_ST_LDQUITT;
    c->io->wr(MER_LD_CTRL, 0x03);
    int rc = 0;
    for (uint32_t a = 0; a < len && !rc; a += MER_BLOCK) {
        uint32_t k = len - a < MER_BLOCK ? len - a : MER_BLOCK;
        if (!f->read(a, blk, k)) {
            snprintf(msg, msglen, "die Datei laesst sich nicht lesen (Datentraeger weg?)");
            rc = 1;
            break;
        }
        blk[k] = 0;                                         // ungerade Laenge: das grosse Byte des letzten Worts
        if (flag_off >= 0 && (uint32_t)flag_off >= a && (uint32_t)flag_off < a + k) {
            blk[flag_off - a] = flag_val;
        }
        for (uint32_t i = 0; i < k; i += 2) {
            c->io->wr(MER_LD_DATA, blk[i]);
            c->io->wr(MER_LD_DATA + 1, blk[i + 1]);
            echo ^= MER_ST_LDQUITT;
            uint8_t st = c->io->rd(MER_STATUS);
            uint32_t t0 = 0;
            for (int n = 0; (st & MER_ST_LDQUITT) != echo; n++) {
                if (n == 64) {
                    t0 = c->io->now_ms();
                } else if (n > 64) {
                    if (c->io->now_ms() - t0 > MER_LD_FRIST_MS) {
                        snprintf(msg, msglen, "BOTE nimmt das Wort bei Byte %u nicht an (STATUS 0x%02X)", (unsigned)(a + i), st);
                        rc = 1;
                        break;
                    }
                    c->io->delay_us(10);
                }
                st = c->io->rd(MER_STATUS);
            }
            if (rc) {
                break;
            }
        }
    }
    c->io->wr(MER_LD_CTRL, 0x00);
    return rc;
}

static void name_merken(char *dst, size_t n, const char *path)
{
    const char *slash = strrchr(path, '/');
    snprintf(dst, n, "%s", slash ? slash + 1 : path);
}

// "Run MER" aus dem Menue: wie das F1 des MiSTer. Den Kopf liest BOTE selbst (Ladeadresse, Start, Autostart).
static int op_lade(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    const char *path = a.s(0);
    CoreFile *f = c->fs->open(path, false);
    if (!f) {
        snprintf(o.msg, o.msglen, "kann %s nicht oeffnen", path);
        return OPE_FAILED;
    }
    uint8_t k[16];
    uint64_t size = f->size();
    if (size < 17 || size > 0x1000010u || !f->read(0, k, 16) || memcmp(k, "MER\x01", 4) != 0) {
        c->fs->close(f);
        snprintf(o.msg, o.msglen, "%s ist keine MER-Datei (Kopf \"MER\" 01 fehlt)", path);
        return OPE_FAILED;
    }
    int rc = ioctl_laden(c, f, (uint32_t)size, 1, -1, 0, o.msg, o.msglen);
    c->fs->close(f);
    if (!rc) {
        name_merken(mer_state(c)->letzte, sizeof(mer_state(c)->letzte), path);
    }
    return rc ? OPE_FAILED : OPE_OK;
}

// ---- Laufwerke ---------------------------------------------------------------------------------------------------------------
// TRUHE fragt Bloecke zu 512 Byte an (bis 16 je Auftrag); die Anwendung beantwortet sie aus der Datei, wie hps_io am MiSTer.
// Laufwerk 0 ist der Spielstand des steckenden Moduls (FSC2 "S"), 1 und 2 sind die Laufwerke des Menues (S1, S2).
static void misc_bit(CoreCtx *c, uint8_t bit, bool an)
{
    uint8_t v = c->io->rd(MER_MISC_MODUL);
    c->io->wr(MER_MISC_MODUL, an ? (uint8_t)(v | bit) : (uint8_t)(v & ~bit));
}

// Groesse und Schutz muessen stehen, bis TRUHE den Puls hatte: darum auf das Echo warten (ein paar clk24-Takte), bevor
// das naechste Laufwerk die Register neu beschreibt.
static void lw_ansagen(CoreCtx *c, int u, uint32_t size, bool ro)
{
    for (int i = 0; i < 4; i++) {
        c->io->wr(MER_IMG_SIZE + i, (uint8_t)(size >> (8 * i)));
    }
    misc_bit(c, MER_MOD_RO, ro);
    uint8_t echo = (uint8_t)((c->io->rd(MER_STATUS) & MER_ST_IMGECHO) ^ MER_ST_IMGECHO);
    c->io->wr(MER_IMG, (uint8_t)(1 << u));          // jeder Zugriff schaltet um: ein Puls in clk24 (mer_ioctl.v)
    uint32_t t0 = c->io->now_ms();
    while ((c->io->rd(MER_STATUS) & MER_ST_IMGECHO) != echo && c->io->now_ms() - t0 < 50) {
        c->io->delay_us(10);
    }
}

static void lw_schliessen(CoreCtx *c, int u)
{
    Laufwerk &l = mer_state(c)->lw[u];
    if (l.f) {
        l.f->sync();
        c->fs->close(l.f);
    }
    memset(&l, 0, sizeof(l));
}

static int lw_einlegen(CoreCtx *c, int u, const char *path, char *msg, int msglen)
{
    lw_schliessen(c, u);
    CoreFile *f = c->fs->open(path, true);
    if (!f) {
        snprintf(msg, msglen, "kann %s nicht oeffnen", path);
        return 1;
    }
    uint64_t size = f->size();
    if (size > 0xFFFFFE00u || (u && size < 512)) {
        c->fs->close(f);
        snprintf(msg, msglen, "%s: %s", path, u && size < 512 ? "kleiner als ein Block" : "groesser als 4 GB");
        return 1;
    }
    Laufwerk &l = mer_state(c)->lw[u];
    l.f = f;
    l.size = size;
    l.ro = !f->writable();
    name_merken(l.name, sizeof(l.name), path);
    lw_ansagen(c, u, (uint32_t)size, l.ro);
    return 0;
}

static int op_lw_einlegen(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    return lw_einlegen(c, (int)a.i(1), a.s(0), o.msg, o.msglen) ? OPE_FAILED : OPE_OK;
}

static int op_lw_raus(CoreCtx *c, const OpArgs &a, OpOut &)
{
    int u = (int)a.i(0);
    lw_schliessen(c, u);
    lw_ansagen(c, u, 0, false);                     // Groesse 0: TRUHE nimmt es als leer (Laufwerk 0 bleibt fuer sie eingelegt)
    return OPE_OK;
}

// Die DRAHT-Bruecke (meridian_draht.cc) gibt es nur im Bau fuer die Platine und ersetzt dort diese leere Fassung. Eine
// schwache Definition statt eines schwachen Verweises: der Linker des Mac (Tests) laesst keinen offenen Verweis durch.
__attribute__((weak)) void meridian_draht_start(CoreCtx *) {}

static void tasten_dienst(CoreCtx *c);
static bool uhr_stellen(CoreCtx *c);
static void sid_dienst(CoreCtx *c);
static void rad_dienst(CoreCtx *c);

// Ein Auftrag je Aufruf; o.more ruft gleich wieder (ein Spielstand oder ein Verzeichnis sind viele Auftraege hintereinander).
static int op_dienst(CoreCtx *c, const OpArgs &, OpOut &o)
{
    static uint8_t buf[16384];
    meridian_draht_start(c);                        // einmal, beim ersten Aufruf: dann laeuft das Netz
    MerState *zs = mer_state(c);
    if (!zs->uhr_gestellt && uhr_stellen(c)) {      // einmal, sobald die Anwendung eine Zeit hat (SNTP kommt erst nach dem Start);
        zs->uhr_gestellt = true;                    // danach zaehlt pforte selbst, und ein Programm darf die Uhr verstellen
    }
    rad_dienst(c);                                  // das Mausrad: eine Raste je Runde
    if (!c->frozen) {
        mouse_sink_pace(c);                         // die USB-Maus (und meridian.maus): hoechstens ein Paar je 2 ms
        tasten_dienst(c);                           // meridian.keys: ein Ereignis je 20 ms
        sid_dienst(c);                              // die SID-Sockel: einmal nach dem Start und nach jeder Einstellung
    }
    leiste_dienst(c);                               // die LED-Leiste: Seite $CE80 oder Pegel, und die Pins wieder still
    uint8_t req = c->io->rd(MER_SD_REQ) & 0x3F;
    if (!req) {
        return OPE_OK;
    }
    MerState *st = mer_state(c);
    int u = (req & 0x09) ? 0 : (req & 0x12) ? 1 : 2;
    bool lesen = (req & (1 << u)) != 0;
    uint32_t lba = reg32(c, MER_SD_LBA);
    uint32_t n = ((uint32_t)(c->io->rd(MER_SD_BLKCNT) & 0x3F) + 1) * 512;
    if (n > sizeof(buf)) {
        n = sizeof(buf);                            // SD_ADDR hat 14 Bit; TRUHE fragt hoechstens 16 Bloecke an
    }
    Laufwerk &l = st->lw[u];
    uint64_t off = (uint64_t)lba * 512;
    c->io->wr(MER_SD_ACK, (uint8_t)(1 << u));
    c->io->wr(MER_SD_ADDR, 0);
    c->io->wr(MER_SD_ADDR + 1, 0);
    if (lesen) {
        memset(buf, 0, n);
        if (l.f && off < l.size) {
            uint32_t k = l.size - off < n ? (uint32_t)(l.size - off) : n;
            if (!l.f->read(off, buf, k)) {
                st->lw_fehler++;
            }
        }
        for (uint32_t i = 0; i < n; i++) {
            c->io->wr(MER_SD_DATA, buf[i]);
        }
    } else {
        for (uint32_t i = 0; i < n; i++) {
            buf[i] = c->io->rd(MER_SD_DIN);
        }
        if (l.f && !l.ro) {
            // Hinter dem Ende erst Nullen bis zum Block: am MiSTer ist die Luecke einer Linux-Datei null, FatFs liesse sie unbestimmt
            static const uint8_t null[512] = { 0 };
            bool gut = true;
            for (uint64_t p = l.size; gut && p < off; p += 512) {
                uint32_t k = off - p < 512 ? (uint32_t)(off - p) : 512;
                gut = l.f->write(p, null, k);
            }
            if (gut && l.f->write(off, buf, n) && l.f->sync()) {   // sofort fest, wie der MiSTer (O_SYNC): ein Spielstand soll den Ausschalter ueberstehen
                if (off + n > l.size) {
                    l.size = off + n;
                }
            } else {
                st->lw_fehler++;
            }
        }
    }
    c->io->wr(MER_SD_ACK, 0);
    st->auftraege++;
    o.more = true;
    return OPE_OK;
}

// ---- Module ------------------------------------------------------------------------------------------------------------------
// Wie FSC2 am MiSTer: BOTE legt das Abbild ohne Kopf ab $40:0000 (bis 4 MB), sperrt $40-$7F gegen Schreiben und startet neu.
// Der Spielstand ist Laufwerk 0: <Ordner des .cor>/<Name des .cor>/saves/<Modul>.sav wie beim SNES (T148), ohne .cor /sd/saves/meridian.
static bool sav_pfad(CoreCtx *c, const char *modul, char *out, int outlen)
{
    char ordner[200];
    const char *p = c->cor_path;
    size_t n = strlen(p);
    if (n > 4 && !strcasecmp(p + n - 4, ".cor") && p[0] == '/' && n < sizeof(ordner) - 8) {
        nf_copy(ordner, sizeof(ordner), p, n - 4);   // /USB2/cores/meridian
        c->fs->mkdir(ordner);
        strcat(ordner, "/saves");
    } else {
        snprintf(ordner, sizeof(ordner), "%s/saves", rom_roots[5]);
        c->fs->mkdir(ordner);
        strcat(ordner, "/meridian");
    }
    c->fs->mkdir(ordner);
    char base[64];
    snprintf(base, sizeof(base), "%s", modul);
    char *dot = strrchr(base, '.');
    if (dot) {
        *dot = 0;
    }
    return snprintf(out, outlen, "%s/%s.sav", ordner, base) < outlen;
}

static int op_modul_raus(CoreCtx *c, const OpArgs &, OpOut &);

static int op_modul(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    const char *path = a.s(0);
    CoreFile *f = c->fs->open(path, false);
    if (!f) {
        snprintf(o.msg, o.msglen, "kann %s nicht oeffnen", path);
        return OPE_FAILED;
    }
    uint64_t size = f->size();
    if (!size || size > 0x400000u) {
        c->fs->close(f);
        snprintf(o.msg, o.msglen, "%s: ein Modul hat 1 Byte bis 4 MB", path);
        return OPE_FAILED;
    }
    // Spielstand zuerst: das Modul startet, sobald BOTE fertig ist, und sein erster Blick kann Laufwerk 0 gelten
    MerState *st = mer_state(c);
    char sav[240];
    const char *slash = strrchr(path, '/');
    if (sav_pfad(c, slash ? slash + 1 : path, sav, sizeof(sav))) {
        uint64_t sz;
        bool dir;
        if (!c->fs->stat(sav, &sz, &dir)) {
            c->fs->save(sav, "", 0);                // wie der MiSTer: ein neues Modul bekommt einen leeren Spielstand
        }
        char m[120];
        if (lw_einlegen(c, 0, sav, m, sizeof(m))) {
            printf("[meridian] Spielstand: %s\n", m);
        }
    }
    int rc = ioctl_laden(c, f, (uint32_t)size, 2, -1, 0, o.msg, o.msglen);
    c->fs->close(f);
    if (rc) {
        // BOTE kennt keinen Abbruch: das Ende des Ladens heisst fuer ihn "Modul steckt", und er startet neu - mit einem halben
        // Abbild. Darum gleich wieder auswerfen (eine MER mit Autostart liesse sich so nicht zuruecknehmen; siehe LIESMICH).
        OpOut x = OpOut();
        op_modul_raus(c, OpArgs(), x);
        return OPE_FAILED;
    }
    name_merken(st->modul, sizeof(st->modul), path);
    printf("[meridian] Modul %s: %u Bytes, Spielstand %s\n", path, (unsigned)size, st->lw[0].f ? sav : "-");
    return OPE_OK;
}

// Auswerfen wie T[7]: die Flanke von modul_raus; BOTE hebt den Schutz auf und startet neu (nur wenn eins steckt).
// Eine Millisekunde halten: das Bit geht ueber zwei Stufen nach clk24 und muss dort eine Flanke ergeben.
static int op_modul_raus(CoreCtx *c, const OpArgs &, OpOut &)
{
    misc_bit(c, MER_MOD_RAUS, true);
    c->io->delay_ms(1);
    misc_bit(c, MER_MOD_RAUS, false);
    lw_schliessen(c, 0);
    mer_state(c)->modul[0] = 0;
    return OPE_OK;
}

static int op_modulstart(CoreCtx *c, const OpArgs &a, OpOut &)
{
    misc_bit(c, MER_MOD_AUS, a.i(0) != 0);
    return OPE_OK;
}
// PAL oder NTSC: nur das Raster von PINSEL (312 oder 262 Zeilen). Der 65C816, SCHUB und der Ton laufen gleich schnell;
// ein Programm, das am Bildwechsel zaehlt, laeuft mit NTSC um ein Fuenftel schneller - wie am MiSTer (dort O[2]).
static int op_norm(CoreCtx *c, const OpArgs &a, OpOut &)
{
    misc_bit(c, MER_MOD_NTSC, a.i(0) != 0);
    return OPE_OK;
}
static const ArgSpec dma_args[] = { ARG_PATH("path"), ARG_INT("mode", 0, 2) };
static const ArgSpec path_arg[] = { ARG_PATH("path") };

// ---- Tasten -----------------------------------------------------------------------------------------------------------------
// Je Ereignis vier Hexziffern: der PS/2-Code und die Flags (b0 E0, b1 gedrueckt, b7 eine halbe Sekunde warten).
// Den Text in Ereignisse zu wandeln (deutsche Belegung, Umschalt) ist Sache des Aufrufers: werkzeug/e2.py.
static int hexv(char ch)
{
    return ch >= '0' && ch <= '9' ? ch - '0' : ch >= 'a' && ch <= 'f' ? ch - 'a' + 10 : ch >= 'A' && ch <= 'F' ? ch - 'A' + 10 : -1;
}

// Die Maus vom Netz aus (Pruefen ohne USB-Maus, Fernbedienung): dieselbe Bibliothek wie die USB-Maus, also auch dieselbe Bremse.
static int op_maus(CoreCtx *, const OpArgs &a, OpOut &)
{
    mouse_sink_motion((int)a.i(0), (int)a.i(1), (uint8_t)a.i(2));
    return OPE_OK;
}

// Das Mausrad (13.12.2026, ging vorher in keinem Programm). mousesink kennt kein Rad und der Haken des USB-Treibers auch
// nicht; einbau.sh laesst usb_hid.cc die Rasten hierher melden (schwach gebunden, die Host-App hat die Funktion nicht).
// Gezaehlt wird je Schreiber fuer sich (USB-Task, REST), gelesen nur im Dienst: so braucht es keine Sperre.
static volatile uint32_t rad_usb, rad_netz;         // Summe der Rasten, +1 nach vorn
static uint32_t rad_weg;                            // davon schon beim Rechner (oder verfallen)

extern "C" void meridian_mausrad(int rasten)
{
    rad_usb = rad_usb + (uint32_t)rasten;
}

static int op_mausrad(CoreCtx *, const OpArgs &a, OpOut &)
{
    rad_netz = rad_netz + (uint32_t)a.i(0);
    return OPE_OK;
}

// Eine Raste je Runde (alle 10 ms): ein Paket traegt nur eine. Im offenen Menue gedrehte verfallen, und mehr als 16 laufen
// nicht nach - sonst rollte es nach einem schnellen Dreh noch weiter.
static void rad_dienst(CoreCtx *c)
{
    int32_t n = (int32_t)(rad_usb + rad_netz - rad_weg);
    if (c->frozen) {
        rad_weg += (uint32_t)n;
        return;
    }
    if (n > 16) { rad_weg += (uint32_t)(n - 16); n = 16; }
    if (n < -16) { rad_weg += (uint32_t)(n + 16); n = -16; }
    if (n) {
        int s = n > 0 ? 1 : -1;
        c->io->wr(MER_MAUS_RAD, (uint8_t)(int8_t)s);
        rad_weg += (uint32_t)s;
    }
}

// Ein wartendes Tasten-Ereignis ausgeben, wenn es an der Zeit ist (aus dem Dienst, alle 10 ms).
static void tasten_dienst(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint32_t jetzt = c->io->now_ms();
    if (!st->kq_n || (int32_t)(jetzt - st->kq_ab) < 0) {
        return;
    }
    uint16_t e = st->kq[st->kq_r];
    st->kq_r = (uint16_t)((st->kq_r + 1) % MER_KEY_PLATZ);
    st->kq_n--;
    if (e & 0x80) {
        st->kq_ab = jetzt + MER_KEY_PAUSE;
        return;
    }
    st->key_flip ^= 1;
    c->io->wr(MER_KEY_CODE, (uint8_t)(e >> 8));
    c->io->wr(MER_KEY_FLAGS, (uint8_t)(st->key_flip << 2 | (e & 3)));
    st->kq_ab = jetzt + MER_KEY_MS;
}

// Die Uhr des Hosts: t = Sekunde, Minute, Stunde, Tag, Monat, Jahr (vierstellig), Wochentag (0 = Sonntag). Auf der Platine
// liefert sie meridian_draht.cc (dort gibt es den Treiber); in den Tests und ohne gueltige Uhr: false.
__attribute__((weak)) bool meridian_uhr_lesen(int *) { return false; }

static uint8_t bcd(int v) { return (uint8_t)((v / 10 % 10) << 4 | (v % 10)); }

// pforte nimmt die Uhr wie am MiSTer vom Rahmenwerk: sieben BCD-Bytes, das letzte (Wochentag) stellt sie (mer_regs.v).
static bool uhr_stellen(CoreCtx *c)
{
    int t[7];
    if (!meridian_uhr_lesen(t)) {
        return false;
    }
    for (int i = 0; i < 6; i++) {
        c->io->wr(MER_UHR + i, bcd(i == 5 ? t[5] % 100 : t[i]));
    }
    c->io->wr(MER_UHR + 6, (uint8_t)(t[6] % 7));
    return true;
}

// ---- SID-Sockel (kern/trx/mer_sid.v, LIESMICH "SID-Sockel") ---------------------------------------------------------------
// Der I2C-Baustein 0x40 der Platine: Sockel 1 im unteren, Sockel 2 im oberen Halbbyte (meridian_sid.h). Auf der Platine
// schreibt ihn meridian_draht.cc; in den Tests und ohne Treiber: false.
__attribute__((weak)) bool meridian_sid_strom(uint8_t) { return false; }

static void sid_auftrag(CoreCtx *c, int art, int sockel, int reg, uint8_t dat)
{
    c->io->wr(MER_SID_CMD, dat);
    c->io->wr(MER_SID_CMD + 1, (uint8_t)(art << 6 | sockel << 5 | (reg & 31)));
    c->io->delay_us(50);                // die Bruecke nimmt einen Auftrag der Anwendung zur Zeit; ein Zyklus dauert 1 us
}

// Alle Register der Sockel in `maske` auf 0: Ton aus, Testbit und Wellenformen weg - ein fester Stand vor und nach der Probe.
static void sid_loeschen(CoreCtx *c, uint8_t maske)
{
    for (int s = 0; s < 2; s++) {
        for (int r = 0; r <= 0x18 && (maske & (1 << s)); r++) {
            sid_auftrag(c, 0, s, r, 0);
        }
    }
}

// Den Baustein schreiben. Gelingt es nicht, steht dort vielleicht noch der alte Wert: dann dreimal "alles aus" versuchen,
// und bleibt auch das ohne Antwort, gilt der Strom als UNBEKANNT (sid_unsicher) - der Dienst versucht das Ausschalten jede
// Sekunde wieder, und der Zustand sagt es (Gegenpruefung 20.11.2026: vorher hiess es dann strom=00, obwohl niemand wusste,
// was anliegt).
static bool sid_strom_setzen(CoreCtx *c, uint8_t wert)
{
    MerState *st = mer_state(c);
    if (meridian_sid_strom(wert)) {
        st->sid_strom = wert;
        st->sid_unsicher = false;
        return true;
    }
    for (int k = 0; k < 3; k++) {
        if (meridian_sid_strom(0)) {
            st->sid_strom = 0;
            st->sid_unsicher = false;
            return false;
        }
    }
    st->sid_unsicher = true;
    return false;
}

// Gideons Probe (DetectSidImpl), 16 Runden je Sockel, drei Durchgaenge; nur fuer die Sockel in `maske`. Vorher sind die
// Regler aus (sid_einrichten): beide Vorbilder erkennen vor dem Einschalten (Gideon u64_config.cc 1170 vor 1219, TRX64U
// u64cfg.cc write_sid_sockets), der Zaehler des dritten Oszillators laeuft mit den 5 V des Sockels.
// Antwortet die Bruecke auch nur einmal nicht (Waechter, Bitstrom ohne sie), gilt gar nichts als erkannt.
static void sid_erkennen(CoreCtx *c, uint8_t maske)
{
    MerState *st = mer_state(c);
    int t[2][3];
    memset(t, 0, sizeof(t));
    memset(st->sid_roh, 0xFF, sizeof(st->sid_roh));
    st->sid_typ[0] = st->sid_typ[1] = MER_SID_KEINER;
    bool fertig = true;
    for (int versuch = 0; versuch < 3 && fertig; versuch++) {
        uint8_t p[2][32];
        memset(p, 0xFF, sizeof(p));
        sid_loeschen(c, maske);
        for (int x = 0; x < 16 && fertig; x++) {
            for (int s = 0; s < 2 && fertig; s++) {
                if (!(maske & (1 << s))) {
                    continue;
                }
                uint8_t vor = c->io->rd(MER_SID_ST) & 0x04;
                sid_auftrag(c, 2, s, 0, 0);
                int n = 0;
                while ((c->io->rd(MER_SID_ST) & 0x04) == vor && n < 100) {
                    c->io->delay_us(50);
                    n++;
                }
                if (n >= 100) {
                    fertig = false;
                    break;
                }
                c->io->delay_us(50);
                p[s][x] = c->io->rd(MER_SID_E1);
                p[s][16 + x] = c->io->rd(MER_SID_E2);
            }
        }
        for (int s = 0; s < 2; s++) {
            t[s][versuch] = mer_sid_typ(p[s]);
            st->sid_roh[s][0] = p[s][1];
            st->sid_roh[s][1] = p[s][17];
        }
    }
    sid_loeschen(c, maske);
    if (fertig) {
        for (int s = 0; s < 2; s++) {
            st->sid_typ[s] = (uint8_t)mer_sid_einig(t[s]);
        }
    }
}

// Alles aus, erkennen, dann je Sockel schalten. Reihenfolge:
//   1. Ton weg, Bus weg (das loest auch einen Waechter der Bruecke), Regler aus - gelingt das Ausschalten nicht, endet es hier
//   2. nur die Sockel, die nicht auf "Off" stehen, an den Bus; erkennen
//   3. Regler nach meridian_sid.h; gelingt das Schreiben nicht, bleibt alles aus
//   4. die versorgten Sockel am Bus lassen, Register loeschen, zuletzt der Ton
// Ein laufendes Programm verliert dabei seine SID-Register: das geschieht beim Start des Kerns und wenn jemand eine
// Einstellung aendert oder freigibt, sonst nie.
static void sid_einrichten(CoreCtx *c)
{
    MerState *st = mer_state(c);
    bool frei[2] = { st->sid_frei[0], st->sid_frei[1] };
    st->sid_frei[0] = st->sid_frei[1] = false;      // eine Freigabe gilt fuer genau dieses eine Einrichten
    st->sid_war = true;
    c->io->wr(MER_SID_EN, 0);
    if (!sid_strom_setzen(c, 0) && st->sid_unsicher) {
        st->sid_typ[0] = st->sid_typ[1] = MER_SID_KEINER;
        printf("[meridian] SID: der Baustein der Sockel antwortet nicht, nichts eingeschaltet\n");
        return;
    }
    c->io->delay_ms(20);
    uint8_t maske = (uint8_t)((st->sid_modus[0] == MER_SID_AUTO ? 1 : 0) | (st->sid_modus[1] == MER_SID_AUTO ? 2 : 0));
    st->sid_typ[0] = st->sid_typ[1] = MER_SID_KEINER;
    memset(st->sid_roh, 0xFF, sizeof(st->sid_roh));
    uint8_t h[2] = { 0, 0 };
    if (maske) {
        c->io->wr(MER_SID_EN, maske);
        c->io->delay_ms(2);
        sid_erkennen(c, maske);
        for (int s = 0; s < 2; s++) {
            h[s] = mer_sid_halbbyte(st->sid_typ[s], st->sid_modus[s], frei[s]);
        }
    }
    uint8_t strom = (uint8_t)(h[0] | h[1] << 4);
    if (strom && !sid_strom_setzen(c, strom)) {
        h[0] = h[1] = 0;
    }
    uint8_t an = (uint8_t)((h[0] ? 1 : 0) | (h[1] ? 2 : 0));
    c->io->wr(MER_SID_EN, an);                      // nur die versorgten Sockel bleiben am Bus
    if (an) {
        c->io->delay_ms(50);                        // der Regler kommt hoch
        sid_loeschen(c, an);
        c->io->wr(MER_SID_EN, (uint8_t)(an | an << 4));
    }
    printf("[meridian] SID: Sockel 1 Typ %d (%02X/%02X), Sockel 2 Typ %d (%02X/%02X), Strom %02X%s\n", st->sid_typ[0],
           st->sid_roh[0][0], st->sid_roh[0][1], st->sid_typ[1], st->sid_roh[1][0], st->sid_roh[1][1], st->sid_strom,
           st->sid_unsicher ? " (UNBEKANNT: der Baustein antwortet nicht)" : "");
}

static void sid_dienst(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint32_t jetzt = c->io->now_ms();
    if (!st->sid_war && !st->sid_neu) {
        // Die Einstellungen kommen beim Start ueber meridian.sid1/sid2. Bleiben sie aus, nach 2 s mit den Vorgaben.
        if (!st->sid_frist) {
            st->sid_frist = jetzt + 2000;
            if (!st->sid_frist) st->sid_frist = 1;
        } else if ((int32_t)(jetzt - st->sid_frist) >= 0) {
            st->sid_neu = true;
        }
    }
    if (st->sid_neu) {
        st->sid_neu = false;
        sid_einrichten(c);
    } else if (st->sid_unsicher && (int32_t)(jetzt - st->sid_wieder) >= 0) {
        st->sid_wieder = jetzt + 1000;              // der Baustein antwortete nicht: weiter versuchen, ihn auszuschalten
        c->io->wr(MER_SID_EN, 0);
        sid_strom_setzen(c, 0);
    }
}

static int op_sid_modus(CoreCtx *c, int sockel, const OpArgs &a)
{
    MerState *st = mer_state(c);
    uint8_t m = (uint8_t)a.i(0);
    if (st->sid_war && st->sid_modus[sockel] == m) {
        return OPE_OK;                              // dieselbe Einstellung noch einmal (ein Reset traegt sie neu ein): nichts tun
    }
    st->sid_modus[sockel] = m;
    st->sid_neu = true;                             // der Dienst richtet neu ein (beide Einstellungen kommen dicht hintereinander)
    return OPE_OK;
}
static int op_sid1(CoreCtx *c, const OpArgs &a, OpOut &) { return op_sid_modus(c, 0, a); }
static int op_sid2(CoreCtx *c, const OpArgs &a, OpOut &) { return op_sid_modus(c, 1, a); }

static int op_sid_neu(CoreCtx *c, const OpArgs &, OpOut &)
{
    mer_state(c)->sid_neu = true;
    return OPE_OK;
}

// Die hoehere Spannung fuer einen 6581, von Hand: nur wenn die letzte Erkennung in diesem Sockel einen 6581 fand. Es wird
// neu eingerichtet (also noch einmal erkannt), und nur wenn auch das einen 6581 ergibt, schaltet der Sockel ein. Gilt, bis
// wieder eingerichtet wird - also auch nur bis zum naechsten Start des Kerns.
static int op_sid_12v(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    MerState *st = mer_state(c);
    int s = (int)a.i(0) - 1;
    if (st->sid_typ[s] != MER_SID_6581 || st->sid_modus[s] != MER_SID_AUTO) {
        snprintf(o.msg, o.msglen, "SID socket %d: no 6581 detected there, nothing switched", s + 1);
        return OPE_FAILED;
    }
    int ander = 1 - s;
    st->sid_frei[s] = true;
    st->sid_frei[ander] = ((st->sid_strom >> (4 * ander)) & 1) != 0;   // der andere behaelt seine, wenn er schon so laeuft
    st->sid_neu = true;
    return OPE_OK;
}

static const char *st_sid(CoreCtx *c)
{
    MerState *st = mer_state(c);
    static const char *const typ[] = { "keiner", "6581", "8580" };
    static const char *const mod[] = { "auto", "aus" };
    uint8_t s = c->io->rd(MER_SID_ST);
    snprintf(st->text, sizeof(st->text),
             "eingerichtet=%d sockel1=%s/%s roh1=%02X.%02X sockel2=%s/%s roh2=%02X.%02X strom=%02X%s bus=%02X waechter=%d",
             st->sid_war ? 1 : 0, typ[st->sid_typ[0] % 3], mod[st->sid_modus[0] & 1], st->sid_roh[0][0], st->sid_roh[0][1],
             typ[st->sid_typ[1] % 3], mod[st->sid_modus[1] & 1], st->sid_roh[1][0], st->sid_roh[1][1], st->sid_strom,
             st->sid_unsicher ? "?" : "", c->io->rd(MER_SID_EN), (s >> 1) & 1);
    return st->text;
}

// Joystick von aussen (REST, zum Pruefen): die Leitungen der Anwendung, die der Host mit den echten Ports verodert.
// bits wie am C64: 1 hoch, 2 runter, 4 links, 8 rechts, 16 Feuer. Bleibt stehen, bis 0 kommt.
static int op_joy(CoreCtx *c, const OpArgs &a, OpOut &)
{
    c->io->joy_lines((int)a.i(0) - 1, (uint8_t)a.i(1));
    return OPE_OK;
}

static int op_uhr(CoreCtx *c, const OpArgs &, OpOut &o)
{
    if (!uhr_stellen(c)) {
        snprintf(o.msg, o.msglen, "MERIDIAN: the application has no time yet (SNTP or the menu sets it)");
        return OPE_FAILED;
    }
    mer_state(c)->uhr_gestellt = true;
    return OPE_OK;
}

static int op_keys(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    const char *s = a.s(0);
    size_t n = strlen(s);
    if (!n || n % 4) {
        snprintf(o.msg, o.msglen, "events: je Ereignis vier Hexziffern (Code, Flags)");
        return OPE_ARG;
    }
    for (size_t i = 0; i < n; i++) {
        if (hexv(s[i]) < 0) {
            snprintf(o.msg, o.msglen, "events: '%c' ist keine Hexziffer", s[i]);
            return OPE_ARG;
        }
    }
    // Nur einreihen: der Dienst gibt die Ereignisse im Takt aus (tasten_dienst). Bis zum 20.11.2026 wartete diese Operation
    // selbst zwischen den Ereignissen - und hielt dabei 1,6 s lang die Sperre des Kerns. Die DRAHT-Bruecke kam so lange nicht
    // dran, ein DIR auf Laufwerk 3 dauerte 6 s statt 0,6, und was derweil getippt wurde, lief im Tastaturpuffer ueber.
    MerState *st = mer_state(c);
    if (st->kq_n + n / 4 > MER_KEY_PLATZ) {
        snprintf(o.msg, o.msglen, "keys: queue full (%u waiting)", (unsigned)st->kq_n);
        return OPE_FAILED;
    }
    for (size_t i = 0; i < n; i += 4) {
        uint8_t code = (uint8_t)(hexv(s[i]) << 4 | hexv(s[i + 1])), fl = (uint8_t)(hexv(s[i + 2]) << 4 | hexv(s[i + 3]));
        st->kq[st->kq_w] = (uint16_t)(code << 8 | fl);
        st->kq_w = (uint16_t)((st->kq_w + 1) % MER_KEY_PLATZ);
        st->kq_n++;
    }
    return OPE_OK;
}
static const ArgSpec keys_arg[] = { ARG_STRING("events", 252) };

// Die Einstellung "Ultimate DMA Service" geht ueber diese Operation an net.fx (netops.cc). Nicht direkt: netops gehoert zum
// Netz und wird ohne lwIP nicht gebaut, und TRX64Us Pruefstaende (uicover, desc_check) wollen jede Operation, die ein
// Deskriptor nennt, in der Registrierung sehen. net.fx liest den Wert selbst aus den Einstellungen des Kerns.
static int op_netz(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    OpIn in = in_int("value", (int32_t)a.i(0));
    static OpResult r;
    int e = ops_call_direct(c, "net.fx", &in, 1, &r);   // direkt: wir laufen schon auf dem Executor
    if (e == OPE_NOT_FOUND) {
        snprintf(o.msg, o.msglen, "MERIDIAN: kein Netz (net.fx fehlt)");
        return OPE_OK;
    }
    snprintf(o.msg, o.msglen, "%s", r.msg);
    return e;
}
static const ArgSpec netz_arg[] = { ARG_INT("value", 0, 1) };

// ---- Speicher ---------------------------------------------------------------------------------------------------------------
// Die Adressen der CPU (24 Bit), dahinter was die CPU nicht sieht. ZUSATZ beginnt bei $040000 - darunter liegt
// das Chip-RAM, nicht der Anfang von ZUSATZ (meridian_core: Adressen ab $040000 gehen an die SDRAM-Verteilung).
#define MER_A_FB    0x1000000u
#define MER_A_POST  0x1300000u
#define MER_A_LAST  0x14FFFFFu
static const MemRegion mer_regions[] = {
    { 0x000000, MER_CHIP_BYTES, MK_DDR, MER_W_CHIP, 0, "Chip-RAM" },
    { 0x040000, 0x1000000u - 0x040000, MK_DDR, MER_W_ZUSATZ + 0x040000, 0, "ZUSATZ" },
    { MER_A_FB, 3 * MER_FB_STRIDE_BYTES, MK_DDR, MER_W_FB, 0, "Rahmenpuffer" },
    { MER_A_POST, 0x200000, MK_DDR, MER_W_POST, 0, "Postfach und DRAHT-Fenster" },
};
static const MemMap mer_mem = { mer_regions, 4, false, 0 };

static int op_write_mem(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    uint32_t adr = (uint32_t)a.i(0);
    if (adr >= MER_A_FB) {
        return mem_write(mer_mem, c, a, o);                 // was die CPU nicht sieht, steht hinter keinem Zwischenspeicher
    }
    const char *hex = a.s(1);
    size_t n = strlen(hex);
    if (!n || n % 2 || n > 254) {
        snprintf(o.msg, o.msglen, "data is hex text: two digits a byte, 1 to 127 bytes");
        return OPE_ARG;
    }
    uint8_t buf[127];
    for (size_t i = 0; i < n; i += 2) {
        int h = hexv(hex[i]), l = hexv(hex[i + 1]);
        if (h < 0 || l < 0) {
            snprintf(o.msg, o.msglen, "data is hex text: two digits a byte, 1 to 127 bytes");
            return OPE_ARG;
        }
        buf[i / 2] = (uint8_t)(h << 4 | l);
    }
    Quelle q = { 0, 0, buf };
    return post_senden(c, q, adr, adr, 0, (uint32_t)(n / 2), o.msg, o.msglen) ? OPE_FAILED : OPE_OK;
}

// ---- Zustaende ---------------------------------------------------------------------------------------------------------------

static const char *st_post(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint8_t f[4];
    c->io->ddr_read(MER_W_POST, f, 4);
    snprintf(st->text, sizeof(st->text), "folge=%u abfragen=%u stuecke=%u fehler=%u letzte=%s",
             (unsigned)(f[0] | (f[1] << 8) | (f[2] << 16) | ((uint32_t)f[3] << 24)), (unsigned)abfragen(c),
             (unsigned)st->stuecke, (unsigned)st->fehler, st->letzte[0] ? st->letzte : "-");
    return st->text;
}

// Lauf 24: wie viele Zeilen gingen verloren? unterlauf = PX_STATUS b15:8 des Hosts (pix_layer, trx_io Seite 6): Zeilen, deren
// Ausleser zu spaet aus dem DDR2 kam - die zeigt der Host schwarz (das Flackern in STARKSTROM, LIESMICH Lauf 24), modulo 256.
// ueberlauf = mer_pixw: Zeilen des MERIDIAN, die nicht rechtzeitig in den Rahmenpuffer kamen (16 Bit).
#define MER_PX_STATUS (*(volatile uint32_t *)0x101A60A4u)

static const char *st_bild(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint8_t l = c->io->rd(MER_FB_LATEST);
    uint32_t px = MER_PX_STATUS;
    unsigned ueber = c->io->rd(MER_FB_OVERRUNS) | (c->io->rd(MER_FB_OVERRUNS + 1) << 8);
    snprintf(st->text, sizeof(st->text), "gueltig=%d puffer=%d folge=%u adresse=0x%X breite=640 hoehe=480 format=rgb565 "
             "unterlauf=%u hdmi_bilder=%u ueberlauf=%u",
             l >> 7, l & 3, (unsigned)c->io->rd(MER_FRAME_SEQ), (unsigned)(MER_A_FB + (l & 3) * MER_FB_STRIDE_BYTES),
             (unsigned)((px >> 8) & 0xFF), (unsigned)(px >> 16), ueber);
    return st->text;
}

// LED-Leisten (kern/trx/bling_io.v): Farben je LED ab 0x10100600 (4 Bytes je LED: R, G, B, Helligkeit 0..31, 0 = die der Leiste),
// 64 LEDs je Seite, 0x10100904 waehlt sie (0: LED 0..63, 1: 64..127). Ab 0x10100700 liegt der I2C-Baustein der Platine: dorthin
// darf hier nie geschrieben werden (die Fassung 2026.12.25 tat es ab LED 64),
// 0x10100900 Laenge des Rahmens, 0x10100901 b0 an, b1 auch die 71. LED (sonst das Betriebslaempchen des Hosts),
// 0x10100902 Helligkeit der Gehaeuseleiste (APA102, 0..31). Dieselben Farben gehen an die WS2812-Kette der C64U-Tastatur
// (seit Lauf 24) und an die Gehaeuseleiste der Elite II (seit Lauf 25, 24 LEDs nach Gideons Einstellung).
// Mit einem Bitstrom vor Lauf 24 schreiben die Operationen ins Leere (Alex' bling_io ignoriert die Register).
#define MER_LED       0x10100600u
#define MER_LED_LEN   0x10100900u
#define MER_LED_CTL   0x10100901u
#define MER_LED_HELL  0x10100902u
#define MER_LED_ART   0x10100903u
#define MER_LED_SEITE 0x10100904u
#ifdef __riscv
static inline void led_wr(uint32_t adr, uint8_t v) { *(volatile uint8_t *)adr = v; }
#else
void (*mer_led_spur)(uint32_t adr, uint8_t v);      // der Test auf dem Mac sieht jeden Zugriff (test_meridian.cc)
static inline void led_wr(uint32_t adr, uint8_t v) { if (mer_led_spur) mer_led_spur(adr, v); }
#endif

// Die Gehaeuseleiste (APA102/SK9822) behaelt ihr letztes Bild, solange kein Takt kommt - auch ueber einen Neustart des Kerns
// und das Verlassen hinweg. Darum wird sie nur nach einer Aenderung getrieben: 25 ms lang (led_bis), dann liegen die
// Pins still. bling_io schaltet seit Lauf 26 nur an Rahmengrenzen (je 2,7 ms), es gehen also immer ganze Rahmen
// hinaus. Beim Verlassen ueber F8 laeuft mer_release NICHT (hw_return_to_host programmiert das FPGA sofort um); die Leiste
// behaelt im Host-Menue ihr letztes Bild.
//
// Gegen das Summen (LIESMICH, Lauf 25: es summt, wenn die LEDs Farbkanaele per PWM dimmen; das 5-Bit-Feld dimmt still):
// jede Farbe wird so umgerechnet, dass ihr hellster Kanal auf 255 steht, und die Helligkeit geht in das Feld der LED
// (0x603 + 4*i). Kanal' = Kanal * 255 / Maximum, h = gerundet(Maximum * Hell / 255), mindestens 1 (meridian_leiste.h). Nur die
// Nebenkanaele einer Mischfarbe dimmen noch per PWM. Die WS2812-Kette einer C64U-Tastatur hat kein solches Feld: auf dem
// C64 Ultimate wird darum die Farbe selbst gedimmt (leiste_tastatur).
static bool leiste_ist_tastatur(CoreCtx *c)
{
    return !strcmp(c->io->product_name(), "C64 Ultimate");   // product.cc, isCommodoreBoard: die Platine mit den Tasten-LEDs
}
static void leiste_ausgeben(CoreCtx *c, bool immer = false)
{
    MerState *st = mer_state(c);
    uint8_t ctl = st->led_modus == 2 ? 0 : st->led_ctl;
    // Nur bei einer Aenderung senden: ein Programm, das jedes Bild dieselbe Leiste schreibt, triebe sonst die Pins ohne Ende
    // (Gegenpruefung 21.11.2026, Runde 2) - und der Dauertakt summte.
    if (!immer && st->aus_gueltig && st->aus_len == st->led_len && st->aus_ctl == ctl && st->aus_hell == st->led_hell
        && !memcmp(st->aus_led, st->led, sizeof(st->led)))
        return;
    memcpy(st->aus_led, st->led, sizeof(st->led));
    st->aus_len = st->led_len; st->aus_ctl = ctl; st->aus_hell = st->led_hell; st->aus_gueltig = true;
    st->aus_zahl++;
    int n = st->led_len ? st->led_len : 128;
    const bool tastatur = leiste_ist_tastatur(c);
    for (int i = 0; i < n; i++) {
        uint8_t f[3] = { st->led[i][0], st->led[i][1], st->led[i][2] };
        int h = tastatur ? leiste_tastatur(f, st->led_hell) : leiste_normal(f, st->led_hell);
        if (!(i & 63)) led_wr(MER_LED_SEITE, (uint8_t)(i >> 6));
        const uint32_t a = MER_LED + 4 * (i & 63);
        led_wr(a + 0, f[0]);
        led_wr(a + 1, f[1]);
        led_wr(a + 2, f[2]);
        led_wr(a + 3, (uint8_t)(h ? h : 1));        // 0 hiesse "die der Leiste"; eine dunkle LED hat Farbe 0
    }
    led_wr(MER_LED_LEN, st->led_len & 0x7F);        // 128 steht dort als 0
    led_wr(MER_LED_CTL, ctl);
    led_wr(MER_LED_HELL, st->led_hell);
    led_wr(MER_LED_ART, 0x02);
    // nach der Zeit, nicht nach Dienstaufrufen: die kommen bei einer Folge von Auftraegen in Bruchteilen einer ms (o.more),
    // und bling_io schaltet erst an der naechsten Rahmengrenze ein (Gegenpruefung 21.11.2026). 25 ms sind mindestens acht
    // ganze Rahmen; ein SK9822 zeigt einen Rahmen erst mit dem Startrahmen des naechsten.
    st->led_bis = c->io->now_ms() + 25;
    if (!st->led_bis) st->led_bis = 1;
}

// Beim Start (mer_init): ein altes Bild loeschen, das die Leiste ueber das Neuladen hinweg haelt. Hier wird gewartet und
// selbst wieder still geschaltet: bis der Dienst zum ersten Mal laeuft (erst nach dem ganzen Start, Partial-Laden und
// Einstellungen eingeschlossen), laege sonst der Takt auf den Pins (Gegenpruefung, Runde 2). mer_release ruft das nicht:
// es laeuft bei jedem Start und Kaltreset und haette eine Leiste geloescht, die REST gerade gesetzt hat.
static void leiste_dunkel(CoreCtx *c)
{
    MerState *st = mer_state(c);
    st->led_ctl = 0;
    leiste_ausgeben(c, true);
#ifdef __riscv
    c->io->delay_ms(15);                            // ganze Rahmen: bis zur Rahmengrenze 2,7 ms, dann mindestens vier
    led_wr(MER_LED_ART, 0x00);
#endif
    st->led_bis = 0;
}

// Die Seite $CE80 des Rechners (mer_leds.v): GEAENDERT? Dann quittieren, warten, bis das ECHO umschlaegt, und erst dann
// kopieren - was danach geschrieben wird, setzt GEAENDERT wieder und kommt mit der naechsten Abfrage (mer_leds.v, Kopf).
static void leiste_vom_rechner(CoreCtx *c, bool immer)
{
    MerState *st = mer_state(c);
    uint8_t z = c->io->rd(MER_LS_STATUS);
    if (!(z & 1) && !immer) return;
    uint8_t echo = z & 2;
    c->io->wr(MER_LS_STATUS, 0);                    // die Quittung (ein Umschalter in mer_regs)
    for (int w = 0; w < 1000 && (c->io->rd(MER_LS_STATUS) & 2) == echo; w++) {
    }
    st->led_len = c->io->rd(MER_LS_LAENGE);
    st->led_ctl = c->io->rd(MER_LS_SCHALTER) & 1;
    st->led_hell = c->io->rd(MER_LS_HELL) & 0x1F;
    if (st->led_len == 0 || st->led_len > 128) st->led_len = 128;
    int n = st->led_len;
    for (int i = 0; i < n; i++)
        for (int k = 0; k < 3; k++) st->led[i][k] = c->io->rd(MER_LS_FARBE + 4 * i + k);
    leiste_ausgeben(c);
}

// Pegel: von der Mitte nach aussen, links der linke Kanal, rechts der rechte; Gruen, Gelb, Rot - nur volle Kanaele
// (FF/00), damit nichts per PWM dimmt. Die Rechnung steht in meridian_leiste.h.
// Der Pegel kommt ohne Handschlag aus dem Tontakt herueber; ein Wechsel kann einmal halb ankommen (0x7FFF -> 0x8000 als
// 0xFFFF). Darum zweimal lesen und nur ein gleiches Paar nehmen.
static uint16_t pegel_lesen(CoreCtx *c, int seite)
{
    uint16_t a = 0, b = 1;
    for (int v = 0; v < 4 && a != b; v++) {
        a = (uint16_t)(c->io->rd(MER_LS_PEGEL + 2 * seite) | c->io->rd(MER_LS_PEGEL + 2 * seite + 1) << 8);
        b = (uint16_t)(c->io->rd(MER_LS_PEGEL + 2 * seite) | c->io->rd(MER_LS_PEGEL + 2 * seite + 1) << 8);
    }
    return a == b ? a : 0;
}

// Die Anzeige nimmt immer die 24 LEDs der Elite II (Gideons Einstellung), nicht die Laenge, die zuletzt ein Programm oder
// REST gesetzt hat: sonst haengt "Sound level" an einem fremden Wert (Gegenpruefung, Runde 2). Bei offenem Menue (frozen)
// ist der Ton stumm, die SID-Sockel kommen aber weiter in den Mix: dann zeigt sie nichts. Gemessen wird vor der
// Lautstaerke des Hosts - bei Lautstaerke 0 zeigt sie trotzdem, was gespielt wird.
#define LEISTE_PEGEL_LEDS 24
static void leiste_pegel(CoreCtx *c)
{
    MerState *st = mer_state(c);
    const int n = LEISTE_PEGEL_LEDS, halb = n / 2;
    for (int s2 = 0; s2 < 2; s2++) {
        int neu = c->frozen ? 0 : pegel_viertel(pegel_lesen(c, s2), halb);
        st->vu[s2] = (int16_t)(neu > st->vu[s2] - 2 ? neu : st->vu[s2] - 2);   // faellt eine halbe LED je 20 ms
        if (c->frozen) st->vu[s2] = 0;              // Menue offen: sofort dunkel, nicht eine halbe Sekunde absinken (und treiben)
        if (st->vu[s2] < 0) st->vu[s2] = 0;
        // Hysterese: eine LED mehr erst, wenn sie ganz erreicht ist, eine weniger erst eine ganze LED darunter - ein
        // gleichbleibender Ton an einer Grenze liesse sonst alle 20 ms eine LED flackern und die Pins laufen
        int an = st->vu_an[s2];
        if (st->vu[s2] >= 4 * (an + 1)) an = st->vu[s2] / 4;
        else if (an > 0 && st->vu[s2] <= 4 * an - 3) an = (st->vu[s2] + 3) / 4;
        st->vu_an[s2] = (uint8_t)(an > halb ? halb : an);
    }
    memset(st->led, 0, sizeof(st->led));
    for (int s2 = 0; s2 < 2; s2++) {
        for (int k = 0; k < st->vu_an[s2]; k++) {
            int i = s2 == 0 ? halb - 1 - k : n - halb + k;
            int stufe = k * 12 / halb;              // 0..11: die ersten 7 von 12 gruen, dann 3 gelb, 2 rot
            st->led[i][0] = stufe >= 7 ? 255 : 0;
            st->led[i][1] = stufe < 10 ? 255 : 0;
        }
    }
    st->led_len = n;
    st->led_ctl = 1;
    st->led_hell = 31;                              // nicht die eines Programms ($CE86 = 0 liesse die Anzeige dunkel)
    leiste_ausgeben(c);                             // sendet nur, wenn sich das Bild geaendert hat
}

// aus dem Dienst (alle 10 ms, bei Auftragsfolgen auch oefter)
static void leiste_dienst(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint32_t jetzt = c->io->now_ms();
    if (st->led_modus == 0) leiste_vom_rechner(c, false);
    else if (st->led_modus == 1 && (int32_t)(jetzt - st->pegel_naechst) >= 0) {
        st->pegel_naechst = jetzt + 20;
        leiste_pegel(c);
    }
    if (st->led_bis && (int32_t)(jetzt - st->led_bis) >= 0) {
        st->led_bis = 0;
#ifdef __riscv
        led_wr(MER_LED_ART, 0x00);
#endif
    }
}

// REST schreibt die Leiste nur, wenn die Einstellung "LED strip" auf Programs steht; sonst sagt es das, statt still nichts zu
// tun (Gegenpruefung, Runde 3). Ein spaeterer Wechsel auf Programs holt die Seite $CE80, nicht dieses Bild.
static bool leiste_rest_frei(CoreCtx *c, OpOut &o)
{
    if (mer_state(c)->led_modus == 0) return true;
    snprintf(o.msg, o.msglen, "LED strip is set to \"%s\" (core settings); colors only apply with \"Programs\"",
             mer_state(c)->led_modus == 1 ? "Sound level" : "Off");
    return false;
}

static int op_leds(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    if (!leiste_rest_frei(c, o)) return OPE_FAILED;
    int start = (int)a.i(0);
    const char *s = a.s(1);
    size_t n = strlen(s);
    if (!n || n % 6) {
        snprintf(o.msg, o.msglen, "colors: six hex digits per LED (RRGGBB)");
        return OPE_ARG;
    }
    if (start + (int)(n / 6) > 128) {
        snprintf(o.msg, o.msglen, "colors: LED %d is past the last one (127)", start + (int)(n / 6) - 1);
        return OPE_ARG;
    }
    for (size_t i = 0; i < n; i++) {
        char ch = s[i];
        if (!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F'))) {
            snprintf(o.msg, o.msglen, "colors: '%c' is not a hex digit", ch);
            return OPE_ARG;
        }
    }
    MerState *st = mer_state(c);
    for (size_t k = 0; k < n / 6; k++) {
        for (int c3 = 0; c3 < 3; c3++) {
            char b[3] = { s[6 * k + 2 * c3], s[6 * k + 2 * c3 + 1], 0 };
            st->led[start + k][c3] = (uint8_t)strtoul(b, 0, 16);
        }
    }
    leiste_ausgeben(c);
    return OPE_OK;
}

static int op_leds_an(CoreCtx *c, const OpArgs &a, OpOut &o)
{
    if (!leiste_rest_frei(c, o)) return OPE_FAILED;
    MerState *st = mer_state(c);
    st->led_len = (uint8_t)(a.i(2) & 0x7F);
    st->led_ctl = (uint8_t)((a.i(0) & 1) | (a.i(1) & 1) << 1);
    st->led_hell = (uint8_t)a.i(3);
    leiste_ausgeben(c);                             // auch bei on = 0: "aus" muss als dunkle Rahmen hinaus
    return OPE_OK;
}

// Einstellung "LED strip": 0 Programme (die Seite $CE80 und meridian.leds), 1 Pegel, 2 aus
static int op_leds_modus(CoreCtx *c, const OpArgs &a, OpOut &)
{
    MerState *st = mer_state(c);
    st->led_modus = (uint8_t)a.i(0);
    if (st->led_modus != 1) { memset(st->vu, 0, sizeof(st->vu)); memset(st->vu_an, 0, sizeof(st->vu_an)); }
    // beim Start kommt die Einstellung, bevor der Dienst laeuft: nichts senden, sonst laege der Takt bis zum ersten Dienst auf
    // den Pins. Die Seite $CE80 meldet sich nach dem Einschalten ohnehin mit GEAENDERT, der Dienst holt sie dann.
    if (!c->started) return OPE_OK;
    if (st->led_modus == 0) leiste_vom_rechner(c, true);   // zurueck zu den Programmen: was die Seite $CE80 gerade haelt
    else if (st->led_modus == 1) { st->pegel_naechst = c->io->now_ms() + 20; leiste_pegel(c); }   // gleich das Pegelbild, nicht das alte
    else leiste_ausgeben(c);
    return OPE_OK;
}

// meridian.leiste: was die App gerade an die Leiste gibt (auch fuer den Test auf dem Mac)
static const char *st_leiste(CoreCtx *c)
{
    MerState *st = mer_state(c);
    const int letzte = (st->led_len ? st->led_len : 128) - 1;
    snprintf(st->text, sizeof(st->text), "modus=%u gesendet=%u len=%u ctl=%u hell=%u treiben=%u led0=%02X%02X%02X led12=%02X%02X%02X vu=%u/%u letzte=%02X%02X%02X",
             st->led_modus, (unsigned)st->aus_zahl, st->led_len, st->aus_ctl, st->led_hell, st->led_bis != 0,
             st->led[0][0], st->led[0][1], st->led[0][2], st->led[12][0], st->led[12][1], st->led[12][2],
             st->vu_an[0], st->vu_an[1], st->led[letzte][0], st->led[letzte][1], st->led[letzte][2]);
    return st->text;
}

static const char *st_zusatz(CoreCtx *c)
{
    MerState *st = mer_state(c);
    snprintf(st->text, sizeof(st->text), "treffer=%u fehlgriffe=%u schreiben=%u bote_draht=%u status=0x%02X",
             (unsigned)reg32(c, MER_ZS_COUNT), (unsigned)reg32(c, MER_ZS_COUNT + 4), (unsigned)reg32(c, MER_ZS_COUNT + 8),
             (unsigned)reg32(c, MER_ZS_COUNT + 12), (unsigned)c->io->rd(MER_STATUS));
    return st->text;
}

// Zwischenspeicher des Chip-RAM (mer_chipram): fremd/ohne/paar sind die Pruefung der Fertigmeldungen (20.11.2026)
static const char *st_chipram(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint32_t n[8];
    for (int i = 0; i < 8; i++) n[i] = reg32(c, MER_CR_COUNT + 4 * i);
    snprintf(st->text, sizeof(st->text), "fehl_a=%u fehl_b=%u vorhol=%u fremd=%u ohne=%u paar=%07X schreib=%u verdorben=%u ueberlauf=%u",
             (unsigned)n[0], (unsigned)n[1], (unsigned)n[2], (unsigned)(n[3] & 0xFFFF), (unsigned)(n[3] >> 16), (unsigned)n[4],
             (unsigned)n[5], (unsigned)n[6], (unsigned)n[7]);
    return st->text;
}

// Die C64-Matrix, wie das Menue des Hosts sie liest (CoreIo::keys_read: KEYB_COL/KEYB_ROW, Spalte fuer Spalte), als acht Bytes
// Spalte 0..7, Bit = Zeile, 1 = gedrueckt. Dazu: Pruefung des Tastenwegs auf der Platine aus der Ferne (20.11.2026, Elite II: der
// I2C-Scanner stand, die Matrix blieb leer). Wer eine Taste haelt, sieht sie hier, ganz gleich, was der Kern daraus macht.
static const char *st_tasten(CoreCtx *c)
{
    MerState *st = mer_state(c);
    uint8_t m[8];
    bool restore = false;
    if (!c->io->keys_read(m, &restore)) {
        return "keine Matrix";
    }
    snprintf(st->text, sizeof(st->text), "matrix=%02X%02X%02X%02X%02X%02X%02X%02X restore=%d warten=%u",
             m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], restore ? 1 : 0, (unsigned)st->kq_n);
    return st->text;
}

static const char *st_uhr(CoreCtx *c)
{
    MerState *st = mer_state(c);
    int t[7];
    if (!meridian_uhr_lesen(t)) {
        snprintf(st->text, sizeof(st->text), "gueltig=0 gestellt=%d", st->uhr_gestellt ? 1 : 0);
    } else {
        snprintf(st->text, sizeof(st->text), "gueltig=1 gestellt=%d zeit=%04d-%02d-%02dT%02d:%02d:%02d wochentag=%d",
                 st->uhr_gestellt ? 1 : 0, t[5], t[4], t[3], t[2], t[1], t[0], t[6]);
    }
    return st->text;
}

static const char *st_medien(CoreCtx *c)
{
    MerState *st = mer_state(c);
    snprintf(st->text, sizeof(st->text), "modul=%s lw0=%s lw1=%s lw2=%s auftraege=%u fehler=%u",
             st->modul[0] ? st->modul : "-", st->lw[0].f ? st->lw[0].name : "-", st->lw[1].f ? st->lw[1].name : "-",
             st->lw[2].f ? st->lw[2].name : "-", (unsigned)st->auftraege, (unsigned)st->lw_fehler);
    return st->text;
}

// ---- Beschreibung -----------------------------------------------------------------------------------------------------------
// Die Eintraege heissen wie im OSD des MiSTer (Meridian.sv: F1, FSC2, S1, S2, T[7]).
static const OpBind file_bind[] = { B_FILE("path") };
static const OpBind lw1_bind[] = { B_FILE("path"), B_INT("unit", 1) };
static const OpBind lw2_bind[] = { B_FILE("path"), B_INT("unit", 2) };
static const OpBind raus1_bind[] = { B_INT("unit", 1) };
static const OpBind raus2_bind[] = { B_INT("unit", 2) };
static const OpBind sock1_bind[] = { B_INT("socket", 1) };
static const OpBind sock2_bind[] = { B_INT("socket", 2) };
static const FileAction mer_actions[] = { { "Load program", "meridian.lade", file_bind, 1, true, 0, 0 } };
static const FileAction mod_actions[] = { { "Insert cartridge", "meridian.modul", file_bind, 1, true, 0, 0 } };
static const FileAction lw_actions[] = {
    { "Drive 1", "meridian.einlegen", lw1_bind, 2, false, 0, 0 },
    { "Drive 2", "meridian.einlegen", lw2_bind, 2, false, 0, 0 },
};
static const FileType filetypes[] = {
    { ".mer", mer_actions, 1 }, { ".mod", mod_actions, 1 },
    { ".dsk", lw_actions, 2 }, { ".img", lw_actions, 2 }, { ".hdf", lw_actions, 2 },
};
static const Task tasks[] = {
    { "Reset", "machine.cold_reset", 0, 0, true },
    { "Eject cartridge", "meridian.modul_raus", 0, 0, true },
    { "Eject drive 1", "meridian.auswerfen", raus1_bind, 1, false },
    { "Eject drive 2", "meridian.auswerfen", raus2_bind, 1, false },
    { "SID socket 1: 6581 at 12 V", "meridian.sid_12v", sock1_bind, 1, false },
    { "SID socket 2: 6581 at 12 V", "meridian.sid_12v", sock2_bind, 1, false },
};

static void mer_register(OpRegistry &r)
{
    r.contributor("meridian");
    static const ArgSpec rd_[] = { ARG_INT("address", 0, MER_A_LAST), ARG_INT("length", 1, OP_DATA_MAX) };
    static const ArgSpec wr_[] = { ARG_INT("address", 0, MER_A_LAST), ARG_STRING("data", 254) };
    r.add_op("machine.read_mem", rd_, 2, mem_op_read<&mer_mem>);
    r.add_op("machine.write_mem", wr_, 2, op_write_mem);
    r.add_op("dma.prg", dma_args, 2, op_dma_prg);
    r.add_op("meridian.send", path_arg, 1, op_send);
    r.add_op("meridian.keys", keys_arg, 1, op_keys);
    r.add_op("meridian.uhr", 0, 0, op_uhr);
    static const ArgSpec joy_args[] = { ARG_INT("port", 1, 2), ARG_INT("bits", 0, 31) };
    r.add_op("meridian.joy", joy_args, 2, op_joy);
    static const ArgSpec sid_arg[] = { ARG_INT("value", 0, 1) };
    static const ArgSpec sid_sockel[] = { ARG_INT("socket", 1, 2) };
    r.add_op("meridian.sid_12v", sid_sockel, 1, op_sid_12v);
    r.add_op("meridian.sid1", sid_arg, 1, op_sid1);
    r.add_op("meridian.sid2", sid_arg, 1, op_sid2);
    r.add_op("meridian.sid_neu", 0, 0, op_sid_neu);
    r.add_state("meridian.sid", st_sid);
    static const ArgSpec maus_args[] = { ARG_INT("dx", -4000, 4000), ARG_INT("dy", -4000, 4000), ARG_INT("tasten", 0, 7) };
    r.add_op("meridian.maus", maus_args, 3, op_maus);
    static const ArgSpec rad_args[] = { ARG_INT("rasten", -16, 16) };
    r.add_op("meridian.mausrad", rad_args, 1, op_mausrad);
    r.add_op("meridian.netz", netz_arg, 1, op_netz);
    static const ArgSpec lw_args[] = { ARG_PATH("path"), ARG_INT("unit", 1, 2) };
    static const ArgSpec unit_arg[] = { ARG_INT("unit", 1, 2) };
    static const ArgSpec wert_arg[] = { ARG_INT("value", 0, 1) };
    r.add_op("meridian.lade", path_arg, 1, op_lade);
    r.add_op("meridian.modul", path_arg, 1, op_modul);
    r.add_op("meridian.modul_raus", 0, 0, op_modul_raus);
    r.add_op("meridian.modulstart", wert_arg, 1, op_modulstart);
    r.add_op("meridian.norm", wert_arg, 1, op_norm);
    r.add_op("meridian.einlegen", lw_args, 2, op_lw_einlegen);
    r.add_op("meridian.auswerfen", unit_arg, 1, op_lw_raus);
    r.add_op("meridian.dienst", 0, 0, op_dienst);
    r.add_state("meridian.post", st_post);
    r.add_state("meridian.bild", st_bild);
    static const ArgSpec leds_args[] = { ARG_INT("start", 0, 127), ARG_STRING("colors", 252) };
    static const ArgSpec leds_an_args[] = { ARG_INT("on", 0, 1), ARG_INT("lamp", 0, 1), ARG_INT("count", 0, 128), ARG_INT("hell", 0, 31) };
    r.add_op("meridian.leds", leds_args, 2, op_leds);
    r.add_op("meridian.leds_an", leds_an_args, 4, op_leds_an);
    static const ArgSpec leds_modus_args[] = { ARG_INT("value", 0, 2) };
    r.add_op("meridian.leds_modus", leds_modus_args, 1, op_leds_modus);
    r.add_state("meridian.zusatz", st_zusatz);
    r.add_state("meridian.leiste", st_leiste);
    r.add_state("meridian.chipram", st_chipram);
    r.add_state("meridian.tasten", st_tasten);
    r.add_state("meridian.medien", st_medien);
    r.add_state("meridian.uhr", st_uhr);
}

// Der DMA-Dienst auf TCP 64 (Senden, Lesen, Foto von e2.py) laeuft nur, wenn die Netzeinstellung an ist. Die Netzeinstellungen
// kommen aus den Einstellungen des Kerns: net.fx (ueber meridian.netz) schiebt nur Schluessel weiter, die der Kern hat, und ausser dem C64-Kern
// (trx64u/menu.toml, dort Vorgabe 1) hat sie keiner. Ohne diese Zeile bliebe TCP 64 zu - in ue2emu am 20.11.2026 gesehen.
static const char *const en_dis[] = { "Disabled", "Enabled" };
static const char *const auto_aus[] = { "Auto", "Off" };
static const char *const maus_stufen[] = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", "13", "14", "15", "16" };
static const char *const maus_beschl[] = { "Off", "Adaptive" };
static const char *const leiste_arten[] = { "Programs", "Sound level", "Off" };
static const char *const norm_arten[] = { "PAL (50 Hz)", "NTSC (60 Hz)" };
static const Setting settings[] = {
    { "Ultimate DMA Service", en_dis, 2, 1, WHEN_LIVE, "meridian.netz", 0, 0, "Services", 0, 0, "Ultimate DMA service" },
    { "Cartridge start", auto_aus, 2, 0, WHEN_LIVE, "meridian.modulstart", 0, 0, 0, 0, 0, 0 },
    // Die SID-Sockel der Platine. Auto: erkennen; ein 8580 wird eingeschaltet, ein 6581 bleibt aus. Die hoehere Spannung
    // fuer einen 6581 ist keine Einstellung, sondern eine Aufgabe (unten), die nichts speichert (meridian_sid.h).
    { "SID socket 1", auto_aus, 2, 0, WHEN_LIVE, "meridian.sid1", 0, 0, 0, 0, 0, 0 },
    { "SID socket 2", auto_aus, 2, 0, WHEN_LIVE, "meridian.sid2", 0, 0, 0, 0, 0, 0 },
    // Die Maus war viel zu flink (21.11.2026: WORKSHOP kaum zu bedienen): der USB-Treiber reichte die Zaehlungen 1:1
    // durch, und eine heutige Maus zaehlt viel feiner, als ein Zeiger auf 640 x 480 braucht. Wie beim Amiga-Kern (T190) die
    // Grundoperationen mouse.sens / mouse.accel des Treibers: Faktor Wert / 8, der Rest wird mitgenommen. Vorgabe 3 = 3/8.
    { "Mouse Sensitivity", maus_stufen, 16, 2, WHEN_LIVE, "mouse.sens", 0, 1, "input", 0, 0, "Mouse sensitivity" },
    { "Mouse Acceleration", maus_beschl, 2, 0, WHEN_LIVE, "mouse.accel", 0, 0, "input", 0, 0, "Mouse acceleration" },
    // Die Gehaeuseleiste (Lauf 26): Programme setzen sie ueber $CE80 (oder REST meridian.leds), oder sie zeigt den Pegel
    // des Tonmixes - SID-Sockel, ORGEL und MODs, alles, was man hoert.
    { "LED strip", leiste_arten, 3, 0, WHEN_LIVE, "meridian.leds_modus", 0, 0, 0, 0, 0, 0 },
    // Das Raster des MERIDIAN selbst (Lauf 32), im Reiter Video neben Picture und Scale, die nur die Ausgabe des Hosts
    // betreffen. Vorgabe PAL wie bisher. Am MiSTer ist es dieselbe Wahl im OSD (Video).
    { "Video standard", norm_arten, 2, 0, WHEN_LIVE, "meridian.norm", 0, 0, "video", 0, 0, 0 },
};

// Die Maus: TRX64Us Bibliothek schreibt Tasten, dX und dY in die Register der Huelle (mer_regs.v baut daraus das PS/2-Paket).
// Werte wie beim Amiga-Kern: 4000 sammeln, 127 je Paar, ein Paar je 2 ms.
static const MouseSinkSpec mer_maus = { MER_MAUS_DX, MER_MAUS_DY, MER_MAUS_BTN, 4000, 127, 2, MOUSE_COUNTERS };

extern const CoreDesc meridian_desc;
const CoreDesc meridian_desc = {
    { 'M', 'E', 'R', 'I' },
    "MERIDIAN 816",
    "MERIDIAN 816",
    "MERIDIAN",
    "meridian",
    "MERIDIAN Settings",
    1,
    0, 0,                                      // roms: das ROM steckt im Kern (HOF_BRAM)
    settings, 8,
    tasks, 6,
    filetypes, 5,
    0, 0,                                      // media
    // 640 x 480 (mer_pixw schreibt jede der 240 Zeilen zweimal) mal 2 = 1280 x 960, mittig auf 1920 x 1080
    { 640, 480, 2, 320, 60, MER_FB_ADDR, MER_FB_STRIDE_BYTES, 3, MER_FB_LATEST, MER_FRAME_SEQ, MER_FB_BASE, MER_FB_STRIDE },
    { MER_STATUS, MER_ST_HALT, 200 },          // PLATZHALTER: das Bit meldet die Anforderung, nicht den Halt
    mer_init, mer_release, 0, 20,
    "meridian.dienst", 10, true,               // service: die Auftraege von TRUHE, auch bei offenem Menue (die CPU laeuft dort weiter)
    0, 0,                                      // needs_program, program_ext
    mer_register,
    0, 0,                                      // caps
    false, false, 0, 0, 0, 0, 0, &mer_maus, 0, // ... mouse, fbwin
    0,                                         // type_op
    0,                                         // run_op
    0,                                         // cold_ram_bytes: das Chip-RAM liegt im DDR2, nicht im RAM-Fenster
};
