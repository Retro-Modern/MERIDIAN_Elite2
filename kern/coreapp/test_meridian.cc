// Die Kern-Anwendung des MERIDIAN (kern/coreapp/meridian.cc) gegen ein Modell des Registerblocks von
// kern/trx/meridian_e2.v und von BOTE (meridian/rtl/bote.sv). Die Zahlen stehen hier ausgeschrieben, nicht aus
// meridian_regs.h: verschiebt sich dort etwas gegen die Huelle, soll dieser Test es merken.
//
// Das Modell von BOTE haelt sich an das RTL: eine Abfrage der Folgenummer je 65536 Takte bei 24 MHz (2,73 ms),
// nach einem Reset wird die erste gelesene Folgenummer nur zur Kenntnis genommen, eine MER mit Laenge 0 oder
// falschem Kopf wird uebergangen, waehrend des Kopierens (hier 2 MB/s) fragt BOTE nicht.
#include <algorithm>
#include <string>
#include <vector>
#include "check.h"
#include "fakes.h"
#include "boot.h"
#include "cores.h"
#include "ops_glue.h"
#include "desc_check.h"
#include "settings.h"
#include "meridian_leiste.h"
#include "video.h"
#include "meridian_sid.h"

extern "C" void meridian_mausrad(int rasten);       // meridian.cc, ruft sonst usb_hid.cc
extern const CoreDesc meridian_desc;              // steht nach einbau.sh auch in cores.h
const CoreDesc *const core_table[] = { &meridian_desc, 0 };

// Was bei der LED-Schaltung wirklich ankommt: der Dekoder des Hosts (ultimate_sys.vhd; die Regel prueft sim/leds/dekoder.py gegen
// die Quelle) und die Register von kern/trx/bling_io.v. Ein Zugriff daneben trifft fremde Hardware (0x700: I2C der Platine).
extern void (*mer_led_spur)(uint32_t adr, uint8_t v);
static struct { uint8_t farbe[128][4]; uint8_t reg[5]; int daneben; } g_bling;
static void bling_modell(uint32_t adr, uint8_t v)
{
    uint32_t o = adr - 0x10100000u;
    if (o >= 0x600 && o <= 0x6FF) g_bling.farbe[(g_bling.reg[4] & 1) * 64 + ((o >> 2) & 63)][o & 3] = v;
    else if (o >= 0x900 && o <= 0x904) g_bling.reg[o - 0x900] = v;
    else g_bling.daneben++;
}

// wie kern/trx/mer_regs.v: der Kopf bis 0x09F gehoert Host und Anwendung (CAPS, IRQ, DDR_CAL)
#define T_STATUS      0x0A4
#define T_POLL_LO     0x0AC
#define T_POLL_HI     0x0AD
#define T_FB_LATEST   0x0C0
#define T_FRAME_SEQ   0x0C1
#define T_FB_BASE     0x0C4
#define T_FB_STRIDE   0x0C8
#define T_KEY_CODE    0x150
#define T_KEY_FLAGS   0x151
#define T_W_CHIP      0x00000000u
#define T_W_POST      0x02200000u
#define T_W_FB        0x02400000u
#define T_W_ZUSATZ    0x00000000u
#define T_POLL_US     2731u

typedef std::vector<uint8_t> Bytes;

struct Sendung { uint32_t lade, start, len; uint8_t flags; uint64_t us; };

// Der ioctl-Weg (mer_regs.v 0x140-0x142, 0x185, STATUS b3) und die Laufwerke (0x160-0x16C, 0x190, STATUS b4), wie sim/regs/tb_regs.v
// sie gegen das RTL prueft: die Quittung kommt erst ein paar Lesezugriffe nach dem Schreiben (mer_ioctl.v, die Stufen hin und
// zurueck, BOTE). Ein Wort, das kommt, bevor das vorige quittiert ist, zaehlt als verloren; b2 zuckt dazwischen auf 1 und 0,
// eine Anwendung, die darauf schaute statt auf b3, liefe zu frueh los.
struct LdModell {
    bool an = false, tgl = false, echo = false, offen = false;
    int bis_genommen = 0, warten = 0, img_bis = 0;
    bool img_tgl = false, img_echo = false;
    uint32_t next = 0, adr = 0, verloren = 0, worte = 0;
    uint16_t wort = 0;
    std::vector<uint8_t> datei;            // was BOTE seit dem letzten "Laden an" bekommen hat, an seiner Adresse
    uint8_t index = 0;
    int fertig_1 = 0, fertig_2 = 0;        // abgeschlossene Ladevorgaenge je Art
    bool tot = false;                      // BOTE nimmt nichts (Gegenprobe der Frist)
};

struct Anfrage { int u; bool schreiben; uint32_t lba; int n; };

