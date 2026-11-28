// MERIDIAN auf dem Elite II / der C64U: die 256 KB Chip-RAM im DDR2, hinter zwei Zwischenspeichern.
//
// Warum: 256 KB Block-RAM hat der XC7A50T neben dem Host nicht (Probebau Variante A: 184 von 150 BRAM18).
// Der DDR2 des Hosts antwortet eine Zeile von 16 Byte in 0,3 bis 0,85 us (Port c_*, ui_clk 75 MHz), der
// MERIDIAN erwartet sein Byte aber einen Takt nach der Adresse. Also:
//
//   Port A (CPU, LOTSE, ORGEL, KRAN, BOTE; ein Zugriff je Takt): 8 KB, direkt abgebildet, Zeilen zu 16 Byte,
//     Schreiben durch (ohne Zeile anzulegen). a_treffer sagt kombinatorisch, ob die Zeile zu a_addr da ist;
//     meridian_core gibt einen Lesetakt nur mit Treffer her, sonst wartet der Kunde (CPU ueber RDY, die
//     DMA-Kunden bekommen ihr gnt spaeter). Ein Fehlgriff zur Zeit ist unterwegs. NUR WER LIEST, WARTET:
//     Bildtakt, ORGEL-Takt und Raster laufen weiter - anders als bei zxnext, wo die ganze Maschine steht.
//     Bei uns hiesse das: der Ton wird mit jedem Fehlgriff tiefer.
//   Port B (PINSEL, nur lesend): 16 KB, direkt abgebildet, fuer Zeichensatz und Muster (verstreut, je Zeichen
//     1 bzw. 4 Byte); was fortlaufend kommt, geht in den Strompuffer (unten). b_warten haelt
//     PINSELs Leseablauf an; PINSEL rendert eine Zeile waehrend der vorigen und hat Luft - solange die
//     Muster im Zwischenspeicher bleiben.
//   Vorauslesen (b_vl, 21.11.2026): PINSEL wartet jeden Fehlgriff einzeln ab; eine Kachelreihe mit vielen
//     neuen Mustern (Titelbild von Luftkutsche: bis 17 in einer Zeile) kostet so 17 x die Antwortzeit. PINSEL
//     kennt die Kachelnummern aber vorher und nennt die Musterzeilen bis zu acht Kacheln voraus; sie gehen mit
//     niedrigstem Vorrang in die Plaetze fuer B, hoechstens drei zugleich. Das alte Vorausholen
//     fuer B ist weg (siehe bei nl).
//   Strompuffer (b_strom, 21.11.2026): was PINSEL fortlaufend liest (Kachelnummern, Zeichen, Bitmaps), geht in
//     16 eigene Zeilen statt in die 16 KB. Luftkutsche liest je Bild 17,5 KB verschiedene Zeilen, davon 5,6 KB
//     Karten; die Karten verdraengten die Muster, und am Anfang jeder Kachelreihe wartete PINSEL bis zu
//     ~600 Takte auf sie - die Zeile wurde nicht fertig, hinten stand die vorige (Streifen, Platine und
//     Simulation). Mit dem Strompuffer bleiben die Muster liegen (Simulation der Adressfolge: Fehlgriffe
//     bei Mustern 886 -> 32 in zwei Bildern, je Zeile hoechstens 4 statt 22). Platz = Zeile[2:0] und
//     Zeile[3] ^ Adressbit 12: zwei Karten im ueblichen Abstand von 4 KB (64 x 32 Kacheln) liegen dann in
//     getrennten Haelften und verdraengen sich nicht.
//
// Reihenfolge ist alles: Schreibzugriffe und Zeilenauftraege gehen durch EINE Warteschlange in den ui_clk
// und dort in dieser Reihenfolge an den DDR2 (der Host haelt c_* in der Reihenfolge, strict ordering).
// Eine Zeile, die geholt wird, nachdem geschrieben wurde, enthaelt das Geschriebene also.
//   - Schreiben auf eine Zeile von A, die gerade geholt wird: die geholte Zeile kann das Byte noch nicht
//     haben. Sie wird dann nicht gueltig ("verdorben") und beim naechsten Zugriff neu geholt, hinter dem
//     Schreibauftrag.
//   - Schreiben auf eine Zeile, die B haelt: der Auftrag traegt das mit (upd_b), und der ui-Teil schreibt
//     das Byte in der Reihenfolge der Auftraege auch in B. Bis dahin sieht PINSEL einige 100 ns das alte
//     Byte - fuer ein Bild unerheblich.
//
// Beim Start wird das Chip-RAM im DDR2 einmal genullt (FEGEN), wie das Block-RAM des MiSTer-Kerns beim
// Laden. bereit (clk) steht danach; vorher sollte der Rechner im Reset bleiben.
`timescale 1ns / 1ps
module mer_chipram #(
    parameter [26:0] BASE_W = 27'h0800000,     // Wortadresse (16 Bit) im DDR2 = Byte 0x01000000
    parameter        FEGEN  = 1
) (
    input  wire        clk,                    // 24 MHz, Takt des Rechners
    input  wire        rst,                    // nur beim Einschalten: Zwischenspeicher leer
    output reg         bereit = 1'b0,
    // Port A
    input  wire [17:0] a_addr,
    input  wire        a_re,
    input  wire        a_we,
    input  wire [7:0]  a_din,
    output wire        a_treffer,
    output reg         a_platz = 1'b0,
    output wire [7:0]  a_q,
    // Port B
    input  wire [17:0] b_addr,
    input  wire        b_re,
    input  wire        b_strom,                // dieser Zugriff gehoert zu einem Strom (siehe Kopf)
    output wire        b_warten,
    output wire [7:0]  b_q,
    input  wire [17:0] b_vl_addr,             // PINSEL nennt eine Musterzeile, die gleich gebraucht wird
    input  wire        b_vl,
    output wire        b_vl_ok,                // da, unterwegs oder jetzt bestellt
    // DDR2 des Hosts (ui_clk)
    input  wire        ui_clk,
    input  wire        ui_rst,
    output reg  [26:0] c_addr = 27'd0,
    output reg  [2:0]  c_cmd = 3'd1,
    output wire        c_en,
    input  wire        c_rdy,
    output reg  [127:0] c_wdf_data = 128'd0,
    output reg  [15:0] c_wdf_mask = 16'hFFFF,
    output wire        c_wdf_wren,
    input  wire [127:0] c_rd_data,
    input  wire        c_rd_valid,
    // Zaehler (clk) fuer Simulation und Inbetriebnahme
    output reg  [31:0] n_fehl_a = 32'd0,       // Zeilen fuer A geholt
    output reg  [31:0] n_fehl_b = 32'd0,       // Zeilen fuer B geholt, weil PINSEL wartete
    output reg  [31:0] n_vorhol = 32'd0,       // Zeilen fuer B vorausgeholt
    output wire [31:0] n_fremd,                // Fertigmeldungen fuer A: [15:0] Zeile != angeforderte, [31:16] ohne Anforderung
    output reg  [31:0] n_paar = 32'd0,         // die letzte abweichende: {4'd0, angefordert[13:0], gemeldet[13:0]}
    output reg  [31:0] n_schreib = 32'd0,      // Schreibzugriffe
    output reg  [31:0] n_verdorben = 32'd0,    // geholte Zeilen von A, die wegen Schreibens nicht galten
    output reg  [31:0] n_ueberlauf = 32'd0     // Schreibzugriffe ohne Platz (darf nie > 0 sein)
);
    localparam [1:0] ART_SCHREIB = 2'd0, ART_A = 2'd1, ART_B = 2'd2, ART_S = 2'd3;

    // ================================================================ Warteschlange clk -> ui_clk
    // {Art, Adresse, Daten, upd_b, upd_s}
    wire        q_voll, q_fastvoll, q_leer;
    wire [29:0] q_dout;
    reg         q_rd = 1'b0;
    reg         q_we;
    reg  [29:0] q_din;
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"), .FIFO_WRITE_DEPTH(32), .WRITE_DATA_WIDTH(30), .READ_DATA_WIDTH(30),
        .READ_MODE("fwft"), .CDC_SYNC_STAGES(2), .FIFO_READ_LATENCY(0), .PROG_FULL_THRESH(24),
        .USE_ADV_FEATURES("0002")
    ) q (
        .rst(rst), .wr_clk(clk), .wr_en(q_we), .din(q_din), .full(q_voll), .prog_full(q_fastvoll),
        .rd_clk(ui_clk), .rd_en(q_rd), .dout(q_dout), .empty(q_leer),
        .sleep(1'b0), .injectdbiterr(1'b0), .injectsbiterr(1'b0),
        .almost_empty(), .almost_full(), .data_valid(), .dbiterr(), .overflow(), .prog_empty(),
        .rd_data_count(), .rd_rst_busy(), .sbiterr(), .underflow(), .wr_ack(), .wr_data_count(), .wr_rst_busy()
    );

    // Meldung "Zeile fertig" aus dem ui_clk: Wechselbit, Art und Zeile. Zwischen zwei Meldungen liegen
    // mindestens 16 ui-Takte (das Kopieren), 5 Takte von clk - genug fuer zwei Synchronisierstufen.
    reg         d_tgl = 1'b0;
    reg  [1:0]  d_art = 2'd0;
    reg  [13:0] d_line = 14'd0;
    reg         f_fertig = 1'b0;                    // ui: Fegen fertig
    (* ASYNC_REG = "TRUE" *) reg [2:0] d_s = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] f_s = 2'd0;
    wire        d_ev = d_s[2] ^ d_s[1];
    wire        d_ev_a = d_ev && d_art == ART_A;
    wire        d_ev_b = d_ev && d_art == ART_B;
    wire        d_ev_s = d_ev && d_art == ART_S;

    // ================================================================ Port A (clk)
    wire [8:0]  ai = a_addr[12:4];
    wire [4:0]  at = a_addr[17:13];
    // Kennung und Gueltig-Bit zusammen im LUT-RAM ({gueltig, Kennung}); als 512 einzelne Register
    // kostete allein das Gueltig-Bit mit seinen Decodern einige hundert LUTs.
    (* ram_style = "distributed" *) reg [5:0] a_tv [0:511];
    wire [5:0]  a_tv_i = a_tv[ai];
    assign a_treffer = a_tv_i[5] && (a_tv_i[4:0] == at);

    // a_mem (unten, xpm_memory_tdpram): gelesen wird NUR bei Treffer, nie im selben Takt wie geschrieben, und
    // beide Ports NO_CHANGE. Gesehen auf der Platine mit Lauf 14 (20.11.2026, ZEILENTEST): bei etwa 0,14 % der
    // geholten Zeilen galt die Zeile als da, hielt aber noch den alten Inhalt ihres Platzes (die Zeile 8 KB
    // davor); fast nur Zeilen mit Adressbit 6 (und meist 5) gesetzt. Die Simulation war fehlerfrei. Bis Lauf 15
    // war a_mem abgeleitet, und Vivado machte daraus beide Male dasselbe: der clk-Port READ_FIRST mit Freigabe
    // fest 1 (Lauf 15 hatte die Lesefreigabe nur im Register dahinter). Wer auf eine Zeile wartet, zeigt mit
    // a_addr genau auf die Zeile, die das Kopierwerk im ui_clk gerade schreibt; bei READ_FIRST gilt dafuer die
    // Sonderregel "address overlap" (UG473 v1.14, RDADDR_COLLISION_HWCONFIG: A14-A8 gleich, A8 ist hier
    // Adressbit 6). Laut UG473 gelingt das Schreiben trotzdem - die Ursache ist also NICHT belegt; dies nimmt
    // die verdaechtige Ueberschneidung weg. Ob es hilft, zeigt ZEILENTEST auf der Platine (LIESMICH).
    // Als XPM und nicht abgeleitet, weil nur so Schreibmodus und Freigabe im Block-RAM selbst feststehen.
    wire [7:0]  a_rd;
    reg  [7:0]  a_bypd = 8'd0;
    reg         a_byp = 1'b0;
    wire        a_lesen = a_re && a_treffer && !a_we;
    wire        a_schr  = a_we && a_treffer;
    always @(posedge clk) begin
        a_byp  <= a_we;                             // beim Schreiben liefert der Port die neuen Daten
        a_bypd <= a_din;
    end
    assign a_q = a_byp ? a_bypd : a_rd;

    reg         a_pend = 1'b0, a_verd = 1'b0;
    reg  [9:0]  lo_i = 10'd0;
    reg         lo_an = 1'b1;
    reg  [13:0] a_pline = 14'd0;
    reg  [15:0] n_fremd_l = 16'd0, n_ohne = 16'd0;
    assign n_fremd = {n_ohne, n_fremd_l};
    wire        a_pl_gleich = a_addr[17:4] == a_pline;
    wire        a_hol = a_re && !a_treffer && !a_pend && !q_fastvoll && bereit;

    // ================================================================ Port B (clk)
    wire [13:0] bl = b_addr[17:4];
    wire [9:0]  bi = bl[9:0];
    wire [3:0]  bt = bl[13:10];
    (* ram_style = "distributed" *) reg [4:0] b_tv [0:1023];
    wire [4:0]  b_tv_i = b_tv[bi];
    wire        b_treffer = b_tv_i[4] && (b_tv_i[3:0] == bt);

    // ---- Strompuffer: 16 Zeilen, {gueltig, unterwegs, Zeile} je Platz in Registern
    function [3:0] s_platz(input [13:0] l);
        s_platz = {l[3] ^ l[8], l[2:0]};
    endfunction
    reg  [15:0] s_gueltig = 16'd0, s_unterwegs = 16'd0;
    // ein Schreibport (Holen), vier Leseports: als LUT-RAM in vier Kopien billiger als 16 x 14 Register mit Multiplexern
    (* ram_style = "distributed" *) reg [13:0] s_zeile [0:15];
    integer     si;
    initial for (si = 0; si < 16; si = si + 1) s_zeile[si] = 14'd0;
    wire [3:0]  sp = s_platz(bl);
    wire        s_treffer = s_gueltig[sp] && s_zeile[sp] == bl;
    wire        s_frei = !s_unterwegs[sp];                      // der Platz wartet nicht schon auf eine Zeile
    assign b_warten = b_re && !(b_strom ? s_treffer : b_treffer);

    (* ram_style = "block" *) reg [7:0] b_mem [0:16383];
    // s_mem (unten, xpm): im Block-RAM - der Chip ist bei den LUTs voll (Lauf 27), RAMB18 ist noch frei
    wire [7:0]  s_q;
    reg  [7:0]  b_qm = 8'd0;
    reg         q_aus_s = 1'b0;
    always @(posedge clk) if (!b_warten) b_qm <= b_mem[b_addr[13:0]];
    always @(posedge clk) if (p_s || p_sv) s_zeile[p_sp] <= p_sl;
    always @(posedge clk) if (!b_warten) q_aus_s <= b_strom;
    assign b_q = q_aus_s ? s_q : b_qm;

    // bis zu vier Zeilen fuer B unterwegs (Nachfrage und Vorausholen)
    reg  [3:0]  bs_v = 4'd0;
    reg  [13:0] bs_l0 = 14'd0, bs_l1 = 14'd0, bs_l2 = 14'd0, bs_l3 = 14'd0;
    function idx_belegt(input [9:0] i, input [3:0] v, input [13:0] l0, input [13:0] l1, input [13:0] l2, input [13:0] l3);
        idx_belegt = (v[0] && l0[9:0] == i) || (v[1] && l1[9:0] == i) || (v[2] && l2[9:0] == i) || (v[3] && l3[9:0] == i);
    endfunction
    wire        bs_frei = (bs_v != 4'hF);
    wire [1:0]  bs_neu = !bs_v[0] ? 2'd0 : !bs_v[1] ? 2'd1 : !bs_v[2] ? 2'd2 : 2'd3;
    wire        b_bel  = idx_belegt(bi, bs_v, bs_l0, bs_l1, bs_l2, bs_l3);
    // b_tv hat einen Schreibport: in einem Takt mit Fertigmeldung fuer B wird keine Zeile angefordert
    wire        b_hol  = b_warten && !b_strom && !b_bel && bs_frei && !q_fastvoll && bereit && !d_ev_b;
    wire        s_hol  = b_warten && b_strom && s_frei && !q_fastvoll && bereit && !d_ev_s;
    // Vorausholen nur im Strom: am Anfang einer Zeile die naechste, in der Mitte die uebernaechste. Ausserhalb des
    // Stroms (Zeichensatz, Muster) liest PINSEL je Zeichen 1 bzw. 4 Byte; die Zeile dahinter gehoert einem anderen
    // Zeichen. Das fruehere Vorausholen dort holte fast nur Unbrauchbares und verdraengte Gebrauchtes (Gegenpruefung
    // 21.11.2026) - und kostete einen Leseport an b_tv, den jetzt das Vorauslesen braucht (Chip voll, Lauf 27).
    wire [13:0] nl  = bl + 14'd1 + {13'd0, b_addr[3]};
    wire [3:0]  nsp = s_platz(nl);
    wire        s_vor = b_re && b_strom && s_treffer && b_addr[2:0] == 3'd0 && !(s_gueltig[nsp] && s_zeile[nsp] == nl) &&
                        !s_unterwegs[nsp] && !q_fastvoll && bereit && !d_ev_s;

    // Vorauslesen fuer PINSEL: eine Zeile, die weder da noch unterwegs ist und deren Platz frei ist
    wire [13:0] vl  = b_vl_addr[17:4];
    wire [4:0]  b_tv_v = b_tv[vl[9:0]];
    wire        v_da  = b_tv_v[4] && (b_tv_v[3:0] == vl[13:10]);
    wire        v_bel = idx_belegt(vl[9:0], bs_v, bs_l0, bs_l1, bs_l2, bs_l3);
    // Vorauslesen nur, solange hoechstens zwei Plaetze belegt sind: einer bleibt der Nachfrage, und vor einem Fehlgriff der CPU
    // liegen im DDR2 hoechstens drei Vorlesezeilen (Gegenpruefung 21.11.2026; die Auftraege gehen in Reihenfolge hinaus)
    wire        bs_wenig = !(bs_v[0] & bs_v[1] & bs_v[2]) && !(bs_v[0] & bs_v[1] & bs_v[3]) &&
                           !(bs_v[0] & bs_v[2] & bs_v[3]) && !(bs_v[1] & bs_v[2] & bs_v[3]);   // hoechstens zwei belegt
    wire        b_vv  = b_vl && !v_da && !v_bel && bs_wenig && !q_fastvoll && bereit && !d_ev_b;

    // haelt B die Zeile, auf die A schreibt? (auch eine, die gerade kommt)
    wire [4:0]  b_tv_a = b_tv[a_addr[13:4]];
    wire        a_upd_b = (b_tv_a[3:0] == a_addr[17:14]);
    // und der Strompuffer? (gueltig oder unterwegs: das Byte geht in der Reihenfolge der Auftraege hinterher)
    wire [3:0]  asp = s_platz(a_addr[17:4]);
    wire        a_upd_s = (s_gueltig[asp] || s_unterwegs[asp]) && s_zeile[asp] == a_addr[17:4];

    // ================================================================ ein Auftrag je Takt
    // Vorrang: Schreiben (immer, Platz sagt a_platz vorher), Zeile fuer A, Zeile fuer B bzw. den Strom (ein
    // Zugriff von PINSEL ist das eine oder das andere), Vorausholen.
    wire        p_schreib = a_we;
    wire        p_a  = !p_schreib && a_hol;
    wire        p_b  = !p_schreib && !a_hol && b_hol;
    wire        p_s  = !p_schreib && !a_hol && s_hol;
    wire        p_sv = !p_schreib && !a_hol && !s_hol && s_vor;
    wire        p_vv = !p_schreib && !a_hol && !b_hol && !s_hol && !s_vor && b_vv;
    // ok auch, wenn der Platz von einer anderen Zeile belegt ist: dann faellt dieses Vorauslesen aus (selten), statt
    // dass ein voller Zeilenvergleich gegen die vier Plaetze LUTs kostet
    assign b_vl_ok = v_da || v_bel || p_vv;
    wire [13:0] p_bl = p_b ? bl : vl;
    wire [13:0] p_sl = p_s ? bl : nl;
    wire [3:0]  p_sp = p_s ? sp : nsp;
    always @(*) begin
        q_we  = p_schreib || p_a || p_b || p_s || p_sv || p_vv;
        q_din = p_schreib      ? {ART_SCHREIB, a_addr, a_din, a_upd_b, a_upd_s} :
                p_a            ? {ART_A, a_addr[17:4], 4'd0, 8'd0, 2'b00} :
                (p_s || p_sv)  ? {ART_S, p_sl, 4'd0, 8'd0, 2'b00} :
                                 {ART_B, p_bl, 4'd0, 8'd0, 2'b00};
    end

    always @(posedge clk) begin
        d_s <= {d_s[1:0], d_tgl};
        f_s <= {f_s[0], f_fertig};
        // Kennungen loeschen (das LUT-RAM ist nach dem Laden ohnehin 0; nach rst wieder)
        if (rst) begin lo_i <= 10'd0; lo_an <= 1'b1; end
        else if (lo_an) begin lo_i <= lo_i + 10'd1; if (lo_i == 10'h3FF) lo_an <= 1'b0; end
        bereit  <= f_s[1] && !rst && !lo_an;
        a_platz <= !q_fastvoll && bereit;

        // ---- A: Zeile anfordern, fertig, verdorben
        if (lo_an) begin
            a_tv[lo_i[8:0]] <= 6'd0;
        end else if (p_a) begin
            a_tv[ai]  <= {1'b0, at};
            a_pend    <= 1'b1;
            a_pline   <= a_addr[17:4];
            a_verd    <= 1'b0;
        end else if (d_ev_a) begin
            // Gueltig wird nur eine Zeile, die gerade angefordert ist (a_pend), und nur, wenn die Meldung genau
            // sie nennt. Platine, 20.11.2026 (ZWEIMAL, DAZWISCHEN): ~0,1 % der Zeilen galten als da und hielten
            // dauerhaft den alten Inhalt ihres Platzes; in jeder Fehlzeile war je Bau ein bestimmtes Adressbit
            // gesetzt (Lauf 14 Bit 6, Lauf 16 Bit 4). Das passt zu einer Meldung, die eine spaetere Zeile nennt
            // als die geholte - belegt ist es nicht, darum zaehlen n_fremd/n_ohne mit. Weicht sie ab, bleibt die
            // Zeile ungueltig und wird neu angefordert. Kommen Meldungen ohne eigenen Auftrag (n_ohne > 0), ist
            // auch das nicht dicht: die echte Antwort kann dann noch unterwegs sein.
            if (a_pend && d_line == a_pline)
                a_tv[a_pline[8:0]] <= {!(a_verd || (a_we && a_pl_gleich)), a_pline[13:9]};
            a_pend <= 1'b0;
            if (a_verd || (a_we && a_pl_gleich)) n_verdorben <= n_verdorben + 32'd1;
        end
        if (a_we && a_pend && a_pl_gleich) a_verd <= 1'b1;

        // ---- B: Zeile anfordern (Nachfrage oder voraus), fertig
        if (lo_an) b_tv[lo_i] <= 5'd0;
        else if (d_ev_b) b_tv[d_line[9:0]] <= {1'b1, d_line[13:10]};
        else if (p_b || p_vv) b_tv[p_bl[9:0]] <= {1'b0, p_bl[13:10]};
        if (p_b || p_vv) begin
            bs_v[bs_neu] <= 1'b1;
            case (bs_neu)
                2'd0: bs_l0 <= p_bl;
                2'd1: bs_l1 <= p_bl;
                2'd2: bs_l2 <= p_bl;
                default: bs_l3 <= p_bl;
            endcase
        end
        // ---- Strom: Platz belegen, fertig
        if (p_s || p_sv) begin
            s_unterwegs[p_sp] <= 1'b1; s_gueltig[p_sp] <= 1'b0;
        end
        if (d_ev_s && s_unterwegs[s_platz(d_line)] && s_zeile[s_platz(d_line)] == d_line) begin
            s_unterwegs[s_platz(d_line)] <= 1'b0; s_gueltig[s_platz(d_line)] <= 1'b1;
        end
        if (d_ev_b) begin
            if (bs_v[0] && bs_l0 == d_line) bs_v[0] <= 1'b0;
            if (bs_v[1] && bs_l1 == d_line) bs_v[1] <= 1'b0;
            if (bs_v[2] && bs_l2 == d_line) bs_v[2] <= 1'b0;
            if (bs_v[3] && bs_l3 == d_line) bs_v[3] <= 1'b0;
        end

        // ---- Zaehler
        if (p_a) n_fehl_a <= n_fehl_a + 32'd1;
        if (p_b || p_s) n_fehl_b <= n_fehl_b + 32'd1;
        if (p_sv || p_vv) n_vorhol <= n_vorhol + 32'd1;
        if (d_ev_a && d_line != a_pline) begin
            n_fremd_l <= n_fremd_l + 16'd1;
            n_paar    <= {4'd0, a_pline, d_line};
        end
        if (d_ev_a && !a_pend) n_ohne <= n_ohne + 16'd1;
        // n_schreib zaehlt nicht mehr (Lauf 27: LUTs); bleibt 0
        if (a_we && q_voll) n_ueberlauf <= n_ueberlauf + 32'd1;

        if (rst) begin
            bs_v <= 4'd0; a_pend <= 1'b0; a_verd <= 1'b0;
            s_gueltig <= 16'd0; s_unterwegs <= 16'd0;
        end
    end

    // ================================================================ ui_clk: Auftraege an den DDR2
    // Eingang in Reihenfolge; Lesen ohne auf die Daten zu warten (bis zu vier unterwegs), die Antworten
    // kommen in Reihenfolge zurueck. Eine Erledigt-Liste in derselben Reihenfolge sagt, was mit jeder
    // Antwort geschieht (in A oder B kopieren) und wann ein Byte in B nachzutragen ist.
    localparam [1:0] K_UPD = 2'd0, K_A = 2'd1, K_B = 2'd2, K_S = 2'd3;
    reg         c_en_i = 1'b0, c_wr_i = 1'b0;
    assign c_en = c_en_i;
    assign c_wdf_wren = c_wr_i;

    wire [1:0]  qa  = q_dout[29:28];
    wire [17:0] qad = q_dout[27:10];
    wire [7:0]  qd  = q_dout[9:2];
    wire        qub = q_dout[1];
    wire        qus = q_dout[0];

    // Erledigt-Liste: {Art, Zeile, Versatz, Daten, nach B, in den Strom}
    (* ram_style = "distributed" *) reg [29:0] kq [0:7];
    reg  [2:0]  kq_w = 3'd0, kq_r = 3'd0;
    reg  [3:0]  kq_n = 4'd0;
    // Antworten des DDR2
    (* ram_style = "distributed" *) reg [127:0] rq [0:3];
    reg  [1:0]  rq_w = 2'd0, rq_r = 2'd0;
    reg  [2:0]  rq_n = 3'd0;
    reg  [2:0]  nf = 3'd0;                          // Lesen unterwegs (ausgegeben, noch nicht kopiert)

    reg         fegen = (FEGEN != 0);
    reg  [13:0] f_line = 14'd0;

    // Kopierwerk
    reg         cp_an = 1'b0;
    reg  [3:0]  cp_i = 4'd0;
    reg  [127:0] cp_d = 128'd0;
    reg  [1:0]  cp_art = 2'd0;
    reg  [13:0] cp_line = 14'd0;
    reg         ua_we = 1'b0, ub_we = 1'b0;
    reg  [12:0] ua_adr = 13'd0;
    reg  [13:0] ub_adr = 14'd0;
    reg         us_we = 1'b0;
    reg  [7:0]  us_adr = 8'd0;
    reg  [7:0]  u_dat = 8'd0;
    always @(posedge ui_clk) begin
        if (ub_we) b_mem[ub_adr] <= u_dat;
    end

    // a_mem: Port A im clk (Rechner), Port B im ui_clk (Kopierwerk, nur schreibend). Siehe oben bei Port A.
    xpm_memory_tdpram #(
        .MEMORY_SIZE(65536), .MEMORY_PRIMITIVE("block"), .CLOCKING_MODE("independent_clock"),
        .ADDR_WIDTH_A(13), .READ_DATA_WIDTH_A(8), .WRITE_DATA_WIDTH_A(8), .BYTE_WRITE_WIDTH_A(8),
        .READ_LATENCY_A(1), .WRITE_MODE_A("no_change"),
        .ADDR_WIDTH_B(13), .READ_DATA_WIDTH_B(8), .WRITE_DATA_WIDTH_B(8), .BYTE_WRITE_WIDTH_B(8),
        .READ_LATENCY_B(1), .WRITE_MODE_B("no_change"),
        .USE_MEM_INIT(0), .MEMORY_INIT_FILE("none"), .ECC_MODE("no_ecc"), .SIM_ASSERT_CHK(0)
    ) a_mem (
        .clka(clk), .rsta(1'b0), .ena(a_schr || a_lesen), .regcea(1'b1), .wea(a_schr), .addra(a_addr[12:0]),
        .dina(a_din), .douta(a_rd),
        .clkb(ui_clk), .rstb(1'b0), .enb(ua_we), .regceb(1'b1), .web(ua_we), .addrb(ua_adr),
        .dinb(u_dat), .doutb(),
        .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0), .injectsbiterrb(1'b0), .injectdbiterrb(1'b0),
        .sbiterra(), .dbiterra(), .sbiterrb(), .dbiterrb()
    );

    // s_mem: Port A liest im clk (wie b_qm nur ohne b_warten), Port B schreibt im ui_clk; beide NO_CHANGE wie a_mem
    xpm_memory_tdpram #(
        .MEMORY_SIZE(2048), .MEMORY_PRIMITIVE("block"), .CLOCKING_MODE("independent_clock"),
        .ADDR_WIDTH_A(8), .READ_DATA_WIDTH_A(8), .WRITE_DATA_WIDTH_A(8), .BYTE_WRITE_WIDTH_A(8),
        .READ_LATENCY_A(1), .WRITE_MODE_A("no_change"),
        .ADDR_WIDTH_B(8), .READ_DATA_WIDTH_B(8), .WRITE_DATA_WIDTH_B(8), .BYTE_WRITE_WIDTH_B(8),
        .READ_LATENCY_B(1), .WRITE_MODE_B("no_change"),
        .USE_MEM_INIT(0), .MEMORY_INIT_FILE("none"), .ECC_MODE("no_ecc"), .SIM_ASSERT_CHK(0)
    ) s_mem (
        .clka(clk), .rsta(1'b0), .ena(!b_warten), .regcea(1'b1), .wea(1'b0), .addra({sp, b_addr[3:0]}),
        .dina(8'd0), .douta(s_q),
        .clkb(ui_clk), .rstb(1'b0), .enb(us_we), .regceb(1'b1), .web(us_we), .addrb(us_adr),
        .dinb(u_dat), .doutb(),
        .sleep(1'b0), .injectsbiterra(1'b0), .injectdbiterra(1'b0), .injectsbiterrb(1'b0), .injectdbiterrb(1'b0),
        .sbiterra(), .dbiterra(), .sbiterrb(), .dbiterrb()
    );

`ifdef VERILATOR
    integer koll_alt = 0, koll_jetzt = 0, koll_nah = 0;
    final $display("mer_chipram: Port A an der Zeile des Kopierwerks: nach alter Regel %0d, jetzt %0d (64 Byte weit %0d)",
                   koll_alt, koll_jetzt, koll_nah);
