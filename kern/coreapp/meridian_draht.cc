// DRAHT-Bruecke: Postfach und Fenster von DRAHT ueber TCP 8160, fuer draht.py --fern auf einem anderen Rechner (NAS, Mac).
// Eingebaut von einbau.sh (coreapp/cores, nur in den Bau fuer die Platine, nicht in die Tests).
//
// Warum so: Am MiSTer liest und schreibt draht.py das Fenster des Kerns direkt im DDR3 (/dev/mem). Das Elite II hat kein Linux,
// und den Dienst in C nachzubauen lohnt nicht (HTTPS, MP3 fuer das Radio, Wetter, Nachrichten ...). draht.py laeuft deshalb
// unveraendert anderswo und spiegelt das Fenster; hier liegt nur der Weg ins DDR2. Ein eigener Port und nicht der DMA-Dienst:
// der bedient einen Client zur Zeit, eine dauernde Verbindung sperrte e2.py senden und foto aus.
//
// Rahmen (alle Zahlen little endian). Anfrage: Art (1 Byte), Laenge (4), Nutzlast. Antwort: Stand (1), Laenge (4), Daten.
//   'H'  Gruss: Antwort "DRAHT1", die Groesse des Bereichs (4 Bytes) und die Kennung dieses Laufs (4 Bytes): draht.py --fern
//        erkennt daran, ob es nach einem Abriss derselbe Kern ist (dann gilt alles weiter, was noch zu schreiben war) oder ein
//        neuer (dann nicht) - ein abgerissenes WLAN darf die offene Antwort nicht verschlucken (Gegenpruefung 20.11.2026).
//   'A'  Passwort (das Netzwerk-Passwort der Ultimate); Stand 0 gut, 3 falsch
//   'X'  Auftraege der Reihe nach: 'W' Versatz(4) Anzahl(2) Bytes  |  'R' Versatz(4) Anzahl(2); die Antwort sind die gelesenen
//        Bytes hintereinander. Versatz im Bereich: 0 = Postfach (MER_W_POST), 0x100000 = Fenster von DRAHT.
// Stand: 0 gut, 1 angehalten (nichts getan), 2 ungueltig (nichts getan), 3 ohne Passwort, 4 ein anderer Client schreibt
//        schon (nichts getan).
//
// Nur EIN Dienst: Der erste Client, der schreibt, bedient den Kern, bis er geht. Schreibt ein zweiter, bekommt er Stand 4
// und es geschieht nichts. Vorher antworteten zwei Netzdienste (einer auf dem NAS, einer zum Ausprobieren) beide auf jede
// Anfrage, und DIR 3 mischte die Listen zweier Ordner, SAVE meldete ?ILLEGAL QUANTITY (15.12.2026). Lesen darf jeder
// (Messungen vom Mac). draht.py --fern meldet sich mit einem leeren Schreibauftrag gleich beim Verbinden an.
//
// Angehalten: solange das Menue offen ist, der Host den Kern haelt (auch Pause) oder er noch nicht laeuft, geschieht nichts.
// Geprueft wird UNTER der Sperre des Kerns, wie die Polls es tun (service.cc): das Menue setzt erst frozen und wartet dann
// an der Sperre, bis keiner mehr im Kern ist (run.cc, open_menu). Ohne sie koennte die Bruecke zwischen Pruefen und Schreiben
// verdraengt werden und nach dem Anhalten noch 64 KB schreiben. einbau.sh macht die Sperre dafuer als g_kern_sperre sichtbar. Postfach und Fenster liegen im Bereich
// des Updaters, und der Host haelt den Kern an, bevor er dort etwas ablegt (LIESMICH, "ZUSATZ, BOTE und DRAHT im DDR2").
// Der Kern selbst schreibt im Halt dort nichts (mer_zusatz, sperre); dasselbe gilt fuer diese Bruecke.
#include "ctx.h"
#include "io.h"
#include "exec.h"
#include "meridian_regs.h"
#include "network_config.h"
#include "FreeRTOS.h"
#include "task.h"
#include "socket.h"
#include "rtc.h"
#include "rtc_epoch.h"
#include "i2c_drv.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#define DRAHT_PORT    8160
#define DRAHT_BEREICH 0x200000u                 // Postfach und Fenster, 2 MB ab MER_W_POST
#define DRAHT_PUFFER  (70 * 1024)               // eine Anfrage bzw. Antwort; draht.py --fern schickt hoechstens 64 KB je Rahmen