struct MerIo : FakeIo {
    LdModell ld;
    bool modul_da = false;
    uint8_t misc6_alt = 0;
    uint32_t img_puls[3] = {}, img_size[3] = {};
    bool img_ro[3] = {};
    uint8_t sdbuf[16384] = {};
    uint32_t sd_addr = 0;
    int acks = 0;
    bool bote_an = true;                   // false: der Kern laeuft nicht (BOTE fragt nicht)
    bool bekannt = false;
    uint32_t folge_alt = 0;
    uint16_t polls = 0;
    uint64_t next_poll = T_POLL_US;
    std::vector<Sendung> got;
    std::vector<std::pair<uint16_t, uint8_t>> maus;   // Schreibzugriffe auf 0x188-0x18A, der Reihe nach
    MerIo()
    {
        ddr.assign(0x02700000u, 0);              // Fenster bis zum Ende der Rahmenpuffer (DDR2 0x03700000)
        regs[0] = 'M'; regs[1] = 'E'; regs[2] = 'R'; regs[3] = 'I';
    }
    void ld_schritt()
    {
        if (ld.offen && !ld.tot && --ld.bis_genommen <= 0) {
            ld.offen = false;
            ld.echo = ld.tgl;
            ld.warten = 2;
            if (ld.datei.size() < ld.adr + 2) ld.datei.resize(ld.adr + 2);
            ld.datei[ld.adr] = (uint8_t)ld.wort; ld.datei[ld.adr + 1] = (uint8_t)(ld.wort >> 8);
            ld.worte++;
        } else if (!ld.offen && ld.warten > 0) {
            ld.warten--;
        }
        if (ld.img_bis > 0 && --ld.img_bis == 0) ld.img_echo = ld.img_tgl;
        // b3 erst, wenn BOTE fertig ist; b2 zuckt waehrenddessen (nur Auskunft)
        bool q = ld.offen || ld.warten ? !ld.tgl : ld.tgl;
        regs[T_STATUS] = (uint8_t)((regs[T_STATUS] & 0x03) | ((ld.bis_genommen & 1) ? 0 : 0x04) | (q ? 0x08 : 0) | (ld.img_echo ? 0x10 : 0));
    }
    // Seite A von mer_regs (Lauf 26): die Leiste des Rechners ($CE80). Eigenes Feld, sonst fiele sie auf Seite 0 (0xFFF).
    // STATUS b0 GEAENDERT, b1 ECHO: die Quittung (Schreiben auf 0xA203) loescht b0 und schaltet b1 sofort um.
    uint8_t seite_a[0x1000] = {};
    int quittungen = 0, echo_in = 0, zu_frueh = 0, farbe_max = -1;
    void wr(uint32_t reg, uint8_t v)
    {
        if ((reg & 0xF000) == 0xA000) {
            log.push_back({reg, v, t});
            if ((reg & 0xFFF) == 0x203) { echo_in = 3; quittungen++; }
            return;
        }
        FakeIo::wr(reg, v);
    }
    void leiste(int len, int an, int hell) { seite_a[0x200] = (uint8_t)len; seite_a[0x201] = (uint8_t)an; seite_a[0x202] = (uint8_t)hell; seite_a[0x203] |= 1; }
    void led(int i, uint8_t r, uint8_t g, uint8_t b) { seite_a[4 * i] = r; seite_a[4 * i + 1] = g; seite_a[4 * i + 2] = b; seite_a[0x203] |= 1; }
    void pegel(uint16_t l, uint16_t r) { seite_a[0x204] = (uint8_t)l; seite_a[0x205] = (uint8_t)(l >> 8); seite_a[0x206] = (uint8_t)r; seite_a[0x207] = (uint8_t)(r >> 8); }
    uint8_t rd(uint32_t reg)
    {
        if ((reg & 0xF000) == 0xA000) {
            uint32_t o = reg & 0xFFF;
            if (o < 0x200 && (int)o > farbe_max) farbe_max = (int)o;
            if (o == 0x203 && echo_in && --echo_in == 0) seite_a[0x203] = (uint8_t)((seite_a[0x203] & ~1) ^ 2);   // wie mer_leds: erst nach einigen Takten
            else if (o < 0x203 && echo_in) zu_frueh++;                                                           // vor dem ECHO kopiert
            return seite_a[o];
        }
        reg &= 0xFFF;
        if (reg == T_STATUS) ld_schritt();
        if (reg == 0x166) { uint8_t v = sdbuf[sd_addr & 0x3FFF]; sd_addr++; return v; }
        return regs[reg];
    }
    void on_wr(uint32_t reg, uint8_t v)
    {
        reg &= 0xFFF;
        if (reg >= 0x188 && reg <= 0x18B) maus.push_back(std::make_pair((uint16_t)reg, v));
        if (reg == 0x1B0) sid_en.push_back(v);
        if (reg == 0x1B2) {                 // ein Auftrag an die SID-Bruecke: Art << 6 | Sockel << 5 | Register
            int art = v >> 6, so = (v >> 5) & 1;
            if (art == 0) sid_schr[so]++;
            if (art == 2 && sid_da) {       // erkennen: der nachgemachte Chip antwortet, der Umschalter wechselt
                regs[0x1B6] = sid_e1[so]; regs[0x1B7] = 2;
                if (so == 1 && sid_kipp && --sid_kipp == 0) regs[0x1B6] ^= 1;    // ein einzelner Ausreisser
                regs[0x1B4] ^= 0x04;
                sid_erk[so]++;
            }
        }
        if (reg == 0x141 && ld.an) {
            if (ld.offen) ld.verloren++;
            ld.tgl = !ld.tgl; ld.offen = true; ld.bis_genommen = 3;
            ld.wort = (uint16_t)(regs[0x140] | v << 8); ld.adr = ld.next; ld.next += 2;
        } else if (reg == 0x142) {
            bool war = ld.an;
            ld.an = v & 1;
            if (v & 2) ld.next = 0;
            if (ld.an && !war) { ld.datei.clear(); ld.index = regs[0x185]; }
            if (!ld.an && war) {           // dl_ende in bote.sv
                if (ld.index == 2) { modul_da = true; ld.fertig_2++; }
                if (ld.index == 1) ld.fertig_1++;
            }
        } else if (reg == 0x186) {
            if ((v & 2) && !(misc6_alt & 2)) modul_da = false;
            misc6_alt = v;
        } else if (reg == 0x164) {
            ld.img_tgl = !ld.img_tgl; ld.img_bis = 2;
            for (int u = 0; u < 3; u++) if (v & (1 << u)) {
                img_puls[u]++; img_size[u] = reg32_le(0x190); img_ro[u] = (regs[0x186] & 4) != 0;
            }
        } else if (reg == 0x160 || reg == 0x161) {
            sd_addr = regs[0x160] | (regs[0x161] & 0x3F) << 8;
        } else if (reg == 0x162) {
            sdbuf[sd_addr & 0x3FFF] = v; sd_addr++;
        } else if (reg == 0x163) {
            if (v) { regs[0x165] = 0; acks++; }        // TRUHE nimmt die Anfrage zurueck, sobald sie die Antwort sieht
        }
    }
    // die SID-Bruecke: sid_da = sie antwortet auf "erkennen"; sid_e1 = was der Chip im Sockel beim ersten Lesen liefert
    bool sid_da = false;
    uint8_t sid_e1[2] = { 0, 1 };
    int sid_schr[2] = { 0, 0 }, sid_erk[2] = { 0, 0 }, sid_kipp = 0;
    std::vector<uint8_t> sid_en;
    uint32_t reg32_le(uint32_t r) { return regs[r] | (regs[r + 1] << 8) | (regs[r + 2] << 16) | ((uint32_t)regs[r + 3] << 24); }
    // TRUHE stellt einen Auftrag (beim Schreiben steht der Puffer schon)
    void anfrage(const Anfrage &a)
    {
        regs[0x165] = (uint8_t)((a.schreiben ? 8 : 1) << a.u);
        for (int i = 0; i < 4; i++) regs[0x168 + i] = (uint8_t)(a.lba >> (8 * i));
        regs[0x16C] = (uint8_t)(a.n - 1);
    }
    uint32_t le32(uint32_t off) { return ddr[off] | (ddr[off + 1] << 8) | (ddr[off + 2] << 16) | ((uint32_t)ddr[off + 3] << 24); }
    void poll()
    {
        if (in_reset || !bote_an) {
            bekannt = false;               // bote.sv: reset loescht folge_bekannt
            next_poll += T_POLL_US;
            return;
        }
        polls++;
        regs[T_POLL_LO] = (uint8_t)polls; regs[T_POLL_HI] = (uint8_t)(polls >> 8);
        uint32_t f = le32(T_W_POST);
        uint64_t weiter = T_POLL_US;
        if (!bekannt) {
            bekannt = true;
            folge_alt = f;
        } else if (f != folge_alt && f != 0) {
            folge_alt = f;
            const uint8_t *k = &ddr[T_W_POST + 8];
            uint32_t len = k[12] | (k[13] << 8) | (k[14] << 16);
            if (!memcmp(k, "MER\x01", 4) && len) {
                uint32_t lade = k[4] | (k[5] << 8) | (k[6] << 16);
                for (uint32_t i = 0; i < len; i++) {
                    uint32_t x = (lade + i) & 0xFFFFFF;
                    ddr[x < 0x40000 ? T_W_CHIP + x : T_W_ZUSATZ + x] = ddr[T_W_POST + 24 + i];
                }
                got.push_back({ lade, (uint32_t)(k[8] | (k[9] << 8) | (k[10] << 16)), len, k[7], us });
                weiter += len / 2;         // 2 MB/s: kein Blick ins Postfach, solange kopiert wird
            }
        }
        next_poll += weiter;
    }
    void advance(uint32_t u)
    {
        uint64_t end = us + u;
        while (next_poll <= end) {
            us = next_poll;
            poll();
        }
        us = end;
        t = (uint32_t)(us / 1000);
    }
};

static Bytes mer(uint32_t lade, uint32_t start, uint8_t flags, const Bytes &daten)
{
    uint32_t n = (uint32_t)daten.size();
    Bytes v = { 'M', 'E', 'R', 1, (uint8_t)lade, (uint8_t)(lade >> 8), (uint8_t)(lade >> 16), flags,
                (uint8_t)start, (uint8_t)(start >> 8), (uint8_t)(start >> 16), 0,
                (uint8_t)n, (uint8_t)(n >> 8), (uint8_t)(n >> 16), (uint8_t)(n >> 24) };
    v.insert(v.end(), daten.begin(), daten.end());
    return v;
}

static Bytes muster(uint32_t n, int k)
{
    Bytes v(n);
    for (uint32_t i = 0; i < n; i++) v[i] = (uint8_t)(i * 13 + k * 71 + (i >> 9));
    return v;
}

struct Ui : BootUi {
    int n = 0;
    void message(const char *, const char *, bool) { }
    void clear() { }
    void tick() { if (++n > 300) { printf("FAIL boot_start wartet\n"); exit(1); } }
};

// der I2C-Baustein der SID-Sockel (ersetzt die schwache Fassung in meridian.cc): was geschrieben wurde
static std::vector<uint8_t> t_sid_strom;
static bool t_sid_i2c = true;
bool meridian_sid_strom(uint8_t wert)
{
    t_sid_strom.push_back(wert);
    return t_sid_i2c;
}

static bool t_uhr_da = false;
bool meridian_uhr_lesen(int *t)
{
    if (!t_uhr_da) return false;
    t[0] = 8; t[1] = 59; t[2] = 17; t[3] = 20; t[4] = 11; t[5] = 2026; t[6] = 5;
    return true;
}

struct Rig {
    MerIo io;
    FakeFs fs;
    PxRec px;
    CoreCtx c;
    Rig()
    {
        memset(&c, 0, sizeof(c));
        c.desc = &meridian_desc; c.io = &io; c.fs = &fs;
        Settings *st = new Settings(meridian_desc.settings, meridian_desc.nsettings, meridian_desc.store, &fs, "/sd/cores/meridian.cfg", 0);
        st->load();
        c.settings = st;
        c.video = new Video(meridian_desc.video, &px, &io);
    }
    bool boot()
    {
        Ui ui;
        BootResult r = boot_start(&c, &ui);
        return r == BOOT_RUNNING;
    }
    Bytes zus(uint32_t x, uint32_t n) { return Bytes(io.ddr.begin() + T_W_ZUSATZ + x, io.ddr.begin() + T_W_ZUSATZ + x + n); }
    Bytes chip(uint32_t x, uint32_t n) { return Bytes(io.ddr.begin() + T_W_CHIP + x, io.ddr.begin() + T_W_CHIP + x + n); }
};

static uint32_t reg32(MerIo &io, uint32_t r) { return io.regs[r] | (io.regs[r + 1] << 8) | (io.regs[r + 2] << 16) | ((uint32_t)io.regs[r + 3] << 24); }

