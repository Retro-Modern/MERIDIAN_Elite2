// Die Register von kern/trx/mer_regs.v und die Belegung des DDR2, wie die Kern-Anwendung sie sieht.
// Gehoert zu meridian.cc; beide wandern mit kern/coreapp/einbau.sh in einen TRX64U-Checkout.
//
// Die Nummern stehen hier ein zweites Mal (mer_regs.v hat sie in ihrem case): aendert sich dort etwas,
// muss es hier nachgezogen werden. tests/coreapp/test_meridian.cc prueft gegen ein Modell mit
// ausgeschriebenen Zahlen, nicht gegen diese Datei.
//
// Der Kopf des Blocks gehoert Host und Anwendung (ID 000, CAPS 004, BUILD 008, IRQ_EN 010, IRQ_CAUSE 014,
// DDR_CAL 020, Seite 6 die Pixelebene), wie bei cpc_regs.v. Bis zum 20.11.2026 lagen STATUS bei 0x011, die
// Rahmenpuffer bei 0x020 und die Taste bei 0x050 - mitten in diesem Kopf.
#ifndef COREAPP_MERIDIAN_REGS_H
#define COREAPP_MERIDIAN_REGS_H

#define MER_ID0         0x000          // "MERI"
#define MER_CAPS        0x004          // 0xC0: die Pixelebene des Hosts ist da
#define MER_BUILD       0x008          // 32 Bit
#define MER_CTRL        0x0A0          // b0 Reset halten, b1 Halt (Platzhalter: noch nicht zum Kern durchgereicht)
#define MER_STATUS      0x0A4          // b0 im Reset, b1 Halt angefordert (Platzhalter), b2 ioctl_wait
#define MER_ST_RESET    0x01
#define MER_ST_HALT     0x02
#define MER_ST_IOWAIT   0x04           // nur Auskunft (kein Handschlag: kombinatorisch im Kern, mer_ioctl.v)
#define MER_ST_LDQUITT  0x08           // gleich dem eigenen Umschalter von LD_DATA: das Wort ist bei BOTE, der Kern wieder frei
#define MER_ST_IMGECHO  0x10           // gleich dem eigenen Umschalter von IMG_MOUNTED: TRUHE hat den Puls gehabt
#define MER_ST_MAUSECHO 0x20           // nur Auskunft: das letzte Mauspaket ist bei pforte (die Huelle wartet selbst darauf)
#define MER_POLL_LO     0x0AC          // wie oft BOTE die Folgenummer des Postfachs gelesen hat (16 Bit)
#define MER_POLL_HI     0x0AD
#define MER_FB_LATEST   0x0C0          // b7 gueltig, b1:0 der Puffer des neuesten fertigen Bildes
#define MER_FRAME_SEQ   0x0C1
#define MER_FB_OVERRUNS 0x0C2          // 16 Bit: Zeilen, die mer_pixw nicht rechtzeitig ins DDR2 bekam (Lauf 24 liest sie aus)
#define MER_FB_BASE     0x0C4          // 32 Bit, DDR2-Byteadresse von Puffer 0
#define MER_FB_STRIDE   0x0C8          // 32 Bit
#define MER_CR_COUNT    0x0E0          // acht 32-Bit-Zaehler von mer_chipram (Reihenfolge wie cr_n in meridian_e2.v)
#define MER_ZS_COUNT    0x0D0          // vier 32-Bit-Zaehler von mer_zusatz: Treffer, Fehlgriffe, Schreiben, BOTE/DRAHT
#define MER_KEY_CODE    0x150          // PS/2-Code
#define MER_KEY_FLAGS   0x151          // b2 Umschalter (jede Aenderung ist ein Ereignis), b1 gedrueckt, b0 E0

// Laden wie aus dem Menue des MiSTer (ioctl): je Wort LD_DATA (W 0x141 schickt es), dazwischen die Quittung (STATUS b3) abwarten
#define MER_LD_DATA     0x140
#define MER_LD_CTRL     0x142          // b0 Laden an, b1 Adresse auf 0
#define MER_MISC_INDEX  0x185          // ioctl_index: 1 MER, 2 Modul (Meridian.sv: F1 und FSC2)
#define MER_MISC_MODUL  0x186          // b0 Modulstart aus, b1 Modul auswerfen (Flanke), b2 das einzulegende Image ist schreibgeschuetzt, b3 NTSC
#define MER_MOD_AUS     0x01
#define MER_MOD_RAUS    0x02
#define MER_MOD_RO      0x04
#define MER_MOD_NTSC    0x08           // 262 Zeilen, 60 Hz; 0: PAL, 312 Zeilen, 50 Hz (Lauf 32)