`endif
    wire [29:0] kq_kopf = kq[kq_r];
    wire        kq_push_upd, kq_push_fill;
    wire        ausgeben = !c_en_i && !fegen && f_fertig && !q_leer && kq_n <= 4'd6 &&
                           (qa == ART_SCHREIB || nf < 3'd4);
    wire        kq_pop = !cp_an && kq_n != 4'd0 && (kq_kopf[29:28] == K_UPD || rq_n != 3'd0);
    wire        kq_push = ausgeben && (qa != ART_SCHREIB || qub || qus);
    wire        cp_ende = cp_an && cp_i == 4'd15;

    always @(posedge ui_clk) begin
        q_rd <= 1'b0;
        ua_we <= 1'b0;
        ub_we <= 1'b0;
        us_we <= 1'b0;
        if (ui_rst) begin
            c_en_i <= 1'b0; c_wr_i <= 1'b0; kq_w <= 3'd0; kq_r <= 3'd0; kq_n <= 4'd0;
            rq_w <= 2'd0; rq_r <= 2'd0; rq_n <= 3'd0; nf <= 3'd0; cp_an <= 1'b0;
            fegen <= (FEGEN != 0); f_line <= 14'd0; f_fertig <= (FEGEN == 0);
        end else begin
            // ---- an den DDR2
            if (c_en_i) begin
                if (c_rdy) begin c_en_i <= 1'b0; c_wr_i <= 1'b0; end
            end else if (fegen) begin
                c_addr <= BASE_W + {9'd0, f_line, 3'd0};
                c_cmd <= 3'b000; c_wdf_data <= 128'd0; c_wdf_mask <= 16'h0000;
                c_en_i <= 1'b1; c_wr_i <= 1'b1;
                f_line <= f_line + 14'd1;
                if (f_line == 14'h3FFF) begin fegen <= 1'b0; f_fertig <= 1'b1; end
            end else if (ausgeben) begin
                // q_dout ist fwft: der Auftrag liegt an, q_rd nimmt ihn im naechsten Takt weg. Damit
                // derselbe Auftrag nicht zweimal ausgegeben wird, wartet ausgeben auf !c_en_i (gesetzt).
                q_rd <= 1'b1;
                c_addr <= BASE_W + {9'd0, qad[17:4], 3'd0};
                c_en_i <= 1'b1;
                if (qa == ART_SCHREIB) begin
                    c_cmd <= 3'b000; c_wr_i <= 1'b1;
                    c_wdf_data <= {16{qd}};
                    c_wdf_mask <= ~(16'd1 << qad[3:0]);
                end else begin
                    c_cmd <= 3'b001; c_wr_i <= 1'b0; c_wdf_mask <= 16'hFFFF;
                end
            end

            // ---- Erledigt-Liste fuellen
            if (kq_push) begin
                kq[kq_w] <= (qa == ART_SCHREIB) ? {K_UPD, qad[17:4], qad[3:0], qd, qub, qus} :
                            {qa, qad[17:4], 4'd0, 8'd0, 2'b00};   // K_A, K_B, K_S haben dieselben Werte wie die Arten
                kq_w <= kq_w + 3'd1;
            end
            if (ausgeben && qa != ART_SCHREIB) nf <= nf + 3'd1 - (cp_ende ? 3'd1 : 3'd0);
            else if (cp_ende) nf <= nf - 3'd1;
            kq_n <= kq_n + (kq_push ? 4'd1 : 4'd0) - (kq_pop ? 4'd1 : 4'd0);

            // ---- Antworten sammeln
            if (c_rd_valid) begin rq[rq_w] <= c_rd_data; rq_w <= rq_w + 2'd1; end
            rq_n <= rq_n + (c_rd_valid ? 3'd1 : 3'd0) - (kq_pop && kq_kopf[29:28] != K_UPD ? 3'd1 : 3'd0);

            // ---- abarbeiten: Byte nachtragen oder Zeile kopieren
            if (kq_pop) begin
                kq_r <= kq_r + 3'd1;
                if (kq_kopf[29:28] == K_UPD) begin
                    // Zeile = kq_kopf[27:14], Versatz [13:10], Daten [9:2]
                    ub_we <= kq_kopf[1]; ub_adr <= {kq_kopf[23:14], kq_kopf[13:10]};
                    us_we <= kq_kopf[0]; us_adr <= {s_platz(kq_kopf[27:14]), kq_kopf[13:10]};
                    u_dat <= kq_kopf[9:2];
                end else begin
                    cp_an <= 1'b1; cp_i <= 4'd0; cp_d <= rq[rq_r]; rq_r <= rq_r + 2'd1;
                    cp_art <= kq_kopf[29:28]; cp_line <= kq_kopf[27:14];
                end
            end
`ifdef VERILATOR
            // Nur Simulation: Verilator kennt keine BRAM-Kollision, also zaehlen wir sie. "alt" ist die Regel bis
            // Lauf 14 (Port A liest jeden Takt), "jetzt" die geltende; "nah" dieselbe 64 Byte weit (Nachbarzeilen).
            if (ua_we && a_addr[12:4] == ua_adr[12:4]) koll_alt = koll_alt + 1;
            if (ua_we && (a_lesen || (a_we && a_treffer))) begin
                if (a_addr[12:4] == ua_adr[12:4]) koll_jetzt = koll_jetzt + 1;
                if (a_addr[12:6] == ua_adr[12:6]) koll_nah = koll_nah + 1;
            end
`endif
            if (cp_an) begin
                u_dat <= cp_d[7:0];
                cp_d  <= {8'd0, cp_d[127:8]};
                if (cp_art == K_A)      begin ua_we <= 1'b1; ua_adr <= {cp_line[8:0], cp_i}; end
                else if (cp_art == K_S) begin us_we <= 1'b1; us_adr <= {s_platz(cp_line), cp_i}; end
                else                    begin ub_we <= 1'b1; ub_adr <= {cp_line[9:0], cp_i}; end
                cp_i <= cp_i + 4'd1;
                if (cp_ende) begin
                    cp_an <= 1'b0;
                    d_art <= cp_art; d_line <= cp_line; d_tgl <= ~d_tgl;
                end
            end
        end
    end
endmodule