int main()
{
    OpResult res;

    // ---- der Deskriptor besteht die Pruefung der Anwendung
    {
        const char *why = desc_check(&meridian_desc);
        CHECK(why == 0);
        if (why) printf("desc_check: %s\n", why);
    }

    // ---- der Start: Reset, Puffer angesagt (Abstand 1 MB: mer_pixw schreibt 640 x 480)
    {
        Rig r;
        CHECK(r.boot());
        CHECK_EQ(r.io.reset_releases, 1);
        CHECK(!r.io.in_reset);
        CHECK_EQ(reg32(r.io, T_FB_BASE), 0x03400000u);
        CHECK_EQ(reg32(r.io, T_FB_STRIDE), 0x00100000u);
    }

    // ---- eine Datei, die ins Postfach passt: ein Stueck, mit Autostart, unversehrt im ZUSATZ
    {
        Rig r;
        CHECK(r.boot());
        Bytes d = muster(300000, 1);
        r.fs.put("/sd/spiel.mer", mer(0x100000, 0x100010, 1, d));
        OpIn in = in_str("path", "/sd/spiel.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.got.size(), 1u);
        if (r.io.got.size() == 1) {
            CHECK_EQ(r.io.got[0].lade, 0x100000u);
            CHECK_EQ(r.io.got[0].start, 0x100010u);
            CHECK_EQ(r.io.got[0].flags, 1);
        }
        CHECK(r.zus(0x100000, 300000) == d);
        // die Anwendung kehrt erst zurueck, wenn BOTE fertig ist und wieder fragt
        CHECK(r.io.got.size() == 1 && r.io.us >= r.io.got[0].us + 150000);
    }

    // ---- groesser als ein Postfach: Stuecke von 0xF0000, nur das letzte startet; Chip-RAM und ZUSATZ in einer Sendung
    {
        Rig r;
        CHECK(r.boot());
        Bytes d = muster(2500000, 2);
        r.fs.put("/sd/gross.mer", mer(0x020000, 0x020000, 1, d));
        OpIn in = in_str("path", "/sd/gross.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.got.size(), 3u);
        if (r.io.got.size() == 3) {
            CHECK_EQ(r.io.got[0].lade, 0x020000u); CHECK_EQ(r.io.got[0].len, 0xF0000u); CHECK_EQ(r.io.got[0].flags, 0);
            CHECK_EQ(r.io.got[1].lade, 0x110000u); CHECK_EQ(r.io.got[1].flags, 0);
            CHECK_EQ(r.io.got[2].lade, 0x200000u); CHECK_EQ(r.io.got[2].len, 2500000u - 2 * 0xF0000u); CHECK_EQ(r.io.got[2].flags, 1);
        }
        CHECK(r.chip(0x020000, 0x20000) == Bytes(d.begin(), d.begin() + 0x20000));
        CHECK(r.zus(0x040000, 2500000 - 0x20000) == Bytes(d.begin() + 0x20000, d.end()));
    }

    // ---- dma.prg (der DMA-Dienst auf TCP 64): mode 0 laedt nur
    {
        Rig r;
        CHECK(r.boot());
        r.fs.put("/tmp/tcpdma.prg", mer(0x300000, 0x300000, 1, muster(5000, 3)));
        OpIn in[2] = { in_str("path", "/tmp/tcpdma.prg"), in_int("mode", 0) };
        CHECK_EQ(ops_call(&r.c, "dma.prg", in, 2, &res), OPE_OK);
        CHECK(r.io.got.size() == 1 && r.io.got[0].flags == 0);
        in[1] = in_int("mode", 1);
        CHECK_EQ(ops_call(&r.c, "dma.prg", in, 2, &res), OPE_OK);
        CHECK(r.io.got.size() == 2 && r.io.got[1].flags == 1);
    }

    // ---- gleich nach dem Reset: BOTE verschluckt die erste Folgenummer - die Sendung kommt trotzdem an
    {
        Rig r;
        CHECK(r.boot());
        r.io.mode_reset(true);
        r.io.delay_ms(10);
        r.io.mode_reset(false);
        r.fs.put("/sd/a.mer", mer(0x050000, 0x050000, 0, muster(100, 4)));
        OpIn in = in_str("path", "/sd/a.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.got.size(), 1u);
        CHECK(r.zus(0x050000, 100) == muster(100, 4));
    }

    // ---- BOTE fragt nicht (Kern im Reset): die Anwendung sagt es und schreibt keine Folgenummer
    {
        Rig r;
        CHECK(r.boot());
        r.io.bote_an = false;
        r.fs.put("/sd/a.mer", mer(0x050000, 0x050000, 1, muster(100, 5)));
        OpIn in = in_str("path", "/sd/a.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_FAILED);
        CHECK(strstr(res.msg, "BOTE fragt") != 0);
        CHECK_EQ(r.io.le32(T_W_POST), 0u);
        r.io.bote_an = true;                       // spaeter laeuft er wieder: jetzt geht es
        CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.got.size(), 1u);
    }

    // ---- was keine MER ist oder nicht passt, wird abgelehnt
    {
        Rig r;
        CHECK(r.boot());
        r.fs.put("/sd/roh.bin", muster(100, 6));
        Bytes kurz = mer(0x050000, 0x050000, 1, muster(100, 7));
        kurz.resize(kurz.size() - 1);
        r.fs.put("/sd/kurz.mer", kurz);
        r.fs.put("/sd/leer.mer", mer(0x050000, 0x050000, 1, Bytes()));
        r.fs.put("/sd/rom.mer", mer(0xFEFF00, 0xFEFF00, 1, muster(0x200, 8)));
        const char *p[] = { "/sd/roh.bin", "/sd/kurz.mer", "/sd/leer.mer", "/sd/rom.mer", "/sd/fehlt.mer" };
        for (const char *x : p) {
            OpIn in = in_str("path", x);
            CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_FAILED);
        }
        CHECK_EQ(r.io.got.size(), 0u);
        CHECK_EQ(r.io.le32(T_W_POST), 0u);
    }

    // ---- Speicher: lesen direkt aus dem DDR2, schreiben in den Speicher der CPU ueber BOTE (ohne Autostart)
    {
        Rig r;
        CHECK(r.boot());
        for (uint32_t i = 0; i < 16; i++) {
            r.io.ddr[T_W_CHIP + 0x1000 + i] = (uint8_t)(0xA0 + i);
            r.io.ddr[T_W_ZUSATZ + 0x123456 + i] = (uint8_t)(0x50 + i);
            r.io.ddr[T_W_FB + 0x100000 + i] = (uint8_t)(0x30 + i);
        }
        OpIn rd[2] = { in_int("address", 0x1000), in_int("length", 16) };
        CHECK_EQ(ops_call(&r.c, "machine.read_mem", rd, 2, &res), OPE_OK);
        CHECK(res.ndata == 16 && res.data[0] == 0xA0 && res.data[15] == 0xAF);
        rd[0] = in_int("address", 0x123456);
        CHECK_EQ(ops_call(&r.c, "machine.read_mem", rd, 2, &res), OPE_OK);
        CHECK(res.ndata == 16 && res.data[0] == 0x50 && res.data[15] == 0x5F);
        rd[0] = in_int("address", 0x1100000);              // Rahmenpuffer 1
        CHECK_EQ(ops_call(&r.c, "machine.read_mem", rd, 2, &res), OPE_OK);
        CHECK(res.ndata == 16 && res.data[0] == 0x30 && res.data[15] == 0x3F);
        rd[0] = in_int("address", 0x03FFF8);               // ueber das Ende des Chip-RAM
        CHECK_EQ(ops_call(&r.c, "machine.read_mem", rd, 2, &res), OPE_ARG);

        OpIn wr[2] = { in_int("address", 0x000300), in_str("data", "DEADBEEF") };
        CHECK_EQ(ops_call(&r.c, "machine.write_mem", wr, 2, &res), OPE_OK);
        CHECK(r.io.got.size() == 1 && r.io.got[0].flags == 0 && r.io.got[0].lade == 0x300 && r.io.got[0].len == 4);
        CHECK(r.chip(0x300, 4) == Bytes({ 0xDE, 0xAD, 0xBE, 0xEF }));
        wr[0] = in_int("address", 0x1380000); wr[1] = in_str("data", "0102");   // DRAHT-Fenster: direkt
        CHECK_EQ(ops_call(&r.c, "machine.write_mem", wr, 2, &res), OPE_OK);
        CHECK_EQ(r.io.got.size(), 1u);
        CHECK(r.io.ddr[T_W_POST + 0x80000] == 1 && r.io.ddr[T_W_POST + 0x80001] == 2);
        wr[0] = in_int("address", 0x300); wr[1] = in_str("data", "ABC");
        CHECK_EQ(ops_call(&r.c, "machine.write_mem", wr, 2, &res), OPE_ARG);
    }

    // ---- Tasten: meridian.keys reiht nur ein, der Dienst gibt aus: Code, dann Flags mit umgeschaltetem b2, eines je 20 ms;
    // b7 ist eine Pause; im Halt geht nichts hinaus; eine volle Warteschlange lehnt ab, ohne etwas zu nehmen
    {
        Rig r;
        CHECK(r.boot());
        r.io.log.clear();
        auto tasten = [&]() {
            std::vector<std::pair<uint32_t, uint8_t>> w;
            for (auto &x : r.io.log) if (x.reg == T_KEY_CODE || x.reg == T_KEY_FLAGS) w.push_back({ x.reg, x.v });
            return w;
        };
        auto dienst = [&](int mal) {
            for (int k = 0; k < mal; k++) {
                r.io.delay_ms(10);          // nicht t += 10: die Attrappe rechnet t aus ihren Mikrosekunden neu, sobald jemand wartet
                CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
            }
        };
        dienst(2);                                          // der erste Aufruf richtet einmal die SID-Sockel ein (einige ms)
        r.io.log.clear();
        uint32_t t0 = r.io.t;
        OpIn in = in_str("events", "12021C021C001200");    // Umschalt, A, A los, Umschalt los
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.t, t0);                               // die Operation wartet nicht mehr (sie haelt die Sperre des Kerns)
        CHECK_EQ(tasten().size(), 0u);
        dienst(1);
        CHECK_EQ(tasten().size(), 2u);                      // das erste sofort
        dienst(1);
        CHECK_EQ(tasten().size(), 2u);                      // 10 ms spaeter noch nicht das zweite
        dienst(1);
        CHECK_EQ(tasten().size(), 4u);
        dienst(10);
        auto w = tasten();
        CHECK_EQ(w.size(), 8u);
        if (w.size() == 8) {
            CHECK(w[0].first == T_KEY_CODE && w[0].second == 0x12 && w[1].first == T_KEY_FLAGS && w[1].second == 0x06);
            CHECK(w[2].second == 0x1C && w[3].second == 0x02);
            CHECK(w[4].second == 0x1C && w[5].second == 0x04);
            CHECK(w[6].second == 0x12 && w[7].second == 0x00);
        }
        // Pause: das Ereignis danach kommt erst nach 500 ms
        r.io.log.clear();
        in = in_str("events", "00801C02");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_OK);
        dienst(49);
        CHECK_EQ(tasten().size(), 0u);
        dienst(3);
        CHECK_EQ(tasten().size(), 2u);
        // im Halt (Menue offen) bleibt alles liegen
        r.io.log.clear();
        in = in_str("events", "1C00");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_OK);
        r.c.frozen = true;
        dienst(10);
        CHECK_EQ(tasten().size(), 0u);
        r.c.frozen = false;
        dienst(3);
        CHECK_EQ(tasten().size(), 2u);
        // voll: 256 Ereignisse haben Platz, das naechste Stueck wird ganz abgelehnt
        r.io.log.clear();
        std::string voll;
        for (int k = 0; k < 63; k++) voll += "1C02";
        in = in_str("events", voll.c_str());
        for (int k = 0; k < 4; k++) CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_OK);     // 252
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_FAILED);
        in = in_str("events", "1C021C001C021C00");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_OK);                                 // 256
        in = in_str("events", "1C02");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_FAILED);
        dienst(600);
        CHECK_EQ(tasten().size(), 512u);                    // alle 256, keins doppelt, keins verloren
        in = in_str("events", "1C0");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_ARG);
        in = in_str("events", "1CXX");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_ARG);
    }

    // ---- Uhr: sobald die Anwendung eine Zeit hat, gehen einmal sieben BCD-Bytes an den Rechner, der Wochentag zuletzt
    {
        Rig r;
        CHECK(r.boot());
        r.io.log.clear();
        auto uhr = [&]() {
            std::vector<std::pair<uint32_t, uint8_t>> w;
            for (auto &x : r.io.log) if (x.reg >= 0x1A0 && x.reg <= 0x1A6) w.push_back({ x.reg, x.v });
            return w;
        };
        t_uhr_da = false;
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(uhr().size(), 0u);                         // noch keine Zeit: nichts, und spaeter wieder versuchen
        CHECK_EQ(ops_call(&r.c, "meridian.uhr", 0, 0, &res), OPE_FAILED);
        t_uhr_da = true;                                    // Freitag, 20.11.2026, 17:59:08
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        auto w = uhr();
        CHECK_EQ(w.size(), 7u);
        if (w.size() == 7) {
            const uint8_t soll[7] = { 0x08, 0x59, 0x17, 0x20, 0x11, 0x26, 0x05 };
            for (int k = 0; k < 7; k++) {
                CHECK_EQ(w[k].first, (uint32_t)(0x1A0 + k));
                CHECK_EQ(w[k].second, soll[k]);
            }
        }
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(uhr().size(), 7u);                         // nur einmal: danach zaehlt der Rechner selbst
        CHECK_EQ(ops_call(&r.c, "meridian.uhr", 0, 0, &res), OPE_OK);
        CHECK_EQ(uhr().size(), 14u);                        // von Hand geht es wieder
    }

    // ---- SID-Sockel: die Regeln (meridian_sid.h) und der Ablauf (aus, erkennen, dann erst Strom, dann Bus und Ton)
    {
        uint8_t p[32];
        auto runden = [&](uint8_t e1, uint8_t e2) { for (int i = 0; i < 16; i++) { p[i] = e1; p[16 + i] = e2; } };
        runden(0, 2); CHECK_EQ(mer_sid_typ(p), MER_SID_8580);
        runden(1, 2); CHECK_EQ(mer_sid_typ(p), MER_SID_6581);
        runden(0xFF, 0xFF); CHECK_EQ(mer_sid_typ(p), MER_SID_KEINER);   // leerer Sockel
        runden(1, 3); CHECK_EQ(mer_sid_typ(p), MER_SID_KEINER);
        runden(2, 2); CHECK_EQ(mer_sid_typ(p), MER_SID_KEINER);
        runden(0, 2); p[9] = 1; CHECK_EQ(mer_sid_typ(p), MER_SID_KEINER);        // eine Runde weicht ab: nichts
        runden(1, 2); p[16 + 12] = 3; CHECK_EQ(mer_sid_typ(p), MER_SID_KEINER);
        runden(0, 2); p[0] = 7; p[16] = 9; CHECK_EQ(mer_sid_typ(p), MER_SID_8580);   // Runde 0 zaehlt nicht (wie bei Gideon)
        // drei Durchgaenge: nur einstimmig
        int a[3] = { 1, 1, 1 }; CHECK_EQ(mer_sid_einig(a), MER_SID_6581);
        int b[3] = { 2, 2, 2 }; CHECK_EQ(mer_sid_einig(b), MER_SID_8580);
        int w[3] = { 1, 2, 1 }; CHECK_EQ(mer_sid_einig(w), MER_SID_KEINER);       // ein Widerspruch: nichts (nicht "der erste Treffer")
        int l[3] = { 1, 1, 0 }; CHECK_EQ(mer_sid_einig(l), MER_SID_KEINER);       // ein Aussetzer: nichts
        int n[3] = { 0, 0, 0 }; CHECK_EQ(mer_sid_einig(n), MER_SID_KEINER);
        // Die hoehere Spannung (Bit 0) gibt es in genau einem Fall: 6581 erkannt, Einstellung Auto UND von Hand freigegeben
        for (int typ = 0; typ < 3; typ++) {
            for (int modus = 0; modus < 2; modus++) {
                for (int frei = 0; frei < 2; frei++) {
                    uint8_t h = mer_sid_halbbyte(typ, modus, frei != 0);
                    bool hoch = typ == MER_SID_6581 && modus == MER_SID_AUTO && frei;
                    CHECK_EQ((h & 1) != 0, hoch);
                    CHECK_EQ(h, hoch ? 0xF : (typ == MER_SID_8580 && modus == MER_SID_AUTO) ? 0x2 : 0x0);
                }
            }
        }
        CHECK_EQ(mer_sid_halbbyte(MER_SID_6581, 2, true), 0);       // ein unbekannter Wert der Einstellung ist nicht "Auto"
    }
    {
        // Die Bruecke antwortet nicht (alter Bitstrom, Waechter): nichts erkannt, der Baustein bekommt nur "aus"
        Rig r;
        CHECK(r.boot());
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);       // (das Einrichten vom Start)
        t_sid_strom.clear();
        CHECK_EQ(ops_call(&r.c, "meridian.sid_neu", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.size(), 0u);               // die Operation selbst schaltet nichts: das tut der Dienst
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.size(), 1u);
        if (t_sid_strom.size() == 1) CHECK_EQ(t_sid_strom[0], 0x00);
        CHECK_EQ(r.io.regs[0x1B0], 0x00);
        OpIn so = in_int("socket", 2);
        CHECK_EQ(ops_call(&r.c, "meridian.sid_12v", &so, 1, &res), OPE_FAILED);    // nichts erkannt: keine Freigabe
    }
    {
        // 8580 in Sockel 1, 6581 in Sockel 2, beide "Auto": Sockel 1 an (2), Sockel 2 bleibt aus
        Rig r;
        CHECK(r.boot());
        r.io.sid_da = true;
        t_sid_strom.clear();
        CHECK_EQ(ops_call(&r.c, "meridian.sid_neu", 0, 0, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(r.io.sid_erk[0], 48); CHECK_EQ(r.io.sid_erk[1], 48);            // drei Durchgaenge zu 16 Runden
        CHECK_EQ(t_sid_strom.size(), 2u);
        if (t_sid_strom.size() == 2) { CHECK_EQ(t_sid_strom[0], 0x00); CHECK_EQ(t_sid_strom[1], 0x02); }   // erst aus, dann 2
        CHECK_EQ(r.io.regs[0x1B0], 0x11);               // Sockel 1 am Bus und sein Ton
        // der Ton war aus, solange erkannt und geschaltet wurde, und kam zuletzt
        CHECK(r.io.sid_en.size() >= 3);
        if (r.io.sid_en.size() >= 3) {
            CHECK_EQ(r.io.sid_en.back(), 0x11);
            size_t ab = r.io.sid_en.size() - 4;         // dieses Einrichten: 0, Maske, an, an mit Ton
            CHECK_EQ(r.io.sid_en[ab], 0x00);
            for (size_t k = ab; k + 1 < r.io.sid_en.size(); k++) CHECK_EQ(r.io.sid_en[k] & 0x30, 0);
        }
        // der Dienst richtet nur einmal ein; dieselbe Einstellung noch einmal (ein Reset traegt sie neu ein) tut nichts
        size_t vor = t_sid_strom.size();
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        OpIn in = in_int("value", MER_SID_AUTO);
        CHECK_EQ(ops_call(&r.c, "meridian.sid1", &in, 1, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.size(), vor);
        // Sockel 1 (8580) laesst sich nicht fuer die hoehere Spannung freigeben
        OpIn so = in_int("socket", 1);
        CHECK_EQ(ops_call(&r.c, "meridian.sid_12v", &so, 1, &res), OPE_FAILED);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.size(), vor);
        // Sockel 2 von Hand freigeben: neu erkannt, dann die hoehere Spannung - nur dort
        so = in_int("socket", 2);
        CHECK_EQ(ops_call(&r.c, "meridian.sid_12v", &so, 1, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.back(), 0xF2);
        CHECK_EQ(t_sid_strom[t_sid_strom.size() - 2], 0x00);        // davor war alles aus
        CHECK_EQ(r.io.regs[0x1B0], 0x33);
        // die Freigabe ist keine Einstellung: jedes weitere Einrichten nimmt sie wieder weg
        CHECK_EQ(ops_call(&r.c, "meridian.sid_neu", 0, 0, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.back(), 0x02);
        CHECK_EQ(r.io.regs[0x1B0], 0x11);
        // freigegeben, aber der Chip ist inzwischen ein anderer (liest sich als 8580): keine hoehere Spannung
        CHECK_EQ(ops_call(&r.c, "meridian.sid_12v", &so, 1, &res), OPE_OK);
        r.io.sid_e1[1] = 0;
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.back(), 0x22);
        r.io.sid_e1[1] = 1;
        // freigegeben, aber ein Durchgang der Erkennung weicht ab: Sockel 2 bleibt ganz aus
        CHECK_EQ(ops_call(&r.c, "meridian.sid_neu", 0, 0, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.sid_12v", &so, 1, &res), OPE_OK);
        r.io.sid_kipp = 40;                              // der 40. Erkennen-Auftrag an Sockel 2 liefert den anderen Wert
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.back(), 0x02);
        // "Off": der Sockel geht vom Strom und vom Bus und wird gar nicht erst erkannt
        in = in_int("value", MER_SID_AUS);
        int e2 = r.io.sid_erk[1];
        CHECK_EQ(ops_call(&r.c, "meridian.sid2", &in, 1, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.back(), 0x02);
        CHECK_EQ(r.io.regs[0x1B0], 0x11);
        CHECK_EQ(r.io.sid_erk[1], e2);
        for (size_t k = r.io.sid_en.size() - 4; k < r.io.sid_en.size(); k++) CHECK_EQ(r.io.sid_en[k] & 0x22, 0);
        // der Baustein antwortet nicht mehr: nichts am Bus, der Zustand sagt "unbekannt", und der Dienst versucht weiter auszuschalten
        t_sid_i2c = false;
        CHECK_EQ(ops_call(&r.c, "meridian.sid_neu", 0, 0, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(r.io.regs[0x1B0], 0x00);
        const char *z = ops_state(&r.c, "meridian.sid");
        CHECK(z && strstr(z, "strom=02?"));
        vor = t_sid_strom.size();
        r.io.delay_ms(1100);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK(t_sid_strom.size() > vor);
        CHECK_EQ(t_sid_strom.back(), 0x00);
        t_sid_i2c = true;
        r.io.delay_ms(1100);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        z = ops_state(&r.c, "meridian.sid");
        CHECK(z && strstr(z, "strom=00 "));
    }
    {
        // vertauscht bestueckt (6581 in Sockel 1): Sockel 1 bleibt aus, Sockel 2 geht an
        Rig r;
        CHECK(r.boot());
        r.io.sid_da = true; r.io.sid_e1[0] = 1; r.io.sid_e1[1] = 0;
        t_sid_strom.clear();
        CHECK_EQ(ops_call(&r.c, "meridian.sid_neu", 0, 0, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.back(), 0x20);
        CHECK_EQ(r.io.regs[0x1B0], 0x22);
        // ein Reset des Rechners loescht die Register des laufenden SID (sonst bliebe ein Ton stehen), schaltet aber nichts
        size_t vor = t_sid_strom.size();
        int s2 = r.io.sid_schr[1];
        CHECK_EQ(ops_call(&r.c, "machine.cold_reset", 0, 0, &res), OPE_OK);
        CHECK_EQ(r.io.sid_schr[1] - s2, 25);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ(t_sid_strom.size(), vor);
    }

    // ---- der Kopf des Blocks gehoert Host und Anwendung: die Anwendung schreibt dort nur IRQ_EN und IRQ_CAUSE
    // (bis zum 20.11.2026 lagen Steuerung und Taste darin, und das Menue haette ueber Seite 6 hineingeschrieben)
    {
        Rig r;
        OpResult res;
        CHECK(r.boot());
        r.fs.put("/sd/k.mer", mer(0x050000, 0x050000, 1, muster(100, 9)));
        OpIn in = in_str("path", "/sd/k.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.send", &in, 1, &res), OPE_OK);
        in = in_str("events", "1C02");
        CHECK_EQ(ops_call(&r.c, "meridian.keys", &in, 1, &res), OPE_OK);
        r.io.delay_ms(10);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        int kopf = 0, unsere = 0;
        for (auto &w : r.io.log) {
            if (w.reg < 0x0A0 && w.reg != 0x010 && w.reg != 0x014) kopf++;
            if (w.reg >= 0x0A0) unsere++;
        }
        CHECK_EQ(kopf, 0);
        CHECK(unsere > 0);
    }

    // ---- LED-Leiste (Lauf 26): die Farbe wird gleich hell, aber ueber das 5-Bit-Feld gedimmt
    {
        uint8_t f[3] = { 0x40, 0x20, 0x00 };
        int h = leiste_normal(f, 31);                // hellster Kanal 0x40 bei voller Helligkeit: h = 8 (7,8), Rot genau 255
        CHECK_EQ(h, 8); CHECK_EQ(f[0], 255); CHECK_EQ(f[1], 128); CHECK_EQ(f[2], 0);
        uint8_t w[3] = { 3, 3, 3 };
        CHECK_EQ(leiste_normal(w, 31), 1); CHECK_EQ(w[0], 255);                          // sehr dunkel: h = 1, nicht 0
        uint8_t v[3] = { 255, 255, 0 };
        CHECK_EQ(leiste_normal(v, 6), 6); CHECK_EQ(v[0], 255); CHECK_EQ(v[1], 255);     // volle Farbe: nur das Feld
        uint8_t d[3] = { 0, 0, 0 };
        CHECK_EQ(leiste_normal(d, 31), 0); CHECK_EQ(d[0], 0);
        uint8_t z[3] = { 200, 0, 0 };
        CHECK_EQ(leiste_normal(z, 0), 0); CHECK_EQ(z[0], 0);                             // Helligkeit 0: dunkel
        // ueber alle Farben und Helligkeiten: der hellste Kanal immer 255 (keine PWM), und die Lichtmenge (Kanal * h) weicht
        // hoechstens um eine halbe Stufe des Feldes ab (255 / 2 je Kanalwert) - h = 1 als Untergrenze ausgenommen
        int schlecht = 0, nicht255 = 0;
        for (int hell = 1; hell <= 31; hell += 3)
            for (int r = 0; r < 256; r += 5) {
                uint8_t c3[3] = { (uint8_t)r, (uint8_t)(r / 3), (uint8_t)(255 - r) };
                uint8_t o3[3] = { c3[0], c3[1], c3[2] };
                int hh = leiste_normal(c3, hell);
                int m = c3[0] > c3[1] ? c3[0] : c3[1]; m = m > c3[2] ? m : c3[2];
                if (hh && m != 255) nicht255++;
                for (int k = 0; k < 3 && hh > 1; k++) {
                    int soll = o3[k] * hell, ist = c3[k] * hh;
                    if (ist - soll > 128 + hh || soll - ist > 128 + hh) schlecht++;
                }
            }
        CHECK_EQ(schlecht, 0);
        CHECK_EQ(nicht255, 0);
        // Pegel: Vollausschlag fuellt die Haelfte, Stille nichts, -42 dB und weniger nichts, 6 dB weniger knapp zwei LEDs weniger
        CHECK_EQ(pegel_viertel(0xFFFF, 12), 48);
        CHECK_EQ(pegel_viertel(0, 12), 0);
        CHECK_EQ(pegel_viertel(0x0001, 12), 0);
        int voll = pegel_viertel(0xFFFF, 12), halb = pegel_viertel(0x7FFF, 12);
        CHECK(voll - halb >= 6 && voll - halb <= 8);                 // 6 dB bei 3,5 dB je LED
        CHECK_EQ(pegel_viertel(0xFFFF, 64), 256);                    // eine lange Leiste wird auch voll
        CHECK(pegel_viertel(0x7FFF, 64) > 200 && pegel_viertel(0x7FFF, 64) < 230);
    }

    // ---- die Tastatur des C64 Ultimate: kein Helligkeitsfeld, die Farbe selbst wird gedimmt (25.12.2026)
    {
        uint8_t f[3] = { 0x40, 0x20, 0x00 };
        CHECK_EQ(leiste_tastatur(f, 31), 31); CHECK_EQ(f[0], 0x40); CHECK_EQ(f[1], 0x20); CHECK_EQ(f[2], 0);   // volle Helligkeit: unveraendert
        uint8_t w[3] = { 255, 128, 1 };
        CHECK_EQ(leiste_tastatur(w, 16), 31); CHECK_EQ(w[0], 132); CHECK_EQ(w[1], 66); CHECK_EQ(w[2], 1);
        uint8_t z[3] = { 255, 255, 255 };
        CHECK_EQ(leiste_tastatur(z, 0), 0); CHECK_EQ(z[0], 0);
        int schlecht = 0;
        for (int hell = 0; hell <= 31; hell++)
            for (int v = 0; v < 256; v++) {
                uint8_t c3[3] = { (uint8_t)v, 0, 0 };
                leiste_tastatur(c3, hell);
                int d = c3[0] * 62 - v * hell * 2;
                if (d > 31 || d < -31) schlecht++;
            }
        CHECK_EQ(schlecht, 0);
    }

    // ---- 70 LEDs ueber die Seite $CE80 (Tastatur des C64 Ultimate) und die Grenzen der Laenge
    {
        Rig r;
        CHECK(r.boot());
        auto dienst = [&]() { ops_call(&r.c, "meridian.dienst", 0, 0, &res); };
        // jede Laenge 1..128: die letzte LED traegt ihre eigene Farbe (also wird jede LED einmal geprueft), nichts dahinter wird gelesen
        for (int i = 0; i < 128; i++) r.io.led(i, (uint8_t)(i + 1), (uint8_t)(0x80 + i), (uint8_t)(0xF0 - i));
        int falsch = 0, zu_weit = 0, dunkel = 0, daneben = 0;
        for (int n = 1; n <= 128; n++) {
            memset(&g_bling, 0, sizeof(g_bling));
            mer_led_spur = bling_modell;
            r.io.farbe_max = -1;
            r.io.leiste(n, 1, 31);
            dienst();
            char soll[40];
            snprintf(soll, sizeof(soll), "len=%d ", n);
            const char *t = ops_state(&r.c, "meridian.leiste");
            if (!t || !strstr(t, soll)) falsch++;
            snprintf(soll, sizeof(soll), " letzte=%02X%02X%02X", n, (0x80 + n - 1) & 255, (0xF0 - (n - 1)) & 255);
            if (!t || !strstr(t, soll)) falsch++;
            if (r.io.farbe_max != 4 * (n - 1) + 2) zu_weit++;
            // jede LED kommt in der Schaltung an, mit ihrer eigenen Farbe, und keine dahinter
            for (int i = 0; i < 128; i++) {
                uint8_t f[3] = { (uint8_t)(i + 1), (uint8_t)(0x80 + i), (uint8_t)(0xF0 - i) };
                int h = leiste_normal(f, 31);
                if (i >= n) { f[0] = f[1] = f[2] = 0; h = 0; }
                if (memcmp(g_bling.farbe[i], f, 3) || g_bling.farbe[i][3] != h) dunkel++;
            }
            if (g_bling.reg[0] != (n & 127) || g_bling.reg[1] != 1 || g_bling.reg[3] != 2) dunkel++;
            daneben += g_bling.daneben;
        }
        CHECK_EQ(falsch, 0);
        CHECK_EQ(zu_weit, 0);
        CHECK_EQ(dunkel, 0);
        CHECK_EQ(daneben, 0);                        // nie auf fremde Hardware
        mer_led_spur = 0;
        CHECK_EQ(r.io.zu_frueh, 0);
    }

    // ---- Leiste im Dienst (Gegenpruefung 21.11.2026, Runde 2): kopieren nur nach GEAENDERT, senden nur bei einer Aenderung,
    // die Pins nach 25 ms wieder still, der Pegel mit fester Laenge und Hysterese, bei offenem Menue dunkel
    {
        Rig r;
        CHECK(r.boot());
        std::string z;
        auto dienst = [&]() { ops_call(&r.c, "meridian.dienst", 0, 0, &res); };
        auto zustand = [&]() { const char *t = ops_state(&r.c, "meridian.leiste"); return std::string(t ? t : ""); };
        auto zahl = [&](const char *was) { std::string t = zustand(); size_t p = t.find(was); return p == std::string::npos ? -1 : atoi(t.c_str() + p + strlen(was)); };
        auto rechts = [&]() { std::string t = zustand(); size_t p = t.find("vu="); p = p == std::string::npos ? p : t.find('/', p); return p == std::string::npos ? -1 : atoi(t.c_str() + p + 1); };
        // nach dem Start: dunkel geschaltet und nicht mehr getrieben
        CHECK_EQ(zahl("treiben="), 0);
        int g0 = zahl("gesendet=");
        // ein Programm schreibt eine Leiste
        r.io.leiste(24, 1, 31); r.io.led(0, 0x40, 0x20, 0x00); r.io.led(12, 0, 0, 0xFF);
        dienst();
        CHECK_EQ(r.io.seite_a[0x203] & 1, 0);                        // quittiert
        CHECK_EQ(zahl("gesendet="), g0 + 1);
        CHECK_EQ(zahl("treiben="), 1);
        z = zustand(); CHECK(z.find("led0=402000") != std::string::npos); CHECK(z.find("led12=0000FF") != std::string::npos);
        CHECK(z.find("len=24 ctl=1 hell=31") != std::string::npos);
        // ohne Aenderung: keine Quittung, nichts gesendet; nach 30 ms still
        int q0 = r.io.quittungen;
        dienst(); CHECK_EQ(r.io.quittungen, q0); CHECK_EQ(zahl("gesendet="), g0 + 1);
        r.io.advance(30000); dienst();
        CHECK_EQ(zahl("treiben="), 0);
        // dasselbe noch einmal geschrieben (ein Programm, das jedes Bild die Leiste setzt): kopiert, aber nicht gesendet
        r.io.led(0, 0x40, 0x20, 0x00);
        dienst(); CHECK_EQ(r.io.quittungen, q0 + 1); CHECK_EQ(zahl("gesendet="), g0 + 1); CHECK_EQ(zahl("treiben="), 0);
        // eine echte Aenderung: gesendet
        r.io.led(0, 0x41, 0x20, 0x00);
        dienst(); CHECK_EQ(zahl("gesendet="), g0 + 2); CHECK_EQ(zahl("treiben="), 1);
        r.io.advance(30000); dienst(); CHECK_EQ(zahl("treiben="), 0);

        CHECK_EQ(r.io.zu_frueh, 0);                                  // nie vor dem ECHO kopiert
        // Pegelmodus: die Laenge (hier 5) und die Helligkeit (hier 0) des Programms zaehlen nicht
        r.io.leiste(5, 1, 0);
        OpIn mod1 = in_int("value", 1);
        CHECK_EQ(ops_call(&r.c, "meridian.leds_modus", &mod1, 1, &res), OPE_OK);
        r.io.pegel(0xFFFF, 0);
        r.io.advance(25000); dienst();
        z = zustand(); CHECK(z.find("modus=1") != std::string::npos); CHECK(z.find("len=24") != std::string::npos);
        CHECK(z.find("hell=31") != std::string::npos);
        OpIn rest[2] = { in_int("start", 0), in_str("colors", "FF0000") };
        CHECK_EQ(ops_call(&r.c, "meridian.leds", rest, 2, &res), OPE_FAILED);   // REST sagt, dass es nicht wirkt
        CHECK_EQ(zahl("vu="), 12);                                   // links voll, rechts nichts
        int g1 = zahl("gesendet=");
        // gleichbleibender Ton: kein neues Bild, die Pins werden still
        for (int k = 0; k < 5; k++) { r.io.advance(20000); dienst(); }
        CHECK_EQ(zahl("gesendet="), g1); CHECK_EQ(zahl("treiben="), 0);
        // ein Ton genau an einer LED-Grenze, der um ein Viertel schwankt: die Hysterese haelt die Zahl
        int pv = 0; uint16_t grenze = 0;
        for (uint32_t v = 0x0800; v < 0xFFFF; v += 0x40) if (pegel_viertel((uint16_t)v, 12) % 4 == 0 && pegel_viertel((uint16_t)v, 12) > 8) { grenze = (uint16_t)v; pv = pegel_viertel((uint16_t)v, 12); break; }
        CHECK(grenze != 0);
        uint16_t drunter = grenze;
        while (drunter > 0 && pegel_viertel(drunter, 12) >= pv) drunter -= 8;
        r.io.pegel(0, grenze);
        for (int k = 0; k < 40; k++) { r.io.advance(20000); dienst(); }   // erst einmal ankommen (die Anzeige faellt langsam)
        int an0 = rechts();
        CHECK(an0 > 0);
        int g2 = zahl("gesendet=");
        for (int k = 0; k < 20; k++) { r.io.pegel(0, (k & 1) ? drunter : grenze); r.io.advance(20000); dienst(); }
        CHECK_EQ(zahl("gesendet="), g2);
        CHECK_EQ(rechts(), an0);
        // offenes Menue: die Anzeige faellt auf nichts
        r.io.pegel(0xFFFF, 0xFFFF);
        for (int k = 0; k < 3; k++) { r.io.advance(20000); dienst(); }
        CHECK(rechts() == 12);
        r.c.frozen = true;
        r.io.advance(20000); dienst();                               // ein Takt genuegt: sofort dunkel
        z = zustand(); CHECK(z.find("vu=0/0") != std::string::npos);
        r.c.frozen = false;
        // zurueck zu den Programmen: holt die Seite sofort
        OpIn mod0 = in_int("value", 0);
        CHECK_EQ(ops_call(&r.c, "meridian.leds_modus", &mod0, 1, &res), OPE_OK);
        z = zustand(); CHECK(z.find("modus=0") != std::string::npos); CHECK(z.find("len=5") != std::string::npos);
    }

    // ---- die Einstellung des DMA-Dienstes geht ueber meridian.netz; ohne Netz (hier: kein net.fx) ist das kein Fehler
    {
        Rig r;
        CHECK(r.boot());
        CHECK_EQ(meridian_desc.nsettings, 8);
        CHECK_EQ(meridian_desc.ntasks, 6);
        // die Maus (21.11.2026): Empfindlichkeit ueber die Grundoperation des Treibers, Vorgabe 3 (= 3/8), Wert = Index + 1
        CHECK(!strcmp(meridian_desc.settings[4].apply, "mouse.sens") && meridian_desc.settings[4].def == 2
              && meridian_desc.settings[4].base == 1 && meridian_desc.settings[4].nvalues == 16);
        CHECK(!strcmp(meridian_desc.settings[5].apply, "mouse.accel") && meridian_desc.settings[5].def == 0);
        // die LED-Leiste (Lauf 26): Programme, Pegel, aus - Vorgabe Programme
        CHECK(!strcmp(meridian_desc.settings[6].apply, "meridian.leds_modus") && meridian_desc.settings[6].def == 0
              && meridian_desc.settings[6].nvalues == 3);
        CHECK(!strcmp(meridian_desc.settings[0].key, "Ultimate DMA Service") && meridian_desc.settings[0].def == 1);
        OpIn in = in_int("value", 1);
        CHECK_EQ(ops_call(&r.c, "meridian.netz", &in, 1, &res), OPE_OK);
        CHECK(strstr(res.msg, "kein Netz") != 0);
    }

    // ---- Laden wie aus dem Menue (ioctl): jedes Wort an seiner Adresse, keins verloren, ungerade Laenge, Index 1
    {
        Rig r;
        CHECK(r.boot());
        Bytes d = mer(0x050000, 0x050000, 1, muster(1001, 4));
        r.fs.put("/sd/k.mer", d);
        OpIn in = in_str("path", "/sd/k.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.lade", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.ld.fertig_1, 1);
        CHECK_EQ(r.io.ld.verloren, 0u);
        CHECK_EQ(r.io.ld.worte, (uint32_t)(d.size() + 1) / 2);
        CHECK(r.io.ld.datei.size() == d.size() + 1 && Bytes(r.io.ld.datei.begin(), r.io.ld.datei.begin() + d.size()) == d);
        CHECK(!r.io.ld.an);
        CHECK_EQ(r.io.regs[0x142], 0);
        in = in_str("path", "/sd/fehlt.mer");
        CHECK_EQ(ops_call(&r.c, "meridian.lade", &in, 1, &res), OPE_FAILED);
    }

    // ---- ein Modul: Index 2, das Abbild ab Byte 0, danach steckt es; der Spielstand ist Laufwerk 0 (neu und leer)
    {
        Rig r;
        CHECK(r.boot());
        snprintf(r.c.cor_path, sizeof(r.c.cor_path), "/sd/cores/meridian.cor");
        Bytes m = muster(300001, 5);
        m[0] = 'M'; m[1] = 'O';                                 // die Kennung vorn: genau die zwei Bytes, die vor dem 20.11.2026 fehlten
        r.fs.put("/sd/HORIZONT.MOD", m);
        OpIn in = in_str("path", "/sd/HORIZONT.MOD");
        CHECK_EQ(ops_call(&r.c, "meridian.modul", &in, 1, &res), OPE_OK);
        CHECK(r.io.modul_da);
        CHECK_EQ(r.io.ld.fertig_2, 1);
        CHECK_EQ(r.io.ld.verloren, 0u);
        CHECK(r.io.ld.datei.size() >= m.size() && Bytes(r.io.ld.datei.begin(), r.io.ld.datei.begin() + m.size()) == m);
        CHECK(r.fs.files.count("/sd/cores/meridian/saves/horizont.sav") == 1);
        CHECK_EQ(r.io.img_puls[0], 1u);
        CHECK_EQ(r.io.img_size[0], 0u);
        // das Spiel speichert: zwei Bloecke ab Block 1 (die Datei waechst), dann liest es sie wieder
        Bytes sp = muster(1024, 6);
        memcpy(r.io.sdbuf, sp.data(), 1024);
        r.io.anfrage({ 0, true, 1, 2 });
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK(res.more);
        CHECK_EQ(r.io.regs[0x163], 0);
        Bytes &sav = r.fs.files["/sd/cores/meridian/saves/horizont.sav"];
        CHECK_EQ(sav.size(), 1536u);
        CHECK(sav.size() == 1536 && Bytes(sav.begin() + 512, sav.end()) == sp);
        memset(r.io.sdbuf, 0xEE, sizeof(r.io.sdbuf));
        r.io.anfrage({ 0, false, 1, 3 });                       // drei Bloecke: der dritte liegt hinter dem Ende, er kommt als Nullen
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK(Bytes(r.io.sdbuf, r.io.sdbuf + 1024) == sp);
        CHECK(Bytes(r.io.sdbuf + 1024, r.io.sdbuf + 1536) == Bytes(512, 0));
        // nichts angefragt: kein Zugriff auf SD_ACK, kein "more"
        int acks = r.io.acks;
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK(!res.more);
        CHECK_EQ(r.io.acks, acks);
        // auswerfen: die Flanke, das Laufwerk 0 ist zu
        CHECK_EQ(ops_call(&r.c, "meridian.modul_raus", 0, 0, &res), OPE_OK);
        CHECK(!r.io.modul_da);
        CHECK_EQ(r.io.regs[0x186] & 2, 0);
        CHECK_EQ(r.fs.open_files, 0);
        // zu gross
        r.fs.put("/sd/riese.mod", Bytes(0x400001, 1));
        in = in_str("path", "/sd/riese.mod");
        CHECK_EQ(ops_call(&r.c, "meridian.modul", &in, 1, &res), OPE_FAILED);
    }

    // ---- BOTE nimmt nichts: nach der Frist ein Fehler, und Laden ist wieder aus
    {
        Rig r;
        CHECK(r.boot());
        r.io.ld.tot = true;
        r.fs.put("/sd/x.mod", muster(100, 7));
        OpIn in = in_str("path", "/sd/x.mod");
        CHECK_EQ(ops_call(&r.c, "meridian.modul", &in, 1, &res), OPE_FAILED);
        CHECK(strstr(res.msg, "BOTE nimmt") != 0);
        CHECK(!r.io.ld.an);
        CHECK_EQ(r.io.ld.fertig_2, 1);                          // BOTE haelt das Ende fuer fertig ...
        CHECK(!r.io.modul_da);                                  // ... darum wirft die Anwendung das halbe Modul gleich aus
    }

    // ---- Laufwerk 1 und 2: einlegen (Groesse, Schutz), lesen, schreiben, auswerfen
    {
        Rig r;
        CHECK(r.boot());
        Bytes img = muster(65536, 8);
        r.fs.put("/sd/spiel.img", img);
        OpIn in2[2] = { in_str("path", "/sd/spiel.img"), in_int("unit", 2) };
        CHECK_EQ(ops_call(&r.c, "meridian.einlegen", in2, 2, &res), OPE_OK);
        CHECK_EQ(r.io.img_puls[2], 1u);
        CHECK_EQ(r.io.img_size[2], 65536u);
        CHECK(!r.io.img_ro[2]);
        r.io.anfrage({ 2, false, 3, 16 });
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK(Bytes(r.io.sdbuf, r.io.sdbuf + 8192) == Bytes(img.begin() + 1536, img.begin() + 1536 + 8192));
        Bytes neu = muster(512, 9);
        memcpy(r.io.sdbuf, neu.data(), 512);
        int syncs = r.fs.syncs;
        r.io.anfrage({ 2, true, 100, 1 });
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        Bytes &f = r.fs.files["/sd/spiel.img"];
        CHECK(Bytes(f.begin() + 51200, f.begin() + 51712) == neu);
        CHECK(r.fs.syncs > syncs);
        OpIn u = in_int("unit", 2);
        CHECK_EQ(ops_call(&r.c, "meridian.auswerfen", &u, 1, &res), OPE_OK);
        CHECK_EQ(r.io.img_puls[2], 2u);
        CHECK_EQ(r.io.img_size[2], 0u);
        CHECK_EQ(r.fs.open_files, 0);
        // zu klein fuer ein Laufwerk
        r.fs.put("/sd/leer.dsk", Bytes(100, 0));
        OpIn in3[2] = { in_str("path", "/sd/leer.dsk"), in_int("unit", 1) };
        CHECK_EQ(ops_call(&r.c, "meridian.einlegen", in3, 2, &res), OPE_FAILED);
        // die Menueeintraege
        int mod = 0, lw = 0;
        for (int i = 0; i < meridian_desc.nfiletypes; i++) {
            if (!strcmp(meridian_desc.filetypes[i].ext, ".mod")) mod++;
            if (!strcmp(meridian_desc.filetypes[i].ext, ".dsk") && meridian_desc.filetypes[i].nactions == 2) lw++;
        }
        CHECK_EQ(mod, 1);
        CHECK_EQ(lw, 1);
    }

    // ---- "Cartridge start": MISC b48 (0x186 b0), die anderen Bits bleiben
    {
        Rig r;
        CHECK(r.boot());
        r.io.regs[0x186] = 0x04;
        OpIn in = in_int("value", 1);
        CHECK_EQ(ops_call(&r.c, "meridian.modulstart", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.regs[0x186], 0x05);
        in = in_int("value", 0);
        CHECK_EQ(ops_call(&r.c, "meridian.modulstart", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.regs[0x186], 0x04);
    }

    // ---- "Video standard": MISC b51 (0x186 b3), die anderen Bits bleiben; im Reiter Video, Vorgabe PAL
    {
        Rig r;
        CHECK(r.boot());
        CHECK(!strcmp(meridian_desc.settings[7].apply, "meridian.norm") && meridian_desc.settings[7].def == 0
              && meridian_desc.settings[7].nvalues == 2 && !strcmp(meridian_desc.settings[7].group, "video"));
        r.io.regs[0x186] = 0x05;
        OpIn in = in_int("value", 1);
        CHECK_EQ(ops_call(&r.c, "meridian.norm", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.regs[0x186], 0x0D);
        in = in_int("value", 0);
        CHECK_EQ(ops_call(&r.c, "meridian.norm", &in, 1, &res), OPE_OK);
        CHECK_EQ(r.io.regs[0x186], 0x05);
    }

    // ---- die Maus: meridian.maus sammelt, der Dienst schickt Tasten, dann dX und dY (dY zuletzt: das schickt das Paar).
    // mer_regs.v macht daraus das PS/2-Paket; die Richtung von Y kehrt erst die Huelle um (sim/regs/tb_regs.v prueft das).
    {
        Rig r;
        CHECK(r.boot());
        CHECK(meridian_desc.mouse != 0);
        r.io.maus.clear();
        OpIn in[3] = { in_int("dx", 5), in_int("dy", -3), in_int("tasten", 1) };
        CHECK_EQ(ops_call(&r.c, "meridian.maus", in, 3, &res), OPE_OK);
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ((int)r.io.maus.size(), 3);
        if (r.io.maus.size() == 3) {
            CHECK_EQ(r.io.maus[0].first, 0x188); CHECK_EQ(r.io.maus[0].second, 1);
            CHECK_EQ(r.io.maus[1].first, 0x189); CHECK_EQ(r.io.maus[1].second, 5);
            CHECK_EQ(r.io.maus[2].first, 0x18A); CHECK_EQ(r.io.maus[2].second, 0xFD);
        }
        // viel Bewegung: hoechstens 127 je Paar, der Rest kommt in den naechsten Runden (nicht schneller als alle 2 ms)
        r.io.maus.clear();
        OpIn in2[3] = { in_int("dx", 300), in_int("dy", 0), in_int("tasten", 1) };
        CHECK_EQ(ops_call(&r.c, "meridian.maus", in2, 3, &res), OPE_OK);
        int summe = 0;
        for (int k = 0; k < 10; k++) {
            r.io.t += 10;
            CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        }
        for (size_t k = 0; k < r.io.maus.size(); k++) {
            CHECK(r.io.maus[k].first != 0x188);      // die Tasten haben sich nicht geaendert
            if (r.io.maus[k].first == 0x189) {
                CHECK((int8_t)r.io.maus[k].second <= 127);
                summe += (int8_t)r.io.maus[k].second;
            }
        }
        CHECK_EQ(summe, 300);
        // im Halt (Menue offen) schickt der Dienst nichts
        r.io.maus.clear();
        OpIn in3[3] = { in_int("dx", 1), in_int("dy", 1), in_int("tasten", 0) };
        CHECK_EQ(ops_call(&r.c, "meridian.maus", in3, 3, &res), OPE_OK);
        r.c.frozen = true;
        r.io.t += 10;
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ((int)r.io.maus.size(), 0);
        r.c.frozen = false;
        r.io.t += 10;
        CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK);
        CHECK_EQ((int)r.io.maus.size(), 3);
    }

    // ---- das Rad: eine Raste je Runde, REST und USB zusammen, hoechstens 16 nach; im Halt gedrehte verfallen
    {
        Rig r;
        CHECK(r.boot());
        auto runden = [&](int n) { for (int k = 0; k < n; k++) { r.io.t += 10; CHECK_EQ(ops_call(&r.c, "meridian.dienst", 0, 0, &res), OPE_OK); } };
        runden(1);
        r.io.maus.clear();
        OpIn vor[1] = { in_int("rasten", 2) };
        CHECK_EQ(ops_call(&r.c, "meridian.mausrad", vor, 1, &res), OPE_OK);
        meridian_mausrad(1);
        runden(1);
        CHECK_EQ((int)r.io.maus.size(), 1);
        runden(5);
        CHECK_EQ((int)r.io.maus.size(), 3);
        for (size_t k = 0; k < r.io.maus.size(); k++) { CHECK_EQ(r.io.maus[k].first, 0x18B); CHECK_EQ(r.io.maus[k].second, 0x01); }
        r.io.maus.clear();
        meridian_mausrad(-40);
        runden(30);
        CHECK_EQ((int)r.io.maus.size(), 16);
        for (size_t k = 0; k < r.io.maus.size(); k++) CHECK_EQ(r.io.maus[k].second, 0xFF);
        r.io.maus.clear();
        r.c.frozen = true;
        meridian_mausrad(3);
        runden(2);
        r.c.frozen = false;
        runden(3);
        CHECK_EQ((int)r.io.maus.size(), 0);
    }

    DONE("test_meridian");
}
