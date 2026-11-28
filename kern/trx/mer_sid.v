// MERIDIAN auf dem Elite II / der C64U: die beiden SID-Sockel der Platine.
//
// Die Sockel haengen am Bus des Erweiterungsports (A0-A4, D0-D7, R/W, PHI2), jeder mit einer eigenen Auswahlleitung
// (SLOT_SID1n/2n). Der SID rechnet seinen Ton mit PHI2: solange ein Sockel eingeschaltet ist, laeuft PHI2 dauernd mit
// sys_clk / 32 (0,985 MHz bei PAL), und in jedem Zyklus geht hoechstens ein Zugriff hinaus.
//
// Die Zeiten am Port sind die von cores/c64u/slot_port_c64u.v (TRX64U, T16 13.3 und T37 4.1), dort auf der C64U mit einem
// KickSID erprobt. Jeder Pin ist ein Register; "Takt n" unten ist der Stand von tk, der Pin zeigt ihn einen sys_clk spaeter:
//   PHI2 hoch           tk 1-16
//   Adresse             ab tk 0, steht den ganzen Zyklus
//   R/W tief            tk 1-17 (nur Schreiben)
//   Auswahl tief        tk 2-17 (einen Takt nach PHI2 hoch, bis ueber die fallende Flanke)
//   Daten vom FPGA      tk 2-17 (nur Schreiben), der Treiber der Platine (DATAOEn) an tk 2-17
//   Lesen               Treiber an tk 2-16, Richtung zum FPGA ab tk 1, abgetastet am Ende von tk 15
//   Richtung (DATADIR)  wechselt nur bei tk 1 und tk 19, der Treiber ist davor und danach einen Takt aus
// Ein Waechter (wie dort) sieht den Registern ein zweites Mal zu: wechselt die Richtung bei eingeschaltetem Treiber,
// treibt das FPGA gegen die Richtung, ist im Ruhezustand etwas aktiv oder zieht ein Modul DMA, dann ist Schluss, bis
// beide Sockel einmal ausgeschaltet waren.
//
// Auftraege kommen aus dem Takt des Rechners durch eine Warteschlange (64 Plaetze, Reihenfolge bleibt):
//   {Art, Sockel, Register, Daten}   Art 0 schreiben, 1 lesen, 2 erkennen
// Der Rechner schreibt sie ueber die Seite $00:CE00 (unten), die Kern-Anwendung ueber app_stb/app_cmd (Register
// loeschen, Erkennung). "Erkennen" faehrt Gideons Probe (u64_config.cc DetectSidImpl; TRX64U u64cfg.cc detect_osc3)
// in zwoelf Zyklen ohne Luecke - darauf kommt es an, der dritte Oszillator zaehlt in der Zeit weiter:
//   $12=$48, $0F=$48, $12=$24, dreimal $1F=0, $1B lesen (0: 8580, 1: 6581), viermal $1F=0, $1B lesen (2)
//
// Seite $00:CE00 des Rechners (clk24; CPU):
//   $CE00-$CE1F  W  Register des SID in Sockel 1        $CE20-$CE3F  W  Sockel 2
//   $CE40        R  b7 nichts mehr unterwegs, b6 Warteschlange voll (ein Schreiben ginge verloren), b5 Leseergebnis da,
//                   b4 Waechter hat abgeschaltet, b1/b0 Sockel 2/1 eingeschaltet
//   $CE41        W  lesen: b5 Sockel, b4-b0 Register; das Ergebnis steht in $CE42, sobald $CE40 b5 gesetzt ist
//   $CE42        R  das zuletzt gelesene Byte
// Alles andere liest $FF. Ist kein Sockel eingeschaltet, verfallen die Auftraege (die Warteschlange laeuft leer).
`timescale 1ns / 1ps
module mer_sid (
    // Rechner
    input  wire        clk24,
    input  wire        rst,                 // nur beim Einschalten (wie mer_chipram)
    input  wire        cpu_we,              // ein Takt: die CPU schreibt cpu_din nach $CE00 + cpu_adr
    input  wire [7:0]  cpu_adr,
    input  wire [7:0]  cpu_din,
    output reg  [7:0]  cpu_q,               // kombinatorisch aus cpu_adr
    input  wire        app_stb,             // ein Takt (clk24): app_cmd ist ein Auftrag der Kern-Anwendung
    input  wire [15:0] app_cmd,
    input  wire [1:0]  en,                  // Sockel 1/2 eingeschaltet (Register der Anwendung, steht lange)
    // Port (sys_clk)
    input  wire        sys_clk,
    input  wire        sys_rst,
    output reg  [15:0] p_addr = 16'hFFFF,
    output reg         p_ahi_t = 1'b1,      // 1: A12-A15 und R/W hochohmig
    output reg         p_rw = 1'b1,
    output reg  [7:0]  p_d_o = 8'hFF,
    output reg         p_d_t = 1'b1,        // 1: das FPGA treibt D0-D7 nicht
    input  wire [7:0]  p_d_i,
    output reg         p_aoen = 1'b1,
    output reg         p_ddir = 1'b1,       // 1: FPGA zum Port
    output reg         p_doen = 1'b1,
    output reg         p_phi2 = 1'b0,
    output reg         p_sid1 = 1'b1,
    output reg         p_sid2 = 1'b1,
    input  wire        p_dma_n,             // der Pin DMA des Ports (0: ein Modul zieht ihn)
    // Stand fuer die Anwendung (sys_clk, aendert sich selten): {zweites Lesen, erstes Lesen, Leseergebnis,
    // 0, 0, 0, Ursache des Waechters (2), Lesen-Umschalter, Erkennen-Umschalter, Waechter, nichts unterwegs} - s. unten
    output wire [31:0] stand
);
    localparam [1:0] A_SCHREIB = 2'd0, A_LESEN = 2'd1, A_ERKENNEN = 2'd2;

    // ================================================================ Rechner (clk24)
    wire        f_voll, f_leer;
    wire [15:0] f_dout;
    reg         f_rd = 1'b0;
    wire        c_schr = cpu_we && cpu_adr[7:6] == 2'b00;
    wire        c_lies = cpu_we && cpu_adr == 8'h41;
    wire        c_will = c_schr || c_lies;
    // Ein Auftrag der Anwendung wartet, bis die CPU in dem Takt nichts schickt und Platz ist
    reg         a_wart = 1'b0;
    reg  [15:0] a_cmd = 16'd0;
    wire        a_geht = a_wart && !c_will && !f_voll;
    wire        f_we  = (c_will && !f_voll) || a_geht;
    wire [15:0] f_din = c_schr ? {A_SCHREIB, cpu_adr[5:0], cpu_din} :
                        c_lies ? {A_LESEN, cpu_din[5:0], 8'd0} : a_cmd;
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"), .FIFO_WRITE_DEPTH(64), .WRITE_DATA_WIDTH(16), .READ_DATA_WIDTH(16),
        .READ_MODE("fwft"), .CDC_SYNC_STAGES(2), .FIFO_READ_LATENCY(0), .PROG_FULL_THRESH(48),
        .USE_ADV_FEATURES("0002")
    ) q (
        .rst(rst), .wr_clk(clk24), .wr_en(f_we), .din(f_din), .full(f_voll), .prog_full(),
        .rd_clk(sys_clk), .rd_en(f_rd), .dout(f_dout), .empty(f_leer),
        .sleep(1'b0), .injectdbiterr(1'b0), .injectsbiterr(1'b0),
        .almost_empty(), .almost_full(), .data_valid(), .dbiterr(), .overflow(), .prog_empty(),
        .rd_data_count(), .rd_rst_busy(), .sbiterr(), .underflow(), .wr_ack(), .wr_data_count(), .wr_rst_busy()
    );

    // aus sys_clk: das Leseergebnis (steht, bevor der Umschalter wechselt), Ruhe, Waechter
    reg         l_tgl = 1'b0, waechter = 1'b0, ruhe = 1'b1;
    reg  [7:0]  l_byte = 8'hFF;
    (* ASYNC_REG = "TRUE" *) reg [2:0] l_s = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ruhe_s = 2'b11, wae_s = 2'b00;
    reg         l_da = 1'b0;
    reg  [7:0]  l_q = 8'hFF;
    // Ein eben eingereihter Auftrag ist drueben erst nach ein paar Takten zu sehen (zwei Stufen hin, zwei zurueck):
    // so lange gilt "unterwegs", auch wenn ruhe von drueben noch 1 meldet.
    reg  [3:0]  frisch = 4'd0;
    always @(posedge clk24) begin
        l_s    <= {l_s[1:0], l_tgl};
        ruhe_s <= {ruhe_s[0], ruhe};
        wae_s  <= {wae_s[0], waechter};
        if (f_we) frisch <= 4'd15; else if (frisch != 4'd0) frisch <= frisch - 4'd1;
        if (app_stb) begin a_wart <= 1'b1; a_cmd <= app_cmd; end
        else if (a_geht) a_wart <= 1'b0;
        if (l_s[2] ^ l_s[1]) begin l_da <= 1'b1; l_q <= l_byte; end
        if (c_lies) l_da <= 1'b0;                   // eine neue Frage: das alte Ergebnis gilt nicht mehr
        if (rst) begin a_wart <= 1'b0; l_da <= 1'b0; end
    end
    always @(*)
        case (cpu_adr)
            8'h40:   cpu_q = {ruhe_s[1] && !a_wart && frisch == 4'd0, f_voll, l_da, wae_s[1], 2'b00, en};
            8'h42:   cpu_q = l_q;
            default: cpu_q = 8'hFF;
        endcase

    // ================================================================ Port (sys_clk)
    (* ASYNC_REG = "TRUE" *) reg [1:0] en_s1 = 2'b00, en_s2 = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] dma_s = 2'b11;
    reg  [4:0]  tk = 5'd0;
    reg         scharf = 1'b0;
    reg  [1:0]  ursache = 2'd0;
    wire        akt = scharf && !waechter;

    // der Zugriff dieses Zyklus (gesetzt bei tk 31 fuer den naechsten)
    reg         z_schr = 1'b0, z_lies = 1'b0, z_s1 = 1'b0, z_s2 = 1'b0, z_e1 = 1'b0, z_e2 = 1'b0;
    reg  [4:0]  z_reg = 5'd0;
    reg  [7:0]  z_dat = 8'd0;
    // Erkennen: zwoelf Zyklen
    reg         e_an = 1'b0, e_sockel = 1'b0, e_tgl = 1'b0;
    reg  [3:0]  e_n = 4'd0;
    reg  [7:0]  e_a = 8'hFF, e_b = 8'hFF;
    // (als Zuweisungen, nicht als always @*: der Schritt 0 muss auch gelten, bevor e_n sich je geaendert hat)
    wire        e_schr = !(e_n == 4'd6 || e_n == 4'd11);
    wire [4:0]  e_reg  = e_n == 4'd0 || e_n == 4'd2 ? 5'h12 : e_n == 4'd1 ? 5'h0F :
                         e_n == 4'd6 || e_n == 4'd11 ? 5'h1B : 5'h1F;
    wire [7:0]  e_dat  = e_n == 4'd0 || e_n == 4'd1 ? 8'h48 : e_n == 4'd2 ? 8'h24 : 8'h00;
    reg  [7:0]  d_ab = 8'hFF;                       // D0-D7, abgetastet am Ende von tk 15
    wire        zugriff = z_schr || z_lies;

    always @(posedge sys_clk) begin
        en_s1 <= en; en_s2 <= en_s1;
        dma_s <= {dma_s[0], p_dma_n};
        tk    <= tk + 5'd1;
        f_rd  <= 1'b0;
        if (tk == 5'd15) d_ab <= p_d_i;
        if (tk == 5'd16 && akt && z_lies) begin
            if (z_e1) e_a <= d_ab;
            else if (z_e2) begin e_b <= d_ab; e_tgl <= ~e_tgl; end
            else begin l_byte <= d_ab; l_tgl <= ~l_tgl; end
        end
        if (tk == 5'd31) begin
            // der naechste Zyklus. Scharf wird der Port einen ganzen Zyklus, bevor der erste Zugriff hinausgeht.
            scharf <= en_s2 != 2'b00;
            z_schr <= 1'b0; z_lies <= 1'b0; z_s1 <= 1'b0; z_s2 <= 1'b0; z_e1 <= 1'b0; z_e2 <= 1'b0;
            if (akt && en_s2 != 2'b00) begin
                if (e_an) begin
                    z_schr <= e_schr; z_lies <= !e_schr; z_reg <= e_reg; z_dat <= e_dat;
                    z_s1 <= !e_sockel && en_s2[0]; z_s2 <= e_sockel && en_s2[1];
                    z_e1 <= e_n == 4'd6; z_e2 <= e_n == 4'd11;
                    e_n <= e_n + 4'd1;
                    if (e_n == 4'd11) e_an <= 1'b0;
                end else if (!f_leer && !f_rd) begin
                    f_rd <= 1'b1;
                    if (f_dout[15:14] == A_ERKENNEN) begin
                        e_an <= 1'b1; e_n <= 4'd0; e_sockel <= f_dout[13];
                    end else begin
                        z_schr <= f_dout[15:14] == A_SCHREIB; z_lies <= f_dout[15:14] == A_LESEN;
                        z_reg <= f_dout[12:8]; z_dat <= f_dout[7:0];
                        z_s1 <= !f_dout[13] && en_s2[0]; z_s2 <= f_dout[13] && en_s2[1];
                    end
                end
            end else begin
                e_an <= 1'b0;
                if (!f_leer && !f_rd) f_rd <= 1'b1;     // kein Sockel an (oder der Waechter): die Auftraege verfallen
            end
        end
        ruhe <= f_leer && !e_an && !zugriff && !f_rd;

        // ---- die Pins, jeden Takt
        p_phi2  <= akt && tk >= 5'd1 && tk <= 5'd16;
        p_aoen  <= !akt;
        p_ahi_t <= !akt;
        p_rw    <= !(akt && z_schr && tk >= 5'd1 && tk <= 5'd17);
        p_sid1  <= !(akt && z_s1 && zugriff && tk >= 5'd2 && tk <= 5'd17);
        p_sid2  <= !(akt && z_s2 && zugriff && tk >= 5'd2 && tk <= 5'd17);
        p_doen  <= !(akt && ((zugriff && tk >= 5'd2 && tk <= 5'd16) || (z_schr && tk == 5'd17)));
        p_d_t   <= !(akt && z_schr && tk >= 5'd2 && tk <= 5'd17);
        if (akt && tk == 5'd0) begin
            p_addr <= {11'b1101_0100_000, z_reg};   // $D400 + Register; der SID sieht nur A0-A4
            p_d_o  <= z_dat;
        end
        if (!akt) begin
            if (p_doen) p_ddir <= 1'b1;             // zurueck in die Ruhelage erst nach einem Takt ohne Treiber
        end else begin
            if (tk == 5'd1)  p_ddir <= !z_lies;
            if (tk == 5'd19) p_ddir <= 1'b1;
        end

        if (sys_rst) begin
            tk <= 5'd0; scharf <= 1'b0; e_an <= 1'b0;
            z_schr <= 1'b0; z_lies <= 1'b0; z_s1 <= 1'b0; z_s2 <= 1'b0;
        end
    end

    // ---- Waechter: ein zweiter Blick auf die Register (slot_port_c64u.v, "guard")
    reg  ddir_q = 1'b1, doen_q = 1'b1, akt_q = 1'b0;
    wire w_dma  = akt && !dma_s[1];
    wire w_dreh = p_ddir != ddir_q && (!p_doen || !doen_q);
    wire w_treib = !p_d_t && (!p_ddir || !ddir_q);
    wire w_ruhe = !akt_q && (!p_doen || !p_aoen || !p_sid1 || !p_sid2 || p_phi2 || !p_d_t || !p_ahi_t);
    always @(posedge sys_clk) begin
        ddir_q <= p_ddir;
        doen_q <= p_doen;
        akt_q  <= akt;
        if (!waechter && (w_dma || w_dreh || w_treib || w_ruhe)) begin
            waechter <= 1'b1;
            ursache  <= w_dma ? 2'd0 : w_dreh ? 2'd1 : w_treib ? 2'd2 : 2'd3;
        end else if (waechter && en_s2 == 2'b00 && !scharf) begin
            waechter <= 1'b0;                       // erst wieder, wenn beide Sockel aus waren
        end
    end

    assign stand = {e_b, e_a, l_byte, 2'b00, ursache, l_tgl, e_tgl, waechter, ruhe};
endmodule
