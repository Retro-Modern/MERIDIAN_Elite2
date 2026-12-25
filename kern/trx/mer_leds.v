// MERIDIAN auf dem Elite II: die LED-Leiste fuer Programme und der Pegelmesser am Tonmix (Lauf 26, 21.11.2026).
//
// Warum ueber die Kern-Anwendung und nicht direkt an bling_io: der Farbspeicher der Leiste liegt im Adressraum des Hosts
// (top.v), der MERIDIAN in der Schicht 2 dahinter. Ein eigener Draht durch die Grenze waere ein neuer Anschluss an top.v
// UND layer2; der Weg ueber mer_regs ist schon da. Die Anwendung schaut in ihrem Dienst (alle 10 ms) auf GEAENDERT
// (unten) und kopiert nur, wenn sich etwas getan hat; an bling_io gibt sie nur ein Bild, das anders ist als das letzte.
// Dabei rechnet sie die Farbe in Helligkeit je LED um: die Leiste summt, wenn sie Farbkanaele per PWM dimmt (LIESMICH,
// Lauf 25) - das 5-Bit-Feld dimmt still. Ein Programm merkt davon nichts.
//
// Seite $00:CE80 des Rechners (die obere Haelfte der SID-Seite, mer_sid.v belegt nur $CE00-$CE42; clk24):
//   $CE80  RW  NUMMER   die LED, deren Farbe als naechstes kommt (0..127; bis 2026.12.24: 0..31)
//   $CE81  W   ROT      wird gemerkt
//   $CE82  W   GRUEN    wird gemerkt
//   $CE83  W   BLAU     schreibt ROT/GRUEN/BLAU in die LED NUMMER, danach NUMMER + 1 (so geht eine ganze Leiste in einem
//                       Zug: NUMMER einmal setzen, dann je LED drei Bytes)
//   $CE84  RW  LAENGE   Zahl der LEDs (1..128, 0 = 128); nach dem Einschalten 24 (wie am Pruefgeraet). Die C64U-Tastatur
//                       hat 70, dahinter sitzt das Laempchen des Hosts
//   $CE85  RW  SCHALTER b0 an (sonst dunkel)
//   $CE86  RW  HELL     Helligkeit der ganzen Leiste 0..31, nach dem Einschalten 31
//   $CE87  R   KENNUNG  $4C ("L"): die Seite ist da. Ein MERIDIAN ohne sie liest hier $FF.
//   $CE88  R   PEGEL L  Spitzenpegel des Tonmixes links im zuletzt abgeschlossenen Fenster von ~21 ms (0..255, linear:
//   $CE89  R   PEGEL R  die oberen 8 Bit des Betrags)
//   $CE8A  R   ANZAHL   so viele LEDs nimmt die Seite an: 128. Bis 2026.12.24 stand hier $FF, das heisst 32.
// Alles andere liest $FF. Die Seite gehoert nur der CPU (wie $CE00); KRAN und PINSEL sehen sie nicht.
// 128 LEDs wie in bling_io (seit 25.12.2026, fuer die Tastatur des C64 Ultimate: 70). Der Speicher ist verteiltes RAM mit
// einem Schreibport in clk24 und einem Leseport in cpu_clk. Lauf 26 kam mit 128 LEDs und 23-Bit-Pegel nicht durch den Placer
// (91,7 % LUTs) und hatte darum nur 32; Lauf 36 liegt bei 88,3 %.
// Reset des Rechners: NUMMER, LAENGE, SCHALTER, HELL gehen auf ihre Vorgaben, die Leiste also dunkel; die Farben im Speicher
// bleiben stehen (verteiltes RAM hat keinen Reset). GEAENDERT meldet sich einmal am ENDE des Resets, nicht waehrend er
// anliegt - so lange zeigt die Leiste das alte Bild weiter.
// $CE88/$CE89 kommen ohne Handschlag aus dem Tontakt: an dem Bild, an dem ein neues Fenster ankommt, kann ein Byte einmal
// halb alt, halb neu gelesen werden. Fuer eine Anzeige gleich; die Anwendung liest ihre 16 Bit zweimal.
//
// Was die Anwendung liest (mer_regs Seite A, cpu_clk):
//   farbe[23:0]  {B, G, R} der LED an rd_led (Schreiben in clk24, Lesen ohne Takt in cpu_clk)
//   stand        LAENGE, SCHALTER, HELL, und b24 GEAENDERT, b25 ECHO der Quittung
//   pegel        je Seite 16 Bit (Bits 22..7 des Betrags, Einerkomplement), das zuletzt abgeschlossene Fenster
// Uebergabe mit Quittung (Gegenpruefung 21.11.2026: ein Zaehler, den die Anwendung vergleicht, kann zwischen zwei Abfragen
// genau einmal herumlaufen, dann ginge eine Aenderung verloren). GEAENDERT wird bei jedem Schreiben auf $CE83-$CE86 gesetzt
// und am Ende eines Resets. Die Anwendung schaltet quitt_tgl um, wartet, bis ECHO gleich ist - dann ist GEAENDERT in clk24
// geloescht, und alles, was davor geschrieben wurde, steht im Speicher -, und kopiert erst danach. Ein Schreiben nach dem
// Loeschen setzt GEAENDERT wieder, also kopiert die naechste Abfrage noch einmal. Ein halb gelesener Wert (die Farben gehen
// ohne Takt herueber) wird so immer durch eine spaetere Kopie ersetzt.
`timescale 1ns / 1ps
module mer_leds (
    input  wire        clk24,
    input  wire        rst,                 // beim Einschalten und mit dem Reset des Rechners: ein neues Programm faengt dunkel an
    input  wire        cpu_we,              // ein Takt: die CPU schreibt cpu_din nach $CE80 + cpu_adr
    input  wire [6:0]  cpu_adr,
    input  wire [7:0]  cpu_din,
    output reg  [7:0]  cpu_q,               // kombinatorisch aus cpu_adr
    // Ton (mclk), der Mix
    input  wire        mclk,
    input  wire        snd_en,              // ein Tonrahmen
    input  wire signed [23:0] snd_l,
    input  wire signed [23:0] snd_r,
    // Anwendung (cpu_clk)
    input  wire        cpu_clk,
    input  wire [6:0]  rd_led,
    input  wire        quitt_tgl,           // jede Aenderung: GEAENDERT loeschen
    output wire [23:0] farbe,
    output reg  [31:0] stand = 32'd0,       // {6'd0, ECHO, GEAENDERT, HELL, SCHALTER, LAENGE}
    output reg  [31:0] pegel = 32'd0        // {R, L}
);
    // ---- Seite der CPU
    reg  [6:0] nummer = 7'd0;
    reg  [7:0] rot = 8'd0, gruen = 8'd0;
    reg  [7:0] laenge = 8'd24;                // 1..128
    reg        an = 1'b0;
    reg  [4:0] hell = 5'd31;
    reg        geaendert = 1'b1;            // nach dem Einschalten einmal kopieren
    reg        rst_d = 1'b1;
    (* ASYNC_REG = "TRUE" *) reg [2:0] q_s = 3'b000;
    (* ram_style = "distributed" *) reg [23:0] mem [0:127];
    integer z;
    initial for (z = 0; z < 128; z = z + 1) mem[z] = 24'h000000;
    wire schreibt = cpu_we && cpu_adr >= 7'h03 && cpu_adr <= 7'h06;
    always @(posedge clk24) begin
        q_s <= {q_s[1:0], quitt_tgl};
        rst_d <= rst;
        if (cpu_we) begin
            case (cpu_adr)
                7'h00: nummer <= cpu_din[6:0];
                7'h01: rot <= cpu_din;
                7'h02: gruen <= cpu_din;
                7'h03: begin mem[nummer] <= {cpu_din, gruen, rot}; nummer <= nummer + 7'd1; end
                7'h04: laenge <= (cpu_din == 8'd0 || cpu_din > 8'd128) ? 8'd128 : cpu_din;
                7'h05: an <= cpu_din[0];
                7'h06: hell <= cpu_din[4:0];
                default: ;
            endcase
        end
        // Quittung loeschen, ein Schreiben im selben Takt gewinnt; das Ende eines Resets meldet sich einmal
        if (schreibt || (rst_d && !rst)) geaendert <= 1'b1;
        else if (q_s[2] != q_s[1]) geaendert <= 1'b0;
        if (rst) begin nummer <= 7'd0; laenge <= 8'd24; an <= 1'b0; hell <= 5'd31; end
    end
    assign farbe = mem[rd_led];

    // ---- Pegel (mclk): Spitze des Betrags je Fenster von 1024 Tonrahmen (bei 48 kHz 21 ms)
    // Schmal gebaut, weil der Chip voll ist (Lauf 26 kam mit 23 Bit nicht durch den Placer, 91,7 % LUTs): nur die oberen
    // 16 Bit, der Betrag als Einerkomplement (um 1 zu klein bei negativen Werten - fuer eine Anzeige gleich), und das neue
    // Fenster beginnt mit dem Wert, der das alte schliesst, statt ihn noch in die alte Spitze zu nehmen.
    reg  [15:0] spitze_l = 16'd0, spitze_r = 16'd0;
    reg  [15:0] fenster_l = 16'd0, fenster_r = 16'd0;
    reg   [9:0] n_rahmen = 10'd0;
    wire [15:0] betrag_l = snd_l[23] ? ~snd_l[22:7] : snd_l[22:7];
    wire [15:0] betrag_r = snd_r[23] ? ~snd_r[22:7] : snd_r[22:7];
    always @(posedge mclk) if (snd_en) begin
        n_rahmen <= n_rahmen + 10'd1;
        if (n_rahmen == 10'd1023) begin fenster_l <= spitze_l; fenster_r <= spitze_r; end
        spitze_l <= (n_rahmen == 10'd1023 || betrag_l > spitze_l) ? betrag_l : spitze_l;
        spitze_r <= (n_rahmen == 10'd1023 || betrag_r > spitze_r) ? betrag_r : spitze_r;
    end
    // nach clk24 fuer die CPU und nach cpu_clk fuer die Anwendung (je zwei Stufen, ohne Handschlag: siehe Kopf)
    (* ASYNC_REG = "TRUE" *) reg [7:0] pl24_1 = 8'd0, pl24_2 = 8'd0, pr24_1 = 8'd0, pr24_2 = 8'd0;
    always @(posedge clk24) begin pl24_1 <= fenster_l[15:8]; pl24_2 <= pl24_1; pr24_1 <= fenster_r[15:8]; pr24_2 <= pr24_1; end
    (* ASYNC_REG = "TRUE" *) reg [31:0] st_1 = 32'd0, pg_1 = 32'd0;
    always @(posedge cpu_clk) begin
        // ECHO ist der Stand der Quittung, den clk24 schon verarbeitet hat (q_s[2]); GEAENDERT ist dann schon aktuell
        st_1 <= {6'd0, q_s[2], geaendert, 3'd0, hell, 7'd0, an, laenge};
        stand <= st_1;
        pg_1 <= {fenster_r, fenster_l};
        pegel <= pg_1;
    end

    always @(*) begin
        case (cpu_adr)
            7'h00:   cpu_q = {1'd0, nummer};
            7'h04:   cpu_q = laenge;
            7'h05:   cpu_q = {7'd0, an};
            7'h06:   cpu_q = {3'd0, hell};
            7'h07:   cpu_q = 8'h4C;
            7'h08:   cpu_q = pl24_2;
            7'h09:   cpu_q = pr24_2;
            7'h0A:   cpu_q = 8'd128;
            default: cpu_q = 8'hFF;
        endcase
    end
endmodule