extern CoreLock *g_kern_sperre;                 // run.cc (einbau.sh)

// Zwei Plaetze: draht.py --fern haelt einen dauernd (als Dienst auf einem Rechner im Netz), der zweite ist fuer Messungen
// und Werkzeuge vom Mac. Mit nur einem Platz blieb jeder zweite Client unbeantwortet in der Warteschlange haengen, und nach
// ein paar solchen Versuchen setzte die Anwendung auch REST und den DMA-Dienst nur noch zurueck (Lauf 22, 21.11.2026).
// Ein dritter wird deshalb sofort geschlossen statt zu warten.
#define DRAHT_PLAETZE 2

struct Platz {
    volatile bool belegt;
    int fd;
    uint8_t *ein, *aus;
};

static CoreCtx *g_c;
static volatile uint32_t g_lauf;
static Platz g_platz[DRAHT_PLAETZE];
static volatile int g_dienst = -1;             // der Platz, der schreiben darf (-1: keiner)

// Steht in den Auftraegen ein Schreibzugriff? Ein verbogener Rahmen zaehlt als ja (auftraege lehnt ihn ohnehin ab).
static bool schreibt(const uint8_t *p, uint32_t n)
{
    uint32_t i = 0;
    while (i < n) {
        if (n - i < 7 || p[i] != 'R') {
            return true;
        }
        i += 7;
    }
    return false;
}

static bool dienst_nehmen(int platz)
{
    taskENTER_CRITICAL();
    bool ok = g_dienst < 0 || g_dienst == platz;
    if (ok) {
        g_dienst = platz;
    }
    taskEXIT_CRITICAL();
    return ok;
}

static bool lesen(int fd, void *p, uint32_t n)
{
    uint8_t *b = (uint8_t *)p;
    while (n) {
        int k = recv(fd, b, n > 8192 ? 8192 : (int)n, 0);
        if (k <= 0) {
            return false;
        }
        b += k;
        n -= (uint32_t)k;
    }
    return true;
}

static bool schreiben(int fd, const void *p, uint32_t n)
{
    const uint8_t *b = (const uint8_t *)p;
    while (n) {
        int k = send(fd, b, n > 2048 ? 2048 : (int)n, 0);
        if (k <= 0) {
            return false;
        }
        b += k;
        n -= (uint32_t)k;
    }
    return true;
}

static bool antwort(int fd, uint8_t stand, const void *daten, uint32_t n)
{
    uint8_t kopf[5] = { stand, (uint8_t)n, (uint8_t)(n >> 8), (uint8_t)(n >> 16), (uint8_t)(n >> 24) };
    return schreiben(fd, kopf, 5) && (!n || schreiben(fd, daten, n));
}

static uint32_t u32(const uint8_t *p) { return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32_t)p[3] << 24); }

// Erst alles pruefen, dann ausfuehren: ein halber Auftrag hinterliesse ein Fenster, von dem draht.py nichts weiss.
static uint8_t auftraege(const uint8_t *p, uint32_t n, uint8_t *aus, uint32_t *aus_n)
{
    uint32_t i = 0, gelesen = 0;
    while (i < n) {
        if (n - i < 7 || (p[i] != 'W' && p[i] != 'R')) {
            return 2;
        }
        uint32_t off = u32(p + i + 1), k = p[i + 5] | (p[i + 6] << 8);
        if (off > DRAHT_BEREICH || k > DRAHT_BEREICH - off) {
            return 2;
        }
        if (p[i] == 'W') {
            if (n - i - 7 < k) {
                return 2;
            }
            i += 7 + k;
        } else {
            gelesen += k;
            i += 7;
        }
    }
    if (gelesen > DRAHT_PUFFER) {
        return 2;
    }
    if (g_kern_sperre) {
        g_kern_sperre->lock();
    }
    if (!g_c->started || g_c->frozen || g_c->menu_open || g_c->paused) {
        if (g_kern_sperre) {
            g_kern_sperre->unlock();
        }
        return 1;
    }
    i = 0;
    *aus_n = 0;
    while (i < n) {
        uint32_t off = u32(p + i + 1), k = p[i + 5] | (p[i + 6] << 8);
        if (p[i] == 'W') {
            g_c->io->ddr_write(MER_W_POST + off, p + i + 7, k);
            i += 7 + k;
        } else {
            g_c->io->ddr_read(MER_W_POST + off, aus + *aus_n, k);
            *aus_n += k;
            i += 7;
        }
    }
    if (g_kern_sperre) {
        g_kern_sperre->unlock();
    }
    return 0;
}

