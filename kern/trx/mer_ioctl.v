// Die Seite des Rahmenwerks fuer BOTE und TRUHE, im Takt des Rechners (clk24): was am MiSTer hps_io tut, kommt hier von der
// Kern-Anwendung ueber mer_regs.v (cpu_clk). Jeder Weg ueber die Taktgrenze ist EIN Bit mit zwei Stufen; was mehrere Bits hat
// (Adresse, Daten, ioctl_index, Bildgroesse), steht fest, bevor das Bit drueben ankommt, und bleibt stehen, bis die Antwort zurueck ist.
//
// Laden (ioctl): die Anwendung schreibt ein Wort und schaltet ld_tgl um. Hier wartet es, bis der Kern frei ist (ioctl_wait = 0:
// BOTE hat kein Byte offen, die Warteschlange zum Chip-RAM hat Platz), geht dann als ein Takt ioctl_wr hinaus, und erst wenn
// ioctl_wait danach wieder 0 ist, geht ld_quitt auf den Stand von ld_tgl. Die Anwendung wartet vor dem naechsten Wort auf
// ld_quitt == ihr Umschalter. Warum so und nicht mit ioctl_wait selbst als Statusbit (so war es am 20.11.2026 zuerst): ioctl_wait
// ist kombinatorisch (BOTE: zus_req || hi_offen, im E2-Bau dazu !ext_pa_platz) und kam ueber einen eigenen Synchronisierer -
// die Anwendung konnte "angekommen und frei" sehen, waehrend BOTE noch wartete, und das naechste Wort ging verloren
// (Gegenpruefung 20.11.2026). Hier wird ioctl_wait nur im eigenen Takt gelesen.
//
// ld_on, modul_aus und modul_raus: BOTE erkennt an ihnen Flanken ueber mehrere Flops (dl_alt, raus_alt) - sie kommen
// synchronisiert. Einlegen (img): ein Takt img_mounted je Umschalten von img_tgl; img_echo meldet zurueck, dass er war.
// Maus: das Paket (24 Bit) steht in cpu_clk fest, bis maus_echo zurueck ist; hier wird es mit dem synchronisierten Umschalter
// uebernommen, und Umschalter und Paket wechseln an pforte im selben Takt (pforte nimmt das Paket, wenn ps2_mouse[24] wechselt).
`timescale 1ns / 1ps
module mer_ioctl (
    input  wire        clk,                     // clk24
    // von mer_regs (cpu_clk)
    input  wire        ld_tgl,
    input  wire        ld_on,
    input  wire        aus_in,                  // MISC b48
    input  wire        raus_in,                 // MISC b49
    input  wire        img_tgl,
    input  wire [2:0]  img,
    input  wire        maus_tgl,
    input  wire [23:0] maus_dat,
    // an den Kern
    output wire        ioctl_download,
    output wire        ioctl_wr,
    input  wire        ioctl_wait,
    output wire        modul_aus,
    output wire        modul_raus,
    output wire [2:0]  img_mounted,
    output wire [24:0] ps2_mouse,
    // zurueck nach cpu_clk (je ein Bit, die Huelle synchronisiert)
    output reg         ld_quitt = 1'b0,
    output reg         wait_r = 1'b0,           // nur zur Auskunft
    output wire        img_echo,
    output wire        maus_echo
);
    (* ASYNC_REG = "TRUE" *) reg [2:0] ld_s = 3'd0, img_s = 3'd0, m_s = 3'd0;
    reg [23:0] m_q = 24'h000008;
    (* ASYNC_REG = "TRUE" *) reg [1:0] on_s = 2'd0, aus_s = 2'd0, raus_s = 2'd0;
    reg ld_pend = 1'b0, ld_warte = 1'b0;

    assign ioctl_download = on_s[1];
    assign modul_aus      = aus_s[1];
    assign modul_raus     = raus_s[1];
    assign img_mounted    = (img_s[2] ^ img_s[1]) ? img : 3'd0;
    assign img_echo       = img_s[2];
    assign ps2_mouse      = {m_s[2], m_q};
    assign maus_echo      = m_s[2];           // wird im selben Takt neu, mit dem der Puls endet (TRUHE hat ihn dann genommen)
    // Ein Wort geht nur hinaus, solange Laden an ist und der Kern nimmt: im selben Takt, in dem ioctl_wait 0 ist (wie hps_io)
    assign ioctl_wr       = ld_pend && on_s[1] && !ioctl_wait && !ld_warte;

    always @(posedge clk) begin
        ld_s   <= {ld_s[1:0], ld_tgl};
        img_s  <= {img_s[1:0], img_tgl};
        m_s    <= {m_s[1:0], maus_tgl};
        if (m_s[2] ^ m_s[1]) m_q <= maus_dat;   // im selben Takt, in dem m_s[2] (der Umschalter an pforte) wechselt
        on_s   <= {on_s[0], ld_on};
        aus_s  <= {aus_s[0], aus_in};
        raus_s <= {raus_s[0], raus_in};
        wait_r <= ioctl_wait;
        if (ld_s[2] ^ ld_s[1]) ld_pend <= 1'b1;
        if (ioctl_wr) begin
            ld_pend  <= 1'b0;
            ld_warte <= 1'b1;                   // BOTE setzt hi_offen mit dieser Flanke: im naechsten Takt ist ioctl_wait 1
        end else if (ld_warte && !ioctl_wait) begin
            ld_warte <= 1'b0;
            ld_quitt <= ld_s[2];                // das Wort ist samt seinem grossen Byte geschrieben
        end else if (!on_s[1] && !ld_warte) begin
            // Laden aus: nichts zurueckhalten, die Quittung folgt dem Umschalter. Sonst ginge ein Wort, das bei einem Abbruch
            // haengen blieb (Frist der Anwendung), beim naechsten Laden als erstes hinaus, und der Handschlag liefe ab da um
            // ein Wort versetzt (zweite Gegenpruefung 20.11.2026). Die Anwendung schaltet vor jedem Laden einmal aus.
            ld_pend  <= 1'b0;
            ld_quitt <= ld_s[2];
        end
    end
endmodule