// Laufwerke (TRUHE): die Anwendung spielt die Seite des Rahmenwerks
#define MER_SD_ADDR     0x160          // 14 Bit, Byte im Puffer des Auftrags
#define MER_SD_DATA     0x162          // W: ein Byte in den Puffer, Adresse +1
#define MER_SD_ACK      0x163          // b0-b2 je Laufwerk: Auftrag angenommen; zurueck auf 0 heisst fertig
#define MER_IMG         0x164          // W: diese Laufwerke neu eingelegt (IMG_SIZE und MER_MOD_RO vorher)
#define MER_SD_REQ      0x165          // b0-b2 lesen, b3-b5 schreiben angefordert
#define MER_SD_DIN      0x166          // R: ein Byte aus dem Puffer, Adresse +1
#define MER_SD_LBA      0x168          // 32 Bit, Block zu 512 Byte
#define MER_SD_BLKCNT   0x16C          // Bloecke - 1
#define MER_IMG_SIZE    0x190          // 32 Bit, Bytes
// Maus (mer_regs.v): so, wie mousesink (MOUSE_COUNTERS) schreibt - Tasten bei Aenderung, dann DX, dann DY; DY schickt das Paar
#define MER_UHR         0x1A0          // sieben BCD-Bytes: Sekunde, Minute, Stunde, Tag, Monat, Jahr, Wochentag (0 = Sonntag); +6 stellt die Uhr
// SID-Sockel (kern/trx/mer_sid.v)
#define MER_SID_EN      0x1B0          // b0/b1 Sockel 1/2 am Bus (PHI2 laeuft), b4/b5 ihr Ton wird zugemischt
#define MER_SID_CMD     0x1B1          // W: Daten; +1 (0x1B2) W: Art << 6 | Sockel << 5 | Register - schickt den Auftrag ab
#define MER_SID_ST      0x1B4          // R: b0 nichts unterwegs, b1 Waechter, b2 Erkennen-Umschalter, b3 Lesen-Umschalter, b5:4 Ursache
#define MER_SID_LESE    0x1B5          // R: das zuletzt gelesene Byte
#define MER_SID_E1      0x1B6          // R: Erkennen, erstes Lesen von OSC3
#define MER_SID_E2      0x1B7          // R: Erkennen, zweites Lesen
#define MER_MAUS_BTN    0x188          // b0 links, b1 rechts, b2 Mitte
#define MER_MAUS_DX     0x189          // -127..127
#define MER_MAUS_DY     0x18A          // -127..127, +dY nach unten wie USB (die Huelle dreht es fuer PS/2)
#define MER_MAUS_RAD    0x18B          // +1 eine Raste nach vorn, -1 zurueck; schickt ein eigenes Paket (Huelle ab Lauf 34, vorher ohne Wirkung)
#define MER_LAUFWERKE   3              // 0 Spielstand des Moduls, 1 und 2 Disketten oder Platten

// Das DDR2 als Versatz im Fenster der Anwendung (CoreIo::ddr_read/ddr_write): Versatz = DDR2-Byte - 0x01000000
#define MER_W_CHIP      0x00000000u    // Chip-RAM, 256 KB (CPU $000000-$03FFFF)
#define MER_W_POST      0x02200000u    // Postfach von BOTE, 1 MB
#define MER_W_DRAHT     0x02300000u    // Fenster von DRAHT, 1 MB
#define MER_W_FB        0x02400000u    // Rahmenpuffer, 3 x 1 MB
#define MER_W_ZUSATZ    0x00000000u    // ZUSATZ, 16 MB: Byte x der CPU (ab $040000) liegt bei MER_W_ZUSATZ + x

#define MER_CHIP_BYTES  0x00040000u
#define MER_FB_ADDR     (0x01000000u + MER_W_FB)
#define MER_FB_STRIDE_BYTES 0x00100000u

// Das Postfach (wie tools/senden.py am MiSTer): Bytes 0-3 die Folgenummer (zuletzt geschrieben, nie 0),
// 8-23 der MER-Kopf, ab 24 die Daten. Es endet vor dem Fenster von DRAHT: was laenger ist, geht in Stuecken.
#define MER_POST_KOPF   8u
#define MER_POST_DATEN  24u
#define MER_POST_STUECK 0x000F0000u

// Seite A (mer_regs.v, mer_leds.v, Lauf 26): was der Rechner auf seine LED-Seite $CE80 geschrieben hat, und der Pegel
#define MER_LS_FARBE    0xA000         // LED i (0..127) auf 4*i: R, G, B
#define MER_LS_LAENGE   0xA200         // 1..128
#define MER_LS_SCHALTER 0xA201
#define MER_LS_HELL     0xA202
#define MER_LS_STATUS   0xA203         // R: b0 GEAENDERT, b1 ECHO; W: Quittung (mer_leds.v, Kopf)
#define MER_LS_PEGEL    0xA204         // L (16 Bit), dann R

#endif