static void bedienen(int platz, int fd, uint8_t *ein, uint8_t *aus)
{
    const char *pw = networkConfig.cfg->get_string(CFG_NETWORK_PASSWORD);
    bool frei = !*pw;
    for (;;) {
        uint8_t kopf[5];
        if (!lesen(fd, kopf, 5)) {
            return;
        }
        uint32_t n = u32(kopf + 1);
        if (n > DRAHT_PUFFER || !lesen(fd, ein, n)) {
            return;                                         // zu gross: die Verbindung ist nicht mehr im Takt
        }
        bool ok;
        if (kopf[0] == 'H') {
            if (!g_lauf) {
                // rand() ist nicht gesaet (lwIP nimmt es auch, cc.h), die Uhr beim ersten Gruss haengt aber davon ab, wann draht.py anklopft.
                // Unter taskENTER_CRITICAL: zwei Plaetze duerfen nicht zwei verschiedene Kennungen fuer denselben Lauf ausgeben.
                uint32_t neu = (xTaskGetTickCount() * 2654435761u) ^ (uint32_t)rand();
                taskENTER_CRITICAL();
                if (!g_lauf) {
                    g_lauf = neu ? neu : 1;
                }
                taskEXIT_CRITICAL();
            }
            uint8_t g[14] = { 'D', 'R', 'A', 'H', 'T', '1', 0, 0, 0x20, 0,               // DRAHT_BEREICH
                              (uint8_t)g_lauf, (uint8_t)(g_lauf >> 8), (uint8_t)(g_lauf >> 16), (uint8_t)(g_lauf >> 24) };
            ok = antwort(fd, 0, g, sizeof(g));
        } else if (kopf[0] == 'A') {
            frei = !*pw || (strlen(pw) == n && !memcmp(pw, ein, n));
            if (!frei) {
                vTaskDelay(1000 / portTICK_PERIOD_MS);      // falsche Versuche bremsen, wie der DMA-Dienst
            }
            ok = antwort(fd, frei ? 0 : 3, 0, 0);
        } else if (kopf[0] == 'X') {
            uint32_t m = 0;
            uint8_t st = !frei ? 3 : schreibt(ein, n) && !dienst_nehmen(platz) ? 4 : auftraege(ein, n, aus, &m);
            ok = antwort(fd, st, aus, st ? 0 : m);
        } else {
            return;
        }
        if (!ok) {
            return;
        }
    }
}

static void platz_task(void *arg)
{
    Platz *p = (Platz *)arg;
    printf("[draht] client connected (place %d)\n", (int)(p - g_platz));
    int platz = (int)(p - g_platz);
    bedienen(platz, p->fd, p->ein, p->aus);
    lwip_close(p->fd);
    taskENTER_CRITICAL();
    if (g_dienst == platz) {
        g_dienst = -1;                              // der naechste, der schreibt, bedient den Kern
    }
    taskEXIT_CRITICAL();
    printf("[draht] client gone (place %d)\n", (int)(p - g_platz));
    p->belegt = false;
    vTaskDelete(NULL);
}

static void draht_task(void *)
{
    for (;;) {
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) {
            vTaskDelay(2000 / portTICK_PERIOD_MS);
            continue;
        }
        int ja = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, (char *)&ja, sizeof(ja));
        struct sockaddr_in a;
        memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET;
        a.sin_addr.s_addr = INADDR_ANY;
        a.sin_port = htons(DRAHT_PORT);
        if (bind(fd, (struct sockaddr *)&a, sizeof(a)) < 0) {
            printf("[draht] port %d is taken\n", DRAHT_PORT);
            lwip_close(fd);
            vTaskDelay(2000 / portTICK_PERIOD_MS);
            continue;
        }
        listen(fd, DRAHT_PLAETZE);
        printf("[draht] bridge on TCP %d\n", DRAHT_PORT);
        for (;;) {
            struct sockaddr_in cli;
            socklen_t cl = sizeof(cli);
            int c = accept(fd, (struct sockaddr *)&cli, &cl);
            if (c < 0) {
                vTaskDelay(100 / portTICK_PERIOD_MS);
                continue;
            }
            struct timeval tv;
            tv.tv_sec = 10;                                 // draht.py --fern fragt laufend; wer zehn Sekunden schweigt, ist weg
            tv.tv_usec = 0;
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, (char *)&tv, sizeof(tv));
            setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, (char *)&tv, sizeof(tv));
