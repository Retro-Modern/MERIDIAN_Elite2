// MERIDIAN auf dem Elite II / der C64U: ZUSATZ und das DDR3-Fenster (BOTE, DRAHT) im DDR2 des Hosts.
//
// Auf dem MiSTer liegt ZUSATZ (16 MB, Baenke $04-$FF) im SDRAM-Modul und das Postfach von BOTE samt dem
// Fenster von DRAHT im DDR3, das der Linux-Teil mitliest. Die Platine hat nur den DDR2 des Hosts, und den
// sieht die Kern-Anwendung auf dem RISC-V ebenfalls (ab 0x01000000). Also kommt alles dorthin:
//
//   ZUSATZ         DDR2 0x01000000 + Adresse (16 MB; unter $040000 liegt dort das Chip-RAM, mer_chipram.v)
//   Postfach       DDR2 0x03200000 + (physisch - 0x3E000000), 2 MB: das Postfach von BOTE ab +0,
//                  das Fenster von DRAHT ab +0x100000 - die Kern-Anwendung spielt den Linux-Teil
//
// ZUSATZ: derselbe Umschalt-Handschlag wie rtl/zusatz.sv (req_t/ack_t, q, q16), sodass meridian_core
// seine Verteilung (CPU, KRAN, BOTE, ORGEL, Echo, Wortpuffer) unveraendert behaelt; nur die SDRAM-
// Steuerung faellt weg (ZUSATZ_AUSSEN). Davor sitzt ein Zwischenspeicher von 8 KB (512 Zeilen zu 16 Byte,
// direkt abgebildet, Schreiben geht durch und aendert eine vorhandene Zeile mit). Warum: der DDR2 antwortet
// in 0,3 bis 0,85 us, das SDRAM in gut 0,1 us - Programme im Zusatzspeicher wuerden ohne ihn um ein
// Vielfaches langsamer. Ein Treffer ist sogar schneller als das SDRAM (2 Takte statt 3-4).
//
// Wer ausser dem Rechner in ZUSATZ schreibt, muss es ueber BOTE tun (Postfach), nicht am DDR2 vorbei:
// sonst haelt der Zwischenspeicher alte Bytes.
//
// BOTE/DRAHT: Avalon wie am MiSTer (64 Bit, ddr_busy kombinatorisch, ddr_dout_ready ein Takt). Jeder
// Zugriff geht einzeln und ohne Zwischenspeicher an den DDR2, wie bei DRAHT gewollt: die Gegenseite
// aendert die Daten jederzeit.
//
// Es ist immer hoechstens ein Lesezugriff unterwegs (ZUSATZ und BOTE/DRAHT warten ohnehin auf ihre
// Antwort); Schreibzugriffe gehen in die Warteschlange und gelten sofort als erledigt. Die Warteschlange
// haelt die Reihenfolge, also sieht eine spaeter geholte Zeile das Geschriebene.
`timescale 1ns / 1ps
module mer_zusatz #(
    parameter [26:0] ZUS_W     = 27'h0800000,   // ZUSATZ: Wortadresse (16 Bit) = Byte 0x01000000
    parameter [26:0] POST_W    = 27'h1900000,   // Postfach: Wortadresse = Byte 0x03200000
    parameter [28:0] POST_PHYS = 29'h07C00000   // 64-Bit-Wortadresse von physisch 0x3E000000 am MiSTer
) (
    input  wire        clk,                     // 24 MHz, Takt des Rechners
    input  wire        rst,                     // nur beim Einschalten: Zwischenspeicher leer
    // ZUSATZ (meridian_core, ZUSATZ_AUSSEN)
    input  wire        z_reset,
    input  wire        z_req_t,
    input  wire [23:0] z_adr,
    input  wire        z_we,
    input  wire [7:0]  z_din,
    input  wire        z_w16,
    input  wire [15:0] z_din16,
    output reg         z_ack_t = 1'b0,
    output reg  [7:0]  z_q = 8'd0,
    output reg  [15:0] z_q16 = 16'd0,
    // BOTE/DRAHT (meridian_core ddr_*)
    input  wire [28:0] ddr_addr,
    input  wire        ddr_rd,
    input  wire        ddr_we,
    input  wire [63:0] ddr_din,
    input  wire [7:0]  ddr_be,
    output wire        ddr_busy,
    output reg  [63:0] ddr_dout = 64'd0,
    output reg         ddr_dout_ready = 1'b0,
    // Halt des Hosts (clk): solange sperre anliegt, wird kein neuer Zugriff von BOTE/DRAHT angenommen (ddr_busy bleibt),
    // also nichts mehr ins Postfach und ins Fenster von DRAHT geschrieben. Die liegen im Fenster des Updaters; der Host
    // haelt den Kern an, bevor er dort einen Updater ablegt. Was schon in der Warteschlange steht, laeuft noch ab.
    // ZUSATZ ist nicht gesperrt: es liegt in einem anderen Block.
    input  wire        sperre,
    // DDR2 (ui_clk), ein Kunde am Verteiler mer_ddrwahl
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
    input  wire        c_rd_valid,               // nur die Antworten fuer diesen Kunden
    // Zaehler (clk)
    output reg  [31:0] n_treffer = 32'd0,        // Lesezugriffe auf ZUSATZ aus dem Zwischenspeicher
    output reg  [31:0] n_fehl = 32'd0,           // ... die eine Zeile holen mussten
    output reg  [31:0] n_schreib = 32'd0,        // Schreibzugriffe auf ZUSATZ
    output reg  [31:0] n_ddr = 32'd0             // Zugriffe von BOTE/DRAHT
);
    // ================================================================ Warteschlange clk -> ui_clk
    // {Schreiben, Zeile (c_addr[26:3]), obere Haelfte, Daten (64), Bytes (8)}
    wire        q_voll, q_fastvoll, q_leer;
    wire [97:0] q_dout;
    reg         q_rd = 1'b0;
    reg         q_we;
    reg  [97:0] q_din;
    xpm_fifo_async #(
        .FIFO_MEMORY_TYPE("distributed"), .FIFO_WRITE_DEPTH(16), .WRITE_DATA_WIDTH(98), .READ_DATA_WIDTH(98),
        .READ_MODE("fwft"), .CDC_SYNC_STAGES(2), .FIFO_READ_LATENCY(0), .PROG_FULL_THRESH(10),
        .USE_ADV_FEATURES("0002")
    ) q (
        .rst(rst), .wr_clk(clk), .wr_en(q_we), .din(q_din), .full(q_voll), .prog_full(q_fastvoll),
        .rd_clk(ui_clk), .rd_en(q_rd), .dout(q_dout), .empty(q_leer),
        .sleep(1'b0), .injectdbiterr(1'b0), .injectsbiterr(1'b0),
        .almost_empty(), .almost_full(), .data_valid(), .dbiterr(), .overflow(), .prog_empty(),
        .rd_data_count(), .rd_rst_busy(), .sbiterr(), .underflow(), .wr_ack(), .wr_data_count(), .wr_rst_busy()
    );

    // Antwort aus dem ui_clk: die Zeile steht in r_zeile, r_tgl wechselt. Zwischen zwei Antworten liegt
    // mindestens ein neuer Auftrag samt DDR2-Latenz - r_zeile ist laengst stabil, wenn clk sie liest.
    reg  [127:0] r_zeile = 128'd0;
    reg          r_tgl = 1'b0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] r_s = 3'd0;
    wire         r_da = r_s[2] ^ r_s[1];

    // ================================================================ Zwischenspeicher (clk)
    wire [8:0]  zi = z_adr[12:4];
    wire [10:0] zt = z_adr[23:13];
    (* ram_style = "distributed" *) reg [11:0] tv [0:511];   // {gueltig, Kennung}
    wire [11:0] tv_i = tv[zi];
    wire        treffer = tv_i[11] && tv_i[10:0] == zt;
    (* ram_style = "block" *) reg [127:0] cm [0:511];
    reg  [127:0] cm_q = 128'd0;
    reg  [15:0]  cm_we;
    reg  [127:0] cm_wd;
    integer k;
    always @(posedge clk) begin
        for (k = 0; k < 16; k = k + 1)
            if (cm_we[k]) cm[zi][k*8 +: 8] <= cm_wd[k*8 +: 8];
        cm_q <= cm[zi];                                // z_adr steht, solange ein Auftrag laeuft
    end

    localparam [1:0] S_RUHE = 2'd0, S_PRUEF = 2'd1, S_ZWART = 2'd2, S_DWART = 2'd3;
    reg  [1:0]  st = S_RUHE;
    reg         d_half = 1'b0;
    reg  [8:0]  lo_i = 9'd0;
    reg         lo_an = 1'b1;                          // Kennungen loeschen
    wire        z_neu = (z_req_t != z_ack_t) && !z_reset;
    wire        d_frei = (st == S_RUHE) && !z_neu && !q_fastvoll && !lo_an && !sperre;
    assign      ddr_busy = !d_frei;

    // EIN Schreibport fuer die Kennungen: zwei Stellen mit eigener Adresse (Loeschen, Eintragen) kann das
    // LUT-RAM nicht, Vivado macht dann 6144 Flipflops samt Multiplexern daraus (Lauf 5: 24 000 LUTs).
    // Waehrend des Loeschens geht ein Eintrag verloren - er waere ohnehin geloescht worden.
    wire        tv_we = lo_an || (st == S_ZWART && r_da);
    wire [8:0]  tv_wa = lo_an ? lo_i : zi;
    always @(posedge clk) if (tv_we) tv[tv_wa] <= lo_an ? 12'd0 : {1'b1, zt};


    // BOTE/DRAHT: Abstand zum Postfach in 64-Bit-Worten; 2 MB = 18 Bit (Zeile = Bits 17..1)
    wire [28:0] d_off = ddr_addr - POST_PHYS;
    wire [26:0] d_zeile = POST_W + {6'd0, d_off[17:1], 3'd0};
    wire [26:0] z_zeile = ZUS_W + {3'd0, z_adr[23:4], 3'd0};

    // ZUSATZ schreiben: ein Byte oder (Echo) ein ganzes Wort, in der Haelfte z_adr[3]
    wire [7:0]  z_be = z_w16 ? (8'b11 << {z_adr[2:1], 1'b0}) : (8'b1 << z_adr[2:0]);
    wire [63:0] z_d64 = z_w16 ? {4{z_din16}} : {8{z_din}};

    always @(*) begin
        q_we  = 1'b0;
        q_din = {1'b0, z_zeile[26:3], 1'b0, 64'd0, 8'd0};
        cm_we = 16'd0;
        cm_wd = {16{z_din}};
        case (st)
            S_RUHE:
                if (d_frei && ddr_rd) begin
                    q_we = 1'b1; q_din = {1'b0, d_zeile[26:3], d_off[0], 64'd0, 8'd0};
                end else if (d_frei && ddr_we) begin
                    q_we = 1'b1; q_din = {1'b1, d_zeile[26:3], d_off[0], ddr_din, ddr_be};
                end
            S_PRUEF:
                if (!q_fastvoll) begin
                    if (z_we) begin
                        q_we = 1'b1; q_din = {1'b1, z_zeile[26:3], z_adr[3], z_d64, z_be};
                        if (treffer) begin
                            cm_we = z_adr[3] ? {z_be, 8'd0} : {8'd0, z_be};
                            cm_wd = {2{z_d64}};
                        end
                    end else if (!treffer) begin
                        q_we = 1'b1;                   // Zeile holen (q_din wie vorbelegt)
                    end
                end
            S_ZWART:
                if (r_da) begin cm_we = 16'hFFFF; cm_wd = r_zeile; end
            default: ;
        endcase
    end

    always @(posedge clk) begin
        r_s <= {r_s[1:0], r_tgl};
        ddr_dout_ready <= 1'b0;
        if (rst) begin lo_i <= 9'd0; lo_an <= 1'b1; end
        else if (lo_an) begin
            lo_i <= lo_i + 9'd1;
            if (lo_i == 9'h1FF) lo_an <= 1'b0;
        end
        case (st)
            S_RUHE:
                if (z_neu && !lo_an) st <= S_PRUEF;          // cm_q kommt im naechsten Takt
                else if (d_frei && ddr_rd) begin st <= S_DWART; d_half <= d_off[0]; n_ddr <= n_ddr + 32'd1; end
                else if (d_frei && ddr_we) n_ddr <= n_ddr + 32'd1;
            S_PRUEF:
                if (!q_fastvoll) begin
                    if (z_we) begin
                        z_ack_t <= z_req_t; st <= S_RUHE;   // n_schreib zaehlt nicht mehr (Lauf 27: LUTs)
                    end else if (treffer) begin
                        z_q   <= cm_q[{z_adr[3:0], 3'd0} +: 8];
                        z_q16 <= cm_q[{z_adr[3:1], 4'd0} +: 16];
                        z_ack_t <= z_req_t; st <= S_RUHE; n_treffer <= n_treffer + 32'd1;
                    end else begin
                        st <= S_ZWART; n_fehl <= n_fehl + 32'd1;
                    end
                end
            S_ZWART:
                if (r_da) begin
                    z_q   <= r_zeile[{z_adr[3:0], 3'd0} +: 8];
                    z_q16 <= r_zeile[{z_adr[3:1], 4'd0} +: 16];
                    z_ack_t <= z_req_t; st <= S_RUHE;
                end
            default:                                         // S_DWART
                if (r_da) begin
                    ddr_dout <= d_half ? r_zeile[127:64] : r_zeile[63:0];
                    ddr_dout_ready <= 1'b1;
                    st <= S_RUHE;
                end
        endcase
        // Reset der ZUSATZ-Verteilung im Kern: dort laeuft dann kein Auftrag (reset_z), also auch hier keiner
        if (z_reset) begin
            z_ack_t <= z_req_t;
            if (st == S_PRUEF) st <= S_RUHE;
        end
    end

    // ================================================================ ui_clk: Auftraege an den DDR2
    reg         c_en_i = 1'b0, c_wr_i = 1'b0;
    assign c_en = c_en_i;
    assign c_wdf_wren = c_wr_i;
    wire        qw  = q_dout[97];
    wire [23:0] qz  = q_dout[96:73];
    wire        qh  = q_dout[72];
    wire [63:0] qd  = q_dout[71:8];
    wire [7:0]  qb  = q_dout[7:0];
    always @(posedge ui_clk) begin
        q_rd <= 1'b0;
        if (c_rd_valid) begin r_zeile <= c_rd_data; r_tgl <= ~r_tgl; end
        if (ui_rst) begin
            c_en_i <= 1'b0; c_wr_i <= 1'b0;
        end else if (c_en_i) begin
            if (c_rdy) begin c_en_i <= 1'b0; c_wr_i <= 1'b0; end
        end else if (!q_leer && !q_rd) begin
            // fwft: q_rd nimmt den Auftrag im naechsten Takt weg; bis dahin steht c_en_i
            q_rd   <= 1'b1;
            c_addr <= {qz, 3'd0};
            c_en_i <= 1'b1;
            if (qw) begin
                c_cmd <= 3'b000; c_wr_i <= 1'b1;
                c_wdf_data <= {2{qd}};
                c_wdf_mask <= qh ? {~qb, 8'hFF} : {8'hFF, ~qb};
            end else begin
                c_cmd <= 3'b001; c_wr_i <= 1'b0; c_wdf_mask <= 16'hFFFF;
            end
        end
    end
endmodule
