// MERIDIAN 816 hinter der Kern-Fassung von TRX64U (Elite II / C64U, XC7A50T).
//
// PROBEBAU, 19.11.2026: Diese Huelle soll die BELEGUNG eines echten Grosskerns
// zeigen, nicht schon laufen. Was hier steht, ist so gebaut, wie es spaeter
// gebraucht wird (Takt, Chip-RAM im DDR2 mit Zwischenspeicher, Bild in den
// Rahmenpuffer des Hosts, Ton, Tasten, Register), aber nicht geprueft. Wo etwas
// nur Platzhalter ist, steht es dabei.
//
// Takt: meridian_core braucht 24 und 48 MHz phasengleich. Die Kerne des Hosts
// bekommen sys_clk (31,527778 MHz, PAL); ein MMCM macht daraus x32/42 = 24,02
// und x32/21 = 48,04 MHz (VCO 1009 MHz). Der Host belegt vier der fuenf MMCMs
// (Kommentar in cores/neogeo/trx/neo_clk48.v), der fuenfte ist unserer.
//
// Chip-RAM (256 KB): liegt im DDR2 (c_*), weil der Block-RAM des 50T nicht
// reicht (Probebau Variante A: 184 von 150 BRAM18). mer_chipram.v haelt es
// hinter zwei Zwischenspeichern (A: 8 KB fuer CPU und DMA, B: 16 KB fuer
// PINSEL); wer einen Fehlgriff hat, wartet (CPU ueber RDY, DMA ohne gnt,
// PINSEL haelt seinen Leseablauf an). meridian_core und pinsel kommen dafuer
// gepatcht aus kern/patchen.sh (CHIPRAM_AUSSEN). In der Simulation geprueft
// (sim/, 20.11.2026), auf der Platine noch nicht.
//
// ZUSATZ (am MiSTer im SDRAM) und das DDR3-Fenster (Postfach von BOTE, Fenster
// von DRAHT) liegen ebenfalls im DDR2 (mer_zusatz.v, seit 20.11.2026): ZUSATZ
// ab 0x01000000 hinter 8 KB Zwischenspeicher, Postfach und Fenster ab
// 0x03200000. Dort schreibt die Kern-Anwendung auf dem RISC-V hinein, was am
// MiSTer der Linux-Teil tut. Chip-RAM und ZUSATZ teilen sich den einen Port c_*
// ueber mer_ddrwahl.v.
//
// DDR2 (Bytes):  0x01000000  Chip-RAM, 256 KB (CPU $000000-$03FFFF), darueber ZUSATZ (CPU $040000-$FFFFFF):
//                            die CPU-Adresse x liegt immer bei 0x01000000 + x, im Block des Erweiterungsports
//                            (REU/CRT, die der MERIDIAN nicht hat)
//                0x03200000  Postfach (BOTE), ab +0x100000 Fenster (DRAHT), 2 MB
//                0x03400000  Rahmenpuffer, 3 x 1 MB (640 x 480 RGB565, mer_pixw verdoppelt die Zeilen)
// Die 64 MB, die die Anwendung sieht, sind vier Bloecke zu 16 MB: die Anwendung selbst, der Block des
// Erweiterungsports, die Temp-RAM-Disk (0x02000000, legt die Anwendung auf jedem Monolithen beim Start an;
// der DMA-Dienst legt jede gesendete Datei dort ab) und das Fenster des Updaters (0x03000000-0x03FFFFFF).
// Postfach, Fenster und Rahmenpuffer muss die Anwendung lesen und schreiben koennen (Senden, DRAHT, Foto), also in
// diesen 64 MB; frei ist dort nur noch das Fenster des Updaters, das TRX64U als "no user" fuehrt
// (docs/ultimate-app-hw-spec.md). Wir sitzen dort also zur Untermiete. Ein Update laeuft nur aus dem offenen Menue,
// und das Menue haelt den Kern vorher an (halt_req): solange Halt anliegt, schreibt der MERIDIAN dort nichts
// (unten: mer_pixw steht, mer_zusatz sperrt BOTE/DRAHT). Alles, was der 65C816 selbst schreibt (Chip-RAM, ZUSATZ),
// liegt im zweiten Block. Oberhalb der 64 MB (ab 0x04000000, dort hat der A1200 seine Rahmenpuffer) waere Platz,
// den die Anwendung aber nicht erreicht - dann gaebe es kein Foto.
`timescale 1ns / 1ps
module meridian_e2 (
    input  wire        sys_clk,
    input  wire        sys_rst,
    input  wire        cpu_clk,
    input  wire        cpu_rst,                     // in cpu_clk (fuer die UDP-Sender)
    input  wire        mclk,
    input  wire        ui_clk,
    input  wire        ui_rst,
    input  wire        reset_req,
    input  wire        halt_req,
    input  wire        app_pause,       // app_s2[1]: die Anwendung pausiert die Maschine (nur fuer den Strom)
    output wire        halted,
    output wire        running,

    input  wire [63:0] keys,
    input  wire [4:0]  joy1,
    input  wire [4:0]  joy2,

    // SID-Sockel am Bus des Erweiterungsports (mer_sid.v) und ihr Ton aus dem Codec
    output wire [15:0] slot_a,
    output wire        slot_ahi_t,
    output wire        slot_rw,
    output wire [7:0]  slot_d_o,
    output wire        slot_d_t,
    input  wire [7:0]  slot_d_i,
    output wire        slot_aoen,
    output wire        slot_ddir,
    output wire        slot_doen,
    output wire        slot_phi2,
    output wire        sid_sock1_n,
    output wire        sid_sock2_n,
    input  wire        slot_dma_n,
    input  wire        adc_bclk,
    input  wire        adc_lrck,
    input  wire        adc_sdo,

    output wire [3:0]  pix_color,
    output wire [9:0]  pix_x,
    output wire [8:0]  pix_y,
    output wire signed [23:0] audio_l,
    output wire signed [23:0] audio_r,
    input  wire        audio_sample_en,             // mclk, ein I2S-Rahmen: der Takt des Tonstroms
    // der Paketport des Hosts (T103): Ton als UDP im Format des U64 (pktport_core_c64u)
    output wire        pp_req,
    input  wire        pp_grant,
    output wire [7:0]  pp_data,
    output wire        pp_valid,
    output wire        pp_eof,
    input  wire        pp_ready,

    input  wire        cw_we,
    input  wire        cw_re,
    input  wire [16:0] cw_addr,
    input  wire [7:0]  cw_wdata,
    output wire [7:0]  cw_rdata,
    output wire        cw_ack,
    output wire        cw_irq,
    output wire        px_we,
    output wire        px_re,
    input  wire [7:0]  px_rdata,
    input  wire        px_ev_vsync,
    input  wire        px_ev_flip,
    input  wire [31:0] build,
    input  wire [63:0] ddr_cal,

    output wire [26:0] e_addr,
    output wire [2:0]  e_cmd,
    output wire        e_en,
    input  wire        e_rdy,
    output wire [127:0] e_wdf_data,
    output wire [15:0] e_wdf_mask,
    output wire        e_wdf_wren,
    output wire [26:0] c_addr,
    output wire [2:0]  c_cmd,
    output wire        c_en,
    input  wire        c_rdy,
    output wire [127:0] c_wdf_data,
    output wire [15:0] c_wdf_mask,
    output wire        c_wdf_wren,
    input  wire [127:0] c_rd_data,
    input  wire        c_rd_valid
);
    localparam [26:0] CHIP_BASE_W = 27'h0800000;   // Chip-RAM im DDR2: Byte 0x01000000, c_addr zaehlt 16-Bit-Worte
    localparam [26:0] POST_W      = 27'h1900000;   // Postfach/Fenster: Byte 0x03200000
    localparam [26:0] ZUS_W       = 27'h0800000;   // ZUSATZ: Byte 0x01000000

    // ================================================================ Takt
    wire clk24, clk48, mm_fb, mm_lock;
    wire clk24_u, clk48_u;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(31.718), .CLKFBOUT_MULT_F(32.0), .DIVCLK_DIVIDE(1),
        .CLKOUT0_DIVIDE_F(42.0), .CLKOUT1_DIVIDE(21)
    ) mmcm (
        .CLKIN1(sys_clk), .CLKFBIN(mm_fb), .CLKFBOUT(mm_fb), .RST(sys_rst), .PWRDWN(1'b0),
        .CLKOUT0(clk24_u), .CLKOUT1(clk48_u), .LOCKED(mm_lock),
        .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB()
    );
    BUFG b24 (.I(clk24_u), .O(clk24));
    BUFG b48 (.I(clk48_u), .O(clk48));

    // ================================================================ Register (cpu_clk): mer_regs.v, Belegung dort
    wire [7:0]  r_ctrl, r_sd_dout;
    wire [31:0] r_fbbase, r_fbstride;
    wire [26:0] r_ld_addr;
    wire [15:0] r_ld_data;
    wire        r_ld_tgl, r_ld_on, r_sd_wr, r_img_tgl;
    wire [31:0] r_img_size;
    wire [10:0] r_key;
    wire [55:0] r_uhr;
    wire        r_uhr_tgl;
    wire [7:0]  r_sid_en;
    wire [15:0] r_sid_cmd;
    wire        r_sid_tgl;
    wire        r_udp_we;
    wire [7:0]  r_udp_addr, r_udp_wdata, r_stream_ena;
    wire        r_stream_mute;
    wire [31:0] sid_stand;
    (* ASYNC_REG = "TRUE" *) reg [31:0] sid_st_s1 = 32'd1, sid_st_s2 = 32'd1;
    always @(posedge cpu_clk) begin sid_st_s1 <= sid_stand; sid_st_s2 <= sid_st_s1; end
    wire [13:0] r_sd_addr;
    wire [2:0]  r_sd_ack, r_img;
    wire [63:0] r_misc;
    wire [63:0] sammler_s;
    wire [31:0] cr_n [0:7];               // Zaehler aus mer_chipram (unten)
    wire [31:0] zs_n [0:3];               // Zaehler aus mer_zusatz
    wire [7:0]  fb_latest, fb_seq;
    wire [15:0] fb_over;
    wire [5:0]  st_s2;
    wire [23:0] r_maus_dat;
    wire        r_maus_tgl, maus_echo;
    wire [24:0] ps2_mouse_w;
    wire [15:0] pf_s2;
    wire [23:0] led_farbe;                // mer_leds (unten), an der Adresse der Anwendung
    wire [31:0] led_stand, led_pegel;
    wire        led_quitt;
    mer_regs regs (
        .clk(cpu_clk), .we(cw_we), .re(cw_re), .addr(cw_addr), .wdata(cw_wdata), .rdata(cw_rdata), .ack(cw_ack), .irq(cw_irq),
        .build(build), .ddr_cal(ddr_cal),
        .px_we(px_we), .px_re(px_re), .px_rdata(px_rdata), .ev_vsync(px_ev_vsync), .ev_flip(px_ev_flip),
        .status(st_s2), .poll(pf_s2), .fb_latest(fb_latest), .fb_seq(fb_seq), .fb_overruns(fb_over),
        .zs_n({zs_n[3], zs_n[2], zs_n[1], zs_n[0]}),
        .cr_n({cr_n[7], cr_n[6], cr_n[5], cr_n[4], cr_n[3], cr_n[2], cr_n[1], cr_n[0]}),
        .sammler(sammler_s),
        .ctrl(r_ctrl), .fb_base(r_fbbase), .fb_stride(r_fbstride),
        .ld_addr(r_ld_addr), .ld_data(r_ld_data), .ld_tgl(r_ld_tgl), .ld_on(r_ld_on), .key(r_key),
        .sd_addr(r_sd_addr), .sd_dout(r_sd_dout), .sd_wr(r_sd_wr), .sd_ack(r_sd_ack), .img(r_img), .img_tgl(r_img_tgl),
        .img_size(r_img_size), .sd_req({sd_wr_o, sd_rd}), .sd_lba(sd_lba), .sd_blk(sd_blk_cnt), .sd_din(sd_buff_din), .misc(r_misc),
        .maus_dat(r_maus_dat), .maus_tgl(r_maus_tgl), .uhr(r_uhr), .uhr_tgl(r_uhr_tgl),
        .sid_st(sid_st_s2), .sid_en(r_sid_en), .sid_cmd(r_sid_cmd), .sid_tgl(r_sid_tgl),
        .led_farbe(led_farbe), .led_stand(led_stand), .led_pegel(led_pegel), .led_quitt(led_quitt),
        .udp_we(r_udp_we), .udp_addr(r_udp_addr), .udp_wdata(r_udp_wdata), .stream_ena(r_stream_ena), .stream_mute(r_stream_mute)
    );

    // ---- nach clk24
    (* ASYNC_REG = "TRUE" *) reg [7:0] ctrl_s1 = 8'd0, ctrl_s2 = 8'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] key_s = 3'd0;
    // Uhr: pforte nimmt rtc[50:0] in dem Takt, in dem rtc[64] wechselt. Der Umschalter geht darum erst durch drei
    // Stufen - die Bytes der Anwendung (cpu_clk) stehen dann laengst.
    (* ASYNC_REG = "TRUE" *) reg [2:0] uhr_s = 3'd0;
    (* ASYNC_REG = "TRUE" *) reg [2:0] sidc_s = 3'd0;      // Auftrag der Anwendung an die SID-Sockel: wie bei den Tasten
    (* ASYNC_REG = "TRUE" *) reg [1:0] halt_s = 2'd0, rstq_s = 2'd0;
    reg [10:0] key_l = 11'd0;
    reg        key_t = 1'b0;
    always @(posedge clk24) begin
        ctrl_s1 <= r_ctrl; ctrl_s2 <= ctrl_s1;
        key_s <= {key_s[1:0], r_key[10]};
        uhr_s <= {uhr_s[1:0], r_uhr_tgl};
        sidc_s <= {sidc_s[1:0], r_sid_tgl};
        halt_s <= {halt_s[0], halt_req};
        rstq_s <= {rstq_s[0], reset_req | sys_rst};
        if (key_s[2] ^ key_s[1]) begin key_l <= r_key; key_t <= ~key_t; end
    end
    // Laden, Module, Einlegen: die Seite des Rahmenwerks in clk24 (mer_ioctl.v, dort das Warum)
    wire ld_wr, ld_dl, ld_quitt, iow_r, img_echo, mod_aus, mod_raus;
    wire [2:0] img_puls;
    wire ioctl_wait;
    mer_ioctl ioctl (
        .clk(clk24), .ld_tgl(r_ld_tgl), .ld_on(r_ld_on), .aus_in(r_misc[48]), .raus_in(r_misc[49]), .img_tgl(r_img_tgl), .img(r_img),
        .maus_tgl(r_maus_tgl), .maus_dat(r_maus_dat), .ps2_mouse(ps2_mouse_w), .maus_echo(maus_echo),
        .ioctl_download(ld_dl), .ioctl_wr(ld_wr), .ioctl_wait(ioctl_wait), .modul_aus(mod_aus), .modul_raus(mod_raus),
        .img_mounted(img_puls), .ld_quitt(ld_quitt), .wait_r(iow_r), .img_echo(img_echo)
    );
    wire cr_bereit;
    wire m_reset = rstq_s[1] | ctrl_s2[0] | ~mm_lock | ~cr_bereit;
    reg  m_reset_r = 1'b1;                      // fuer STATUS b0: ein Register vor dem Synchronisierer, kein ODER
    always @(posedge clk24) m_reset_r <= m_reset;

    // ================================================================ Tasten: C64-Matrix des Hosts -> PS/2-Ereignisse (mer_tasten.v)
    wire [10:0] ps2_key;
    mer_tasten tasten (.clk(clk24), .keys(keys), .rest_neu(key_s[2] ^ key_s[1]), .rest_key(key_l[9:0]), .ps2_key(ps2_key));

    // ================================================================ der Rechner
    wire [17:0] pa_addr, vram_addr, vram_vor_addr;
    wire [7:0]  pa_din;
    wire        pa_we, pa_re, pa_treffer, pa_platz, vram_re, vram_strom, vram_warten, vram_vor, vram_vor_ok;
    wire [7:0]  ram_q_a, ram_q_v;
    wire        ce_pix, hblank, vblank, hsync, vsync;
    wire [7:0]  vr, vg, vb;
    wire [15:0] m_aud_l, m_aud_r;
    wire [31:0] sd_lba;
    wire [5:0]  sd_blk_cnt;
    wire [2:0]  sd_rd, sd_wr_o;
    wire [7:0]  sd_buff_din;
    wire [28:0] ddr_addr;
    wire        ddr_rd, ddr_we;
    wire [63:0] ddr_din;
    wire [7:0]  ddr_be;
    wire        ddr_busy, ddr_ready;
    wire [63:0] ddr_dout;
    wire        z_reset, z_req_t, z_we, z_w16, z_ack_t;
    wire [23:0] z_adr;
    wire [7:0]  z_din, z_q;
    wire [15:0] z_din16, z_q16;
    wire [23:0] dbg_addr_m;
    wire        dbg_ce_m, dbg_we_m;
    wire [7:0]  dbg_dout_m;

    // PAL oder NTSC (Lauf 32, 26.11.2026): MISC b51 (0x186 b3), 0 = PAL wie bisher. pinsel aendert damit nur die Zahl der
    // Zeilen (312 oder 262) und die Lage von VSYNC; die 240 sichtbaren Zeilen und vblank bleiben, mer_pixw merkt nichts.
    // Umschalten mitten im Bild ist harmlos: steht der Zeilenzaehler schon hinter 261, laeuft er einmal bis 511 durch.
    (* ASYNC_REG = "TRUE" *) reg [1:0] ntsc_s = 2'd0;
    always @(posedge clk24) ntsc_s <= {ntsc_s[0], r_misc[51]};

    meridian_core #(
        .ROM_FILE("rom/kern.hex"), .BASIC_FILE("rom/basic.hex"), .DOS_FILE("rom/dos.hex"),
        .SONG_FILE("rom/song.hex"), .WERK_FILE("rom/werkstatt.hex"), .WIDE(0)
    ) m (
        .clk(clk24), .clk48(clk48), .clk_sd(cpu_clk),   // clk_sd: die Seite des Rahmenwerks spielt die Anwendung ueber mer_regs
        .reset(m_reset), .pal(~ntsc_s[1]),
        .ps2_key(ps2_key), .ps2_mouse(ps2_mouse_w), .ps2_mouse_ext({{7{ps2_mouse_w[7]}}, ps2_mouse_w[6]}), .rtc({uhr_s[2], 13'd0, r_uhr[50:0]}),
        // Host (c64_joy*, wie am C64): Bit 0 hoch, 1 runter, 2 links, 3 rechts, 4 Feuer. MERIDIAN (pforte $08, JOY()):
        // Bit 0 rechts, 1 links, 2 runter, 3 hoch, 4 Feuer. Bis Lauf 17 gingen die Bits unveraendert durch - nie geprueft.
        .joy0({11'd0, joy1[4], joy1[0], joy1[1], joy1[2], joy1[3]}),
        .joy1({11'd0, joy2[4], joy2[0], joy2[1], joy2[2], joy2[3]}),
        .layout_mac(1'b0), .layout_m65(1'b1), .layout_us(r_misc[63]),
        .ioctl_download(ld_dl), .ioctl_index(r_misc[47:40]), .ioctl_wr(ld_wr), .ioctl_addr(r_ld_addr),
        .ioctl_dout(r_ld_data), .ioctl_wait(ioctl_wait), .modul_aus(mod_aus), .modul_raus(mod_raus),
        .img_mounted(img_puls), .img_readonly(r_misc[50]), .img_size({32'd0, r_img_size}),
        .sd_lba(sd_lba), .sd_blk_cnt(sd_blk_cnt), .sd_rd(sd_rd), .sd_wr(sd_wr_o), .sd_ack(r_sd_ack),
        .sd_buff_addr(r_sd_addr), .sd_buff_dout(r_sd_dout), .sd_buff_din(sd_buff_din), .sd_buff_wr(r_sd_wr),
        .ddr_addr(ddr_addr), .ddr_rd(ddr_rd), .ddr_we(ddr_we), .ddr_din(ddr_din), .ddr_be(ddr_be),
        .ddr_busy(ddr_busy), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_ready),
        .ce_pix(ce_pix), .hblank(hblank), .vblank(vblank), .hsync(hsync), .vsync(vsync), .r(vr), .g(vg), .b(vb),
        .audio_l(m_aud_l), .audio_r(m_aud_r),
        .sd_a(), .sd_ba(), .sd_ncs(), .sd_nras(), .sd_ncas(), .sd_nwe(),
        .sd_dqml(), .sd_dqmh(), .sd_dq_o(), .sd_dq_oe(), .sd_dq_i(16'd0),
        .dbg_addr(dbg_addr_m), .dbg_ce(dbg_ce_m), .dbg_we(dbg_we_m), .dbg_dout(dbg_dout_m),
        .ext_pa_addr(pa_addr), .ext_pa_din(pa_din), .ext_pa_we(pa_we), .ext_pa_re(pa_re),
        .ext_pa_treffer(pa_treffer), .ext_pa_platz(pa_platz), .ext_ram_q(ram_q_a),
        .ext_vram_addr(vram_addr), .ext_vram_re(vram_re), .ext_vram_strom(vram_strom), .ext_vram_vor_addr(vram_vor_addr), .ext_vram_vor(vram_vor), .ext_vram_vor_ok(vram_vor_ok), .ext_vram_warten(vram_warten), .ext_vram_q(ram_q_v),
        .ext_sid_we(sid_we), .ext_sid_adr(sid_adr), .ext_sid_din(sid_din), .ext_sid_q(sid_q),
        .ext_z_reset(z_reset), .ext_z_req_t(z_req_t), .ext_z_adr(z_adr), .ext_z_we(z_we), .ext_z_din(z_din),
        .ext_z_w16(z_w16), .ext_z_din16(z_din16), .ext_z_ack_t(z_ack_t), .ext_z_q(z_q), .ext_z_q16(z_q16)
    );

    // Zustand und Postfach-Zaehler nach cpu_clk (Zaehler: Graycode, damit ein halb gesehener Wechsel nur um eins irrt)
    reg  [15:0] pf_n = 16'd0, pf_g = 16'd0;
    always @(posedge clk24) begin
        if (ddr_rd && !ddr_busy && ddr_addr == 29'h07C00000) pf_n <= pf_n + 16'd1;
        pf_g <= pf_n ^ (pf_n >> 1);
    end
    (* ASYNC_REG = "TRUE" *) reg [15:0] pf_s1 = 16'd0, pf_g2 = 16'd0;
    (* ASYNC_REG = "TRUE" *) reg [5:0]  st_s1 = 6'd0, st_q = 6'd0;
    reg  [15:0] pf_q = 16'd0;
    assign st_s2 = st_q;
    assign pf_s2 = pf_q;
    integer gi;
    always @(posedge cpu_clk) begin
        pf_s1 <= pf_g; pf_g2 <= pf_s1;
        for (gi = 15; gi >= 0; gi = gi - 1) pf_q[gi] <= ^(pf_g2 >> gi);
        // je Bit ein eigener Weg: b3 und b4 sind Antworten (mer_ioctl.v), b2 nur Auskunft
        st_s1 <= {maus_echo, img_echo, ld_quitt, iow_r, ctrl_s2[1], m_reset_r}; st_q <= st_s1;
    end

    // Sammler (Platzhalter): was auf der Platine noch kein Ziel hat, faltet hier zusammen, damit es in der Belegung bleibt
    reg [63:0] sammler = 64'd0;
    always @(posedge clk24)
        sammler <= {sammler[62:0], ^sammler} ^ {53'd0, hsync, vsync, 3'd0} ^   // die Laufwerke gehen seit 20.11.2026 an mer_regs
                   {dbg_addr_m, dbg_ce_m, dbg_we_m, dbg_dout_m, 30'd0};
    (* ASYNC_REG = "TRUE" *) reg [63:0] sam_s1 = 64'd0, sam_s2 = 64'd0;
    always @(posedge cpu_clk) begin sam_s1 <= sammler; sam_s2 <= sam_s1; end
    assign sammler_s = sam_s2;

    // ================================================================ Chip-RAM im DDR2
    // rst nur beim Einschalten (MMCM): die Zwischenspeicher bleiben ueber einen Reset des Rechners gueltig,
    // weil das Chip-RAM im DDR2 ja auch bleibt.
    wire [26:0]  a0_addr, a1_addr;
    wire [2:0]   a0_cmd, a1_cmd;
    wire         a0_en, a0_rdy, a0_wren, a0_rv, a1_en, a1_rdy, a1_wren, a1_rv;
    wire [127:0] a0_wd, a1_wd;
    wire [15:0]  a0_wm, a1_wm;
    mer_chipram #(.BASE_W(CHIP_BASE_W)) cr (
        .clk(clk24), .rst(~mm_lock), .bereit(cr_bereit),
        .a_addr(pa_addr), .a_re(pa_re), .a_we(pa_we), .a_din(pa_din), .a_treffer(pa_treffer), .a_platz(pa_platz), .a_q(ram_q_a),
        .b_addr(vram_addr), .b_re(vram_re), .b_strom(vram_strom), .b_vl_addr(vram_vor_addr), .b_vl(vram_vor), .b_vl_ok(vram_vor_ok), .b_warten(vram_warten), .b_q(ram_q_v),
        .ui_clk(ui_clk), .ui_rst(ui_rst),
        .c_addr(a0_addr), .c_cmd(a0_cmd), .c_en(a0_en), .c_rdy(a0_rdy), .c_wdf_data(a0_wd), .c_wdf_mask(a0_wm),
        .c_wdf_wren(a0_wren), .c_rd_data(c_rd_data), .c_rd_valid(a0_rv),
        .n_fehl_a(cr_n[0]), .n_fehl_b(cr_n[1]), .n_vorhol(cr_n[2]), .n_fremd(cr_n[3]), .n_paar(cr_n[4]),
        .n_schreib(cr_n[5]), .n_verdorben(cr_n[6]), .n_ueberlauf(cr_n[7])
    );

    // ================================================================ ZUSATZ, Postfach und Fenster im DDR2
    mer_zusatz #(.ZUS_W(ZUS_W), .POST_W(POST_W)) zs (
        .clk(clk24), .rst(~mm_lock),
        .z_reset(z_reset), .z_req_t(z_req_t), .z_adr(z_adr), .z_we(z_we), .z_din(z_din), .z_w16(z_w16), .z_din16(z_din16),
        .z_ack_t(z_ack_t), .z_q(z_q), .z_q16(z_q16),
        .ddr_addr(ddr_addr), .ddr_rd(ddr_rd), .ddr_we(ddr_we), .ddr_din(ddr_din), .ddr_be(ddr_be),
        .ddr_busy(ddr_busy), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_ready), .sperre(halt_s[1]),
        .ui_clk(ui_clk), .ui_rst(ui_rst),
        .c_addr(a1_addr), .c_cmd(a1_cmd), .c_en(a1_en), .c_rdy(a1_rdy), .c_wdf_data(a1_wd), .c_wdf_mask(a1_wm),
        .c_wdf_wren(a1_wren), .c_rd_data(c_rd_data), .c_rd_valid(a1_rv),
        .n_treffer(zs_n[0]), .n_fehl(zs_n[1]), .n_schreib(zs_n[2]), .n_ddr(zs_n[3])
    );

    mer_ddrwahl wahl (
        .ui_clk(ui_clk), .ui_rst(ui_rst),
        .a0_addr(a0_addr), .a0_cmd(a0_cmd), .a0_en(a0_en), .a0_rdy(a0_rdy), .a0_wdf_data(a0_wd), .a0_wdf_mask(a0_wm),
        .a0_wdf_wren(a0_wren), .a0_rd_valid(a0_rv),
        .a1_addr(a1_addr), .a1_cmd(a1_cmd), .a1_en(a1_en), .a1_rdy(a1_rdy), .a1_wdf_data(a1_wd), .a1_wdf_mask(a1_wm),
        .a1_wdf_wren(a1_wren), .a1_rd_valid(a1_rv),
        .c_addr(c_addr), .c_cmd(c_cmd), .c_en(c_en), .c_rdy(c_rdy), .c_wdf_data(c_wdf_data), .c_wdf_mask(c_wdf_mask),
        .c_wdf_wren(c_wdf_wren), .c_rd_valid(c_rd_valid)
    );

    // ================================================================ Bild: RGB565 in die Rahmenpuffer des Hosts
    wire pw_quiet, frame_tgl;
    mer_pixw #(.X0(0), .Y0(0), .COLS(640), .LINES(240)) pixw (     // cpc_pixw mit Zeilenabstand COLS statt 720 (mer_pixw.v)
        .sys_clk(clk24), .sys_rst(m_reset | halt_s[1]), .dotst(ce_pix), .rgb565({vr[7:3], vg[7:2], vb[7:3]}), .hblank(hblank), .vblank(vblank),
        .quiet(pw_quiet), .frame_tgl(frame_tgl), .latest(fb_latest), .seq(fb_seq), .overruns(fb_over),
        .fb_base(r_fbbase), .fb_stride(r_fbstride),
        .ui_clk(ui_clk), .ui_rst(ui_rst),
        .e_addr(e_addr), .e_cmd(e_cmd), .e_en(e_en), .e_rdy(e_rdy), .e_wdf_data(e_wdf_data), .e_wdf_mask(e_wdf_mask), .e_wdf_wren(e_wdf_wren)
    );

    // das Raster, auf das sich der Skalierer des Hosts einrastet (wie im CPC-Kern: schwarz, laeuft immer)
    reg [1:0] dph = 2'd0;
    reg [8:0] dx = 9'd0, dy = 9'd0;
    always @(posedge sys_clk) begin
        dph <= dph + 2'd1;
        if (dph == 2'd3) begin
            if (dx == 9'd503) begin dx <= 9'd0; dy <= (dy == 9'd311) ? 9'd0 : dy + 9'd1; end
            else dx <= dx + 9'd1;
        end
    end
    assign pix_color = 4'd0;
    assign pix_x = {1'b0, dx};
    assign pix_y = dy;

    // ================================================================ Ton
    reg signed [15:0] aud_l_s = 16'sd0, aud_r_s = 16'sd0;
    always @(posedge sys_clk) begin aud_l_s <= m_aud_l; aud_r_s <= m_aud_r; end   // PLATZHALTER: ohne saubere Uebergabe
    wire signed [23:0] al_l, al_r, ar_l, ar_r;
    zxcpc_audio aud_l (.clk(sys_clk), .a_in(aud_l_s), .mute(halted), .mclk(mclk), .audio_l(al_l), .audio_r(al_r));
    zxcpc_audio aud_r (.clk(sys_clk), .a_in(aud_r_s), .mute(halted), .mclk(mclk), .audio_l(ar_l), .audio_r(ar_r));
    // Die SID-Sockel: ihr Ton kommt als I2S vom Codec (links Sockel 1, rechts Sockel 2) und wird zugemischt, jeder
    // Sockel auf beide Seiten mit 0 dB. sid_sock_audio_c64u.v ist die Datei des C64-Kerns von TRX64U (c128 und c64scpu
    // bauen sie ebenfalls mit).
    wire signed [23:0] mix_l, mix_r;
    sid_sock_audio_c64u sid_ton (
        .mclk(mclk), .bclk(adc_bclk), .lrck(adc_lrck), .sdo(adc_sdo), .gain(32'h80808080), .en(r_sid_en[5:4]),
        .in_l(al_l), .in_r(ar_r), .out_l(mix_l), .out_r(mix_r)
    );
    assign audio_l = mix_l;
    assign audio_r = mix_r;

    // ================================================================ UDP-Stroeme (Seite 9 von mer_regs)
    // Unveraendert vom c64u-Kern: Bild- und Tonsender, ihr Umschalter und die Seite des Paketports. Ton ist der fertige
    // Mix (ORGEL und die echten SIDs). Stumm wie beim c64u (layer2_c64u.v), solange der Kern steht, die Anwendung pausiert
    // oder STREAM_MUTE gesetzt ist: der Host schaltet nur I2S/HDMI stumm (top.v c64_mute), der Strom laeuft an ihm vorbei,
    // und die SID-Sockel kaemen sonst im Halt weiter durch. Das Bild bleibt schwarz und der Bildstrom sendet nichts, auch
    // wenn das Menue ihn als gestartet meldet: der U64-Strom ist 384 x 272 mit 4-Bit-Farbnummern, der MERIDIAN hat
    // 640 x 480 mit 256 Farben - dafuer braucht es ein eigenes Format.
    (* ASYNC_REG = "TRUE" *) reg [2:0] mute_s = 3'b000;
    reg mute_c = 1'b0;
    always @(posedge clk24) mute_c <= halted | app_pause;
    always @(posedge mclk) mute_s <= {mute_s[1:0], mute_c | r_stream_mute};
    reg signed [23:0] snd_l = 24'sd0, snd_r = 24'sd0;
    always @(posedge mclk) begin
        snd_l <= mute_s[2] ? 24'sd0 : mix_l;
        snd_r <= mute_s[2] ? 24'sd0 : mix_r;
    end
    pktport_core_c64u strom (
        .cpu_clk(cpu_clk), .cpu_rst(cpu_rst), .vclk(sys_clk),
        .pix(4'd0), .px(10'd0), .py(9'd0), .v60(1'b0),
        .snd_clk(mclk), .snd_en(audio_sample_en), .in_l(snd_l), .in_r(snd_r),
        .udp_we(r_udp_we), .udp_addr(r_udp_addr), .udp_wdata(r_udp_wdata), .stream_ena({6'd0, r_stream_ena[1], 1'b0}),
        .pp_req(pp_req), .pp_grant(pp_grant), .pp_data(pp_data), .pp_valid(pp_valid), .pp_eof(pp_eof), .pp_ready(pp_ready)
    );

    // ================================================================ SID-Sockel (mer_sid.v)
    // Die Seite $CE00 teilen sich mer_sid ($CE00-$CE7F) und mer_leds ($CE80-$CEFF, Lauf 26)
    wire        sid_we;
    wire [7:0]  sid_adr, sid_din, sid_q, sid_q_s, led_q;
    assign sid_q = sid_adr[7] ? led_q : sid_q_s;
    mer_sid sid (
        .clk24(clk24), .rst(~mm_lock), .cpu_we(sid_we && !sid_adr[7]), .cpu_adr(sid_adr), .cpu_din(sid_din), .cpu_q(sid_q_s),
        .app_stb(sidc_s[2] ^ sidc_s[1]), .app_cmd(r_sid_cmd), .en(r_sid_en[1:0]),
        .sys_clk(sys_clk), .sys_rst(sys_rst),
        .p_addr(slot_a), .p_ahi_t(slot_ahi_t), .p_rw(slot_rw), .p_d_o(slot_d_o), .p_d_t(slot_d_t), .p_d_i(slot_d_i),
        .p_aoen(slot_aoen), .p_ddir(slot_ddir), .p_doen(slot_doen), .p_phi2(slot_phi2),
        .p_sid1(sid_sock1_n), .p_sid2(sid_sock2_n), .p_dma_n(slot_dma_n), .stand(sid_stand)
    );

    // ================================================================ LED-Leiste fuer Programme, Pegel (mer_leds.v)
    // Der Pegel misst mix_l/mix_r, den Mix des Kerns (MERIDIAN und SID-Sockel). Was man hoert, kommt danach: top.v nimmt
    // noch Klangregler, Lautstaerke und die Stummschaltung bei offenem Menue dazu. Die Anzeige zeigt also, was gespielt wird,
    // nicht wie laut der Host es ausgibt; bei offenem Menue schaltet die Anwendung sie selbst dunkel (meridian.cc).
    mer_leds leds (
        .clk24(clk24), .rst(~mm_lock | m_reset_r), .cpu_we(sid_we && sid_adr[7]), .cpu_adr(sid_adr[6:0]), .cpu_din(sid_din), .cpu_q(led_q),
        .mclk(mclk), .snd_en(audio_sample_en), .snd_l(mix_l), .snd_r(mix_r),
        .cpu_clk(cpu_clk), .rd_led(cw_addr[6:2]), .quitt_tgl(led_quitt), .farbe(led_farbe), .stand(led_stand), .pegel(led_pegel)
    );

    // ================================================================ Zustand
    // Halt des Hosts (Menue offen, Updater): der Bildschreiber faengt keine Zeile mehr an (sys_rst oben; das letzte fertige
    // Bild bleibt stehen, nach dem Halt geht es mit dem naechsten Bildanfang weiter), BOTE und DRAHT bekommen keinen
    // DDR2-Zugriff mehr (mer_zusatz sperre). Damit schreibt der MERIDIAN im Halt nichts ins Fenster des Updaters.
    // PLATZHALTER bleibt: die CPU laeuft weiter, der Rechner haelt noch nicht wirklich an (und schreibt Chip-RAM/ZUSATZ).
    assign halted  = halt_s[1] & pw_quiet;
    assign running = ~m_reset;
endmodule