#ifdef TCP_NODELAY
            setsockopt(c, IPPROTO_TCP, TCP_NODELAY, (char *)&ja, sizeof(ja));   // kleine Rahmen, Hin und Her: nicht sammeln
#endif
            Platz *p = 0;
            for (int i = 0; i < DRAHT_PLAETZE; i++) {
                if (!g_platz[i].belegt && g_platz[i].ein) {
                    p = &g_platz[i];
                    break;
                }
            }
            if (!p) {
                printf("[draht] all places taken, closing\n");
                lwip_close(c);
                continue;
            }
            p->fd = c;
            p->belegt = true;
            if (xTaskCreate(platz_task, "DRAHT Client", 4 * configMINIMAL_STACK_SIZE, p, PRIO_NETSERVICE, NULL) != pdPASS) {
                printf("[draht] no task for the client\n");
                p->belegt = false;
                lwip_close(c);
            }
        }
    }
}

// Aus dem Laufwerksdienst (meridian.cc, op_dienst) bei jedem Aufruf; startet den Dienst einmal.
void meridian_draht_start(CoreCtx *c)
{
    static bool gestartet;
    if (gestartet) {
        return;
    }
    gestartet = true;
    g_c = c;
    int da = 0;
    for (int i = 0; i < DRAHT_PLAETZE; i++) {
        g_platz[i].ein = (uint8_t *)malloc(DRAHT_PUFFER);
        g_platz[i].aus = (uint8_t *)malloc(DRAHT_PUFFER);
        if (!g_platz[i].ein || !g_platz[i].aus) {
            free(g_platz[i].ein);
            free(g_platz[i].aus);
            g_platz[i].ein = g_platz[i].aus = 0;
        } else {
            da++;
        }
    }
    if (!da) {
        printf("[draht] no memory for the bridge\n");
        return;
    }
    xTaskCreate(draht_task, "DRAHT Bridge", 4 * configMINIMAL_STACK_SIZE, NULL, PRIO_NETSERVICE, NULL);
}

// Die Uhr der Anwendung fuer meridian.cc (uhr_stellen). Hier und nicht dort, weil es den Treiber nur im Bau fuer die Platine gibt.
// Auf dem Bitstrom von TRX64U ist sie reine Software (rtc_dummy.cc): die zuletzt gestellte Zeit (SNTP oder Menue) plus die
// Ticks seither. Ungestellt liest sie 1970 - rtc_time_valid sagt, ob jemand sie gestellt hat.
extern "C" bool rtc_time_valid(void);
bool meridian_uhr_lesen(int *t)
{
    if (!rtc_time_valid()) {
        return false;
    }
    int y, M, D, wd, h, m, s;
    rtc.get_time(y, M, D, wd, h, m, s);
    t[0] = s; t[1] = m; t[2] = h; t[3] = D; t[4] = M; t[5] = RTC_EPOCH_YEAR + y; t[6] = wd;
    return true;
}

// Der I2C-Baustein 0x40 fuer die SID-Sockel (meridian.cc sid_einrichten; die Halbbytes in meridian_sid.h). Dieselben zwei
// Schreibzugriffe wie TRX64U (u64cfg.cc write_sid_sockets) und Gideon (u64_config.cc effectuate_settings): der Wert nach
// Register 1, dann Register 3 = 0 (alle Anschluesse Ausgang). Die Sperre parkt den Tastenscanner fuer die Dauer.
bool meridian_sid_strom(uint8_t wert)
{
    if (!i2c) {
        return false;
    }
    i2c->i2c_lock("MERIDIAN SID");
    i2c->set_channel(I2C_CHANNEL_1V8);
    int a = i2c->i2c_write_byte(0x40, 0x01, wert);
    int b = i2c->i2c_write_byte(0x40, 0x03, 0x00);
    i2c->i2c_unlock();
    return a >= 0 && b >= 0;
}
