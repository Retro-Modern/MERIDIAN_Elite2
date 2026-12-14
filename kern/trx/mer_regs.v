// Der Registerblock des MERIDIAN, wie die Kern-Anwendung ihn im Kernfenster sieht (cw_*, cpu_clk, die Bytes ab 0x101A0000).
// Aufgebaut wie cores/cpc/trx/cpc_regs.v von TRX64U, weil Host und Anwendung den Kopf des Blocks fuer sich beanspruchen:
// trx_io_caps() liest CAPS bei 0x004 (b6 heisst: Seite 6 ist die Pixelebene des Menues), der Host schreibt IRQ_EN bei 0x010,
// und das Menue zeichnet ueber Seite 6. Bis zum 20.11.2026 lag hier die Steuerung (Reset!) bei 0x010 und die Pixelebene hing
// an addr[16]; jeder Strich des Menues waere in unsere Register gegangen. Gefunden beim Vergleich mit ue2emu (S44) und cpc_regs.v.
//
// Seite 0 (addr[16] = 0, addr[15:12] = 0):
//   000-003 ID        "MERI"
//   004 CAPS 0xC0     b6 Seite 6 (Pixelebene), b7 Pixelebene RGB565: die des Hosts, unten durchgereicht
//   005 CAPS2 0x02    b1 BUILD ist da        006 CONTRACT  der Layer-2-Vertrag, fuer den der Kern geschrieben ist (2)
//   008-00B BUILD     Baustempel des Bitstroms (USR_ACCESS)
//   010 IRQ_EN, 014 IRQ_CAUSE (W1C)   b7 Seitenwechsel fertig (px_ev_flip), b6 Bildanfang (px_ev_vsync), b5 ein MERIDIAN-Bild ist fertig
//   020-027 DDR_CAL   die DDR2-Kalibrierung des Hosts
//   034-035 SRC_W 640, 036-037 SRC_H 480 (Rahmenpuffer: jede Zeile doppelt)    038 BUFS 3
//   0A0 CTRL     RW   b0 Reset halten, b1 Halt (PLATZHALTER: noch nicht zum Kern durchgereicht)
//   0A4 STATUS   R    b0 im Reset, b1 Halt angefordert, b2 ioctl_wait (nur Auskunft, kein Handschlag),
//                     b3 LD-Quittung: gleich dem eigenen Umschalter von LD_DATA heisst, das Wort ist bei BOTE und der Kern wieder frei,
//                     b4 IMG-Echo: gleich dem eigenen Umschalter von IMG_MOUNTED heisst, der Puls war (mer_ioctl.v)
//                     b5 Maus-Echo: gleich dem Umschalter des Mauspakets heisst, pforte hat es (nur Auskunft; die Huelle wartet selbst)
//   0AC-0AD POLL R    wie oft BOTE die Folgenummer des Postfachs gelesen hat
//   0C0 FB_LATEST R   b7 gueltig, b1:0 Puffer des neuesten fertigen Bildes      0C1 FRAME_SEQ R
//   0C2-0C3 FB_OVERRUNS R    0C4-0C7 FB_BASE RW (0x03400000)    0C8-0CB FB_STRIDE RW (0x00100000)
//   0D0-0DF Zaehler von mer_zusatz (Treffer, Fehlgriffe, Schreiben, BOTE/DRAHT), je 32 Bit
//   0E0-0FF Zaehler des Chip-RAMs (mer_chipram, acht zu 32 Bit; ohne Synchronisierung, nur zur Inbetriebnahme)
//   140-141 LD_DATA (W 141 schickt das Wort an BOTE, danach zaehlt die Adresse um 2 weiter)    142 LD_CTRL b0 Laden an, b1 Adresse auf 0
//   150 KEY_CODE, 151 KEY_FLAGS   PS/2-Ereignis: b2 Umschalter (jede Aenderung ist ein Ereignis), b1 gedrueckt, b0 E0
//   Laufwerke (TRUHE, 8-Bit-Weg wie am MEGA65; ihre Seite des Rahmenwerks laeuft hier in cpu_clk):
//   160-161 SD_ADDR RW (14 Bit)    162 SD_DATA W: ein Byte in den Puffer, Adresse +1    163 SD_ACK RW (b0-b2 je Laufwerk)
//   164 IMG_MOUNTED W: diese Laufwerke neu eingelegt (ein Puls am Kern, IMG_SIZE und MISC b50 vorher setzen)
//   165 SD_REQ R  b0-b2 Lesen, b3-b5 Schreiben angefordert
//   166 SD_DIN R: ein Byte aus dem Puffer, Adresse +1 - das Lesen hat eine Nebenwirkung, nur der Laufwerksdienst liest hier
//   168-16B SD_LBA R (Block zu 512 Byte)    16C SD_BLKCNT R (Bloecke - 1)    190-193 IMG_SIZE RW (Bytes)
//   170-177 SAMMLER R (Platzhalter)    180-187 MISC RW (ioctl_index [47:40], Modul [50:48], NTSC [51], US-Belegung [63]; [39:0] ungenutzt)
//     PLATZHALTER: die Uhr gibt es nicht - meridian_e2.v legt MISC an rtc mit rtc[64] = 0, pforte uebernimmt also nie eine Zeit.
//   188 MAUS_BTN W (b0 links, b1 rechts, b2 Mitte)   189 MAUS_DX W   18A MAUS_DY W (je -127..127, USB-Richtung: +dY nach unten)
//   18B MAUS_RAD W (+1 eine Raste nach vorn, -1 zurueck): schickt ein Paket ohne Bewegung, seit Lauf 34. Die Raste faehrt in
//     den beiden Ueberlaufbits des PS/2-Pakets mit (b6 = Raste, b7 = Vorzeichen von ps2_mouse_ext), die pforte nicht ansieht;
//     meridian_e2.v macht daraus ps2_mouse_ext. Das kostet keinen eigenen Weg nach clk24.
//     so, wie TRX64Us mousesink (MOUSE_COUNTERS) schreibt: Tasten nur bei Aenderung, dann DX, dann DY - der Zugriff auf DY
//     schickt das Paar, einer auf BTN ein Paket ohne Bewegung. Daraus wird das PS/2-Paket von hps_io (ps2_mouse[24:0]:
//     Umschalter, dY nach oben, dX, Status). Ein Paket geht erst, wenn das vorige drueben ist (Echo, STATUS b5); was dazwischen
//     kommt, faellt in das naechste. Seit 20.11.2026, vorher lag die Maus ungesichert in MISC [24:0] (unbenutzt).
// Seite 6 (0x6000-0x6FFF): an die Pixelebene des Hosts (px_we, px_re, px_rdata).
// Seite 9 (0x9000-0x91FF): die UDP-Stroeme, wie beim c64u-Kern (c64u_io.v, pktport_core_c64u.v), seit 20.11.2026:
//   000-0FF Vorlagen W   die Koepfe der Stroeme (64 Bytes je Strom); die Kern-Anwendung schreibt sie hierher statt an
//                        Gideons 0x10190000, das im TRX64U-Host ins Leere geht (einbau.sh biegt netops.cc um)
//   100 STREAM_ENA  RW   b0 Bild (beim MERIDIAN nicht belegt), b1 Ton
// Seite A (0xA000-0xA207): die LED-Seite des Rechners ($CE80, mer_leds.v, Lauf 26):
//   000-07F  R  Farben, LED i (0..31) auf 4*i: +0 Rot, +1 Gruen, +2 Blau, +3 0
//   200 R LAENGE (1..32)  201 R SCHALTER (b0 an)  202 R HELL
//   203 R  b0 GEAENDERT (seit der letzten Quittung geschrieben), b1 ECHO der Quittung
//       W  Quittung: loescht GEAENDERT; erst kopieren, wenn ECHO umgeschlagen ist (mer_leds.v, Kopf)
//   204-205 PEGEL L, 206-207 PEGEL R (16 Bit, Bits 22..7 des Betrags, Spitze je ~21 ms)
// Alles andere liest 0 und wird quittiert.
`timescale 1ns / 1ps
module mer_regs (
    input  wire         clk,                        // cpu_clk
    input  wire         we,
    input  wire         re,
    input  wire [16:0]  addr,
    input  wire [7:0]   wdata,
    output wire [7:0]   rdata,
    output wire         ack,
    output wire         irq,
    input  wire [31:0]  build,
    input  wire [63:0]  ddr_cal,
    output wire         px_we,
    output wire         px_re,
    input  wire [7:0]   px_rdata,
    input  wire         ev_vsync,
    input  wire         ev_flip,

    input  wire [5:0]   status,                     // {Maus-Echo, IMG-Echo, LD-Quittung, ioctl_wait, Halt angefordert, im Reset}, schon in clk
    input  wire [5:0]   sd_req,                     // {sd_wr, sd_rd} von TRUHE, in clk (ihre Seite laeuft in cpu_clk)
    input  wire [31:0]  sd_lba,                     // aus dem Takt des Rechners, steht aber fest, solange eine Anfrage anliegt
    input  wire [5:0]   sd_blk,
    input  wire [7:0]   sd_din,                     // der Puffer an SD_ADDR, einen Takt nach der Adresse
    input  wire [15:0]  poll,
    input  wire [7:0]   fb_latest,
    input  wire [7:0]   fb_seq,
    input  wire [15:0]  fb_overruns,
    input  wire [127:0] zs_n,                       // vier Zaehler, Zaehler i in [32 i +: 32]
    input  wire [255:0] cr_n,                       // acht Zaehler
    input  wire [63:0]  sammler,
    input  wire [31:0]  sid_st,                     // Stand von mer_sid.v, schon in clk (dort die Bits)
    input  wire [23:0]  led_farbe,                  // mer_leds.v: {B, G, R} der LED addr[6:2] (ohne Takt gelesen)
    input  wire [31:0]  led_stand,                  // {Echo, Geaendert, Hell, Schalter, Laenge}, schon in clk
    input  wire [31:0]  led_pegel,                  // {R, L} je 16 Bit, schon in clk

    output reg  [7:0]   ctrl = 8'd0,
    output reg  [31:0]  fb_base = 32'h03400000,
    output reg  [31:0]  fb_stride = 32'h00100000,   // mer_pixw schreibt jede Zeile doppelt: 640 x 480 x 2 = 600 KB je Puffer
    output reg  [26:0]  ld_addr = 27'd0,
    output reg  [15:0]  ld_data = 16'd0,
    output reg          ld_tgl = 1'b0,
    output reg          ld_on = 1'b0,
    output reg  [10:0]  key = 11'd0,
    output reg  [13:0]  sd_addr = 14'd0,
    output reg  [7:0]   sd_dout = 8'd0,
    output reg          sd_wr = 1'b0,               // ein Takt: sd_dout an sd_addr (danach Adresse +1)
    output reg  [2:0]   sd_ack = 3'd0,
    output reg  [2:0]   img = 3'd0,
    output reg          img_tgl = 1'b0,             // jede Aenderung: img ist neu eingelegt (die Huelle macht daraus einen Puls in clk24)
    output reg  [31:0]  img_size = 32'd0,
    output reg  [63:0]  misc = 64'd0,
    output reg  [23:0]  maus_dat = 24'h000008,      // das PS/2-Paket ohne Umschalter; steht, bis das Echo zurueck ist
    output reg          maus_tgl = 1'b0,
    output reg  [55:0]  uhr = 56'd0,                // BCD: Sekunde, Minute, Stunde, Tag, Monat, Jahr, Wochentag (0 = Sonntag)
    output reg          uhr_tgl = 1'b0,             // jede Aenderung: uhr ist neu (die Huelle reicht sie erst danach weiter)
    output reg  [7:0]   sid_en = 8'd0,              // b0/b1 Sockel 1/2 am Bus (PHI2 laeuft), b4/b5 ihr Ton wird zugemischt
    output reg  [15:0]  sid_cmd = 16'd0,            // ein Auftrag der Anwendung an mer_sid.v: {Art, Sockel, Register, Daten}
    output reg          sid_tgl = 1'b0,             // jede Aenderung: sid_cmd ist ein neuer Auftrag
    output reg          udp_we = 1'b0,              // Seite 9: ein Byte der Vorlagen (ein Takt)
    output reg  [7:0]   udp_addr = 8'd0,
    output reg  [7:0]   udp_wdata = 8'd0,
    output reg  [7:0]   stream_ena = 8'd0,
    output reg          stream_mute = 1'b0,          // Seite 9, 0x101 b0: Strom stumm (wie STREAM_MUTE des c64u)
    output reg          led_quitt = 1'b0             // Seite A, Schreiben auf 0x203: mer_leds loescht GEAENDERT
);
    // Maus: die letzten Werte der Anwendung und ob ein Paket faellig ist (m_bew: mit Bewegung)
    reg  [2:0]  m_btn = 3'd0;
    reg  [7:0]  m_dx = 8'd0, m_dy = 8'd0;
    reg         m_will = 1'b0, m_bew = 1'b0;
    reg  [1:0]  m_rad = 2'b00;                      // {Vorzeichen, Raste} fuer pforte: die zieht ps2_mouse_ext ab, nach vorn ist also -1
    wire [7:0]  m_dx_p = m_bew ? m_dx : 8'd0;
    wire [7:0]  m_dy_p = m_bew ? 8'd0 - m_dy : 8'd0;    // PS/2 zaehlt Y nach oben, USB nach unten
    reg  [7:0]  irq_en = 8'd0, cause = 8'd0;
    // Die Adresse, die mit dem naechsten Wort an BOTE geht. ld_addr selbst aendert sich nur zusammen mit dem Umschalter
    // (und steht dann, bis die Quittung zurueck ist - mer_ioctl.v liest sie erst danach):
    // bis 20.11.2026 zaehlte ld_addr im selben Takt weiter, in dem das Wort losging, und BOTE (drei Stufen spaeter in
    // clk24) sah das Wort an Adresse + 2 - die ersten zwei Bytes jeder Datei fehlten (der MER-Kopf, die Kennung eines Moduls).
    reg  [26:0] ld_next = 27'd0;
    reg  [7:0]  q = 8'd0, seq_d = 8'd0;
    reg         q_p6 = 1'b0, ack_r = 1'b0;
    wire        win  = addr[16];
    wire [3:0]  page = addr[15:12];
    wire [11:0] off  = addr[11:0];
    wire        p0   = !win && page == 4'h0;
    wire        p9   = !win && page == 4'h9;
    wire        pA   = !win && page == 4'hA;
    wire        ev_frame = fb_seq != seq_d;
    wire [7:0]  ev = {ev_flip, ev_vsync, ev_frame, 5'b00000};

    assign px_we = we & ~win & (page == 4'h6);
    assign px_re = re & ~win & (page == 4'h6);
    assign ack   = ack_r;
    assign irq   = |(irq_en & cause);
    assign rdata = q_p6 ? px_rdata : q;

    wire [31:0] id = 32'h4952454D;                  // "MERI", Byte 0 zuerst

    always @(posedge clk) begin
        seq_d <= fb_seq;
        cause <= cause | ev;
        ack_r <= re | we;
        q_p6  <= re && !win && page == 4'h6;

        if (we && p0) begin
            case (off)
                12'h010: irq_en <= wdata;
                12'h014: cause <= (cause & ~wdata) | ev;
                12'h0A0: ctrl <= wdata;
                12'h0C4: fb_base[7:0]     <= wdata;  12'h0C5: fb_base[15:8]    <= wdata;
                12'h0C6: fb_base[23:16]   <= wdata;  12'h0C7: fb_base[31:24]   <= wdata;
                12'h0C8: fb_stride[7:0]   <= wdata;  12'h0C9: fb_stride[15:8]  <= wdata;
                12'h0CA: fb_stride[23:16] <= wdata;  12'h0CB: fb_stride[31:24] <= wdata;
                12'h140: ld_data[7:0] <= wdata;
                12'h141: begin ld_data[15:8] <= wdata; ld_tgl <= ~ld_tgl; ld_addr <= ld_next; ld_next <= ld_next + 27'd2; end
                12'h142: begin ld_on <= wdata[0]; if (wdata[1]) ld_next <= 27'd0; end
                12'h150: key[7:0] <= wdata;
                12'h151: key[10:8] <= wdata[2:0];
                12'h160: sd_addr[7:0] <= wdata;
                12'h161: sd_addr[13:8] <= wdata[5:0];
                12'h162: begin sd_dout <= wdata; sd_wr <= 1'b1; end
                12'h163: sd_ack <= wdata[2:0];
                12'h164: begin img <= wdata[2:0]; img_tgl <= ~img_tgl; end
                12'h190: img_size[7:0]   <= wdata;  12'h191: img_size[15:8]  <= wdata;
                12'h192: img_size[23:16] <= wdata;  12'h193: img_size[31:24] <= wdata;
                12'h188: begin m_btn <= wdata[2:0]; m_will <= 1'b1; end
                12'h189: m_dx <= wdata;
                12'h18A: begin m_dy <= wdata; m_bew <= 1'b1; m_will <= 1'b1; end
                12'h18B: begin m_rad <= {wdata[0] & ~wdata[7], wdata[0]}; m_will <= 1'b1; end
                12'h1A0: uhr[7:0]   <= wdata;       12'h1A1: uhr[15:8]  <= wdata;
                12'h1A2: uhr[23:16] <= wdata;       12'h1A3: uhr[31:24] <= wdata;
                12'h1A4: uhr[39:32] <= wdata;       12'h1A5: uhr[47:40] <= wdata;
                12'h1A6: begin uhr[55:48] <= wdata; uhr_tgl <= ~uhr_tgl; end     // der Wochentag zuletzt: er stellt die Uhr
                12'h1B0: sid_en <= wdata;
                12'h1B1: sid_cmd[7:0] <= wdata;
                12'h1B2: begin sid_cmd[15:8] <= wdata; sid_tgl <= ~sid_tgl; end   // das obere Byte schickt den Auftrag
                default: if (off[11:3] == 9'h030) misc[{off[2:0], 3'b000} +: 8] <= wdata;   // 180-187
            endcase
        end
        // SD_DATA: TRUHE schreibt im Takt nach dem Zugriff (sd_dout steht dann), erst danach weiter. SD_DIN: das Byte an der
        // Adresse geht mit dem Lesen nach q, die Adresse zaehlt weiter; der Puffer liefert das naechste einen Takt spaeter,
        // und der naechste Zugriff kommt fruehestens zwei Takte danach (ack, dann die Registerstufe des Hosts).
        if (sd_wr) begin sd_wr <= 1'b0; sd_addr <= sd_addr + 14'd1; end
        // Maus: ein Paket, wenn eins faellig ist, das vorige drueben ist und gerade kein Mausregister geschrieben wird (sonst
        // ginge ein halber Stand hinaus). Die Schreibzugriffe oben gewinnen im selben Takt gegen das Loeschen hier nicht -
        // sie finden in diesem Takt nie statt.
        if (m_will && status[5] == maus_tgl && !(we && p0 && off[11:2] == 10'h062)) begin
            maus_dat <= {m_dy_p, m_dx_p, m_rad, m_dy_p[7], m_dx_p[7], 1'b1, m_btn};
            maus_tgl <= ~maus_tgl;
            m_will   <= 1'b0;
            m_bew    <= 1'b0;
            m_rad    <= 2'b00;
        end
        if (re && p0 && off == 12'h166) sd_addr <= sd_addr + 14'd1;
        udp_we    <= we && p9 && off[11:8] == 4'h0;
        udp_addr  <= off[7:0];
        udp_wdata <= wdata;
        if (we && p9 && off == 12'h100) stream_ena <= wdata;
        if (we && p9 && off == 12'h101) stream_mute <= wdata[0];
        if (we && pA && off == 12'h203) led_quitt <= ~led_quitt;

        q <= 8'h00;
        if (p9 && off == 12'h100) q <= stream_ena;
        if (p9 && off == 12'h101) q <= {7'd0, stream_mute};
        if (pA && off[11:7] == 5'b00000) q <= off[1:0] == 2'd0 ? led_farbe[7:0] : off[1:0] == 2'd1 ? led_farbe[15:8] :
                                            off[1:0] == 2'd2 ? led_farbe[23:16] : 8'h00;
        if (pA && off[11:3] == 9'h040) q <= off[2] ? led_pegel[{off[1:0], 3'b000} +: 8] : led_stand[{off[1:0], 3'b000} +: 8];
        if (p0) begin
            case (off)
                12'h000: q <= id[7:0];
                12'h001: q <= id[15:8];
                12'h002: q <= id[23:16];
                12'h003: q <= id[31:24];
                12'h004: q <= 8'hC0;
                12'h005: q <= 8'h02;
                12'h006: q <= 8'd2;
                12'h008: q <= build[7:0];
                12'h009: q <= build[15:8];
                12'h00A: q <= build[23:16];
                12'h00B: q <= build[31:24];
                12'h010: q <= irq_en;
                12'h014: q <= cause;
                12'h034: q <= 8'h80;          // 640 = 0x280
                12'h035: q <= 8'h02;
                12'h036: q <= 8'hE0;          // 480 = 0x1E0
                12'h037: q <= 8'h01;
                12'h038: q <= 8'd3;
                12'h0A0: q <= ctrl;
                12'h0A4: q <= {2'd0, status};
                12'h0AC: q <= poll[7:0];
                12'h0AD: q <= poll[15:8];
                12'h0C0: q <= fb_latest;
                12'h0C1: q <= fb_seq;
                12'h0C2: q <= fb_overruns[7:0];
                12'h0C3: q <= fb_overruns[15:8];
                12'h0C4: q <= fb_base[7:0];     12'h0C5: q <= fb_base[15:8];
                12'h0C6: q <= fb_base[23:16];   12'h0C7: q <= fb_base[31:24];
                12'h0C8: q <= fb_stride[7:0];   12'h0C9: q <= fb_stride[15:8];
                12'h0CA: q <= fb_stride[23:16]; 12'h0CB: q <= fb_stride[31:24];
                12'h150: q <= key[7:0];
                12'h151: q <= {5'd0, key[10:8]};
                12'h160: q <= sd_addr[7:0];
                12'h161: q <= {2'd0, sd_addr[13:8]};
                12'h163: q <= {5'd0, sd_ack};
                12'h165: q <= {2'd0, sd_req};
                12'h166: q <= sd_din;
                12'h168: q <= sd_lba[7:0];      12'h169: q <= sd_lba[15:8];
                12'h16A: q <= sd_lba[23:16];    12'h16B: q <= sd_lba[31:24];
                12'h16C: q <= {2'd0, sd_blk};
                12'h190: q <= img_size[7:0];    12'h191: q <= img_size[15:8];
                12'h192: q <= img_size[23:16];  12'h193: q <= img_size[31:24];
                12'h1B0: q <= sid_en;
                12'h1B4: q <= sid_st[7:0];      12'h1B5: q <= sid_st[15:8];
                12'h1B6: q <= sid_st[23:16];    12'h1B7: q <= sid_st[31:24];
                default: begin
                    if (off[11:3] == 9'h004)      q <= ddr_cal[{off[2:0], 3'b000} +: 8];      // 020-027
                    else if (off[11:4] == 8'h0D)  q <= zs_n[{off[3:0], 3'b000} +: 8];         // 0D0-0DF
                    else if (off[11:5] == 7'h07)  q <= cr_n[{off[4:0], 3'b000} +: 8];         // 0E0-0FF
                    else if (off[11:3] == 9'h02E) q <= sammler[{off[2:0], 3'b000} +: 8];      // 170-177
                    else if (off[11:3] == 9'h030) q <= misc[{off[2:0], 3'b000} +: 8];         // 180-187
                end
            endcase
        end
    end
endmodule
