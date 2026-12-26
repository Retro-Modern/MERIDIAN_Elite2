// MERIDIAN-Fassung von host/bling_io.v (TRX64U, OPT-bling): dazu ein Farbspeicher fuer die LED-Leiste der Tastatur.
// Warum eine eigene Fassung: Alex hat die Lichteffekte aus dem Bitstrom genommen (ADR 0007, 620 -> 69 LUT), weil der
// C64-Kern knapp ist. Der MERIDIAN will die Leiste selbst setzen (21.11.2026, Lauf 24). Statt der Effekt-Maschine
// gibt es nur einen Speicher mit einer Farbe je LED; Effekte rechnet die Anwendung. Ohne Schreibzugriff verhaelt sich die
// Leiste genau wie bei Alex (70 dunkel, die 71. ist das Betriebslaempchen), der Pruefstand host/sim/tb_bling_io.v gilt weiter
// bis auf seinen letzten Teil, der Muell in 0x900.. schreibt (der schaltet hier die eigenen Farben ein).
//
// Neu (die Anwendung schreibt Bytes nach 0x10100000 + addr):
//   0x600-0x6FF  Farben der 64 LEDs der Seite 0x904: LED 64*Seite + i auf 0x600 + 4*i, +0 Rot, +1 Gruen, +2 Blau, +3 Helligkeit
//                dieser LED auf der Gehaeuseleiste (0..31; 0 = die von 0x902). Lesen gibt 0.
//                Seiten seit 25.12.2026 abends: bis dahin lagen LED 64..127 auf 0x700-0x7FF. Dorthin laesst ultimate_sys.vhd nichts durch,
//                und 0x700-0x70F ist der I2C-Baustein der Platine (app_i2c.v) - LED 64..69 blieben dunkel. Die Helligkeit je LED gibt es seit Lauf 26: die
//                Leiste summt, wenn sie Farbkanaele per PWM dimmt, das 5-Bit-Feld dimmt still (LIESMICH, Lauf 25). Die
//                Anwendung stellt darum den hellsten Kanal auf 255 und dimmt hier.
//   0x900        Zahl der LEDs mit eigener Farbe (1..128, 0 = 128); nach dem Reset 71. Gesendet werden immer mindestens
//                71 (die LEDs dahinter dunkel, das Laempchen weiter vom Host), sonst blieben sie auf ihrem letzten Wert stehen
//   0x901        b0 eigene Farben an (sonst dunkel); b1 mit b0: auch die 71. LED (Index 70) aus dem Speicher statt des Laempchens
//   0x902        Helligkeit der Gehaeuseleiste (APA102, 0..31), nach dem Reset 31
//   0x903        Gehaeuseleiste: b1 Pins treiben (sonst still auf 0, wie bei Alex; nach dem Reset 0; bei APA102 wirkt es erst
//                an der naechsten Rahmengrenze, sonst bekaeme die erste LED ein halbes Wort - seit Lauf 26),
//                b0 Art: 0 APA102 (Takt + Daten), 1 WS2812 (nur LED_DATA, dieselbe Kette wie BLING_LED)
//   0x904        b0 Seite des Farbfensters: 0 = LED 0..63, 1 = LED 64..127; nach dem Reset 0
// Zwei Leisten aus demselben Speicher: BLING_LED ist die WS2812-Kette der C64U-Tastatur (70 + Laempchen). Die Ultimate 64
// Elite II hat die nicht; dort leuchtet nur die Gehaeuseleiste an LED_DATA/LED_CLOCK (M15/R14), APA102 mit Takt oder WS2812.
// Gideons gespeicherte Einstellung auf dem Pruefgeraet (Flash-Sicherung 20.11.2026, Satz "SDEL"): APA102, 24 LEDs, Modus
// Aus. APA102 ist aber auch Gideons Vorgabe, und bei "Aus" hat die niemand geprueft - darum ist die Art umschaltbar (0x903),
// statt sie zu raten. Gezaehlt: 24 LEDs. Alex' Host haelt beide Pins auf 0 (OPT-bling), darum blieb sie in Lauf 24
// dunkel. Gesendet werden alle LEDs des Rahmens; was hinter dem Ende der Leiste ankommt, faellt hinten heraus.
// Der Speicher ist verteiltes RAM (3 x 128 x 8, Block-RAM ist im Grosskern fast voll) und wird nicht geloescht; nach dem
// Reset ist 0x901 = 0, also dunkel, bis die Anwendung ihn wieder einschaltet.
//
// The app's keyboard-board registers (ultimate_sys hands over IO
// 0x10100600-0x101009FF, bl_addr = address bits 11:0):
//   0x800-0x803  Bling RX (software/system/u64.h BLING_RX_*): the bytes the
//                keyboard board sends on BLING_KEYB (bling_keyboard, sys_clk)
//                in a 16-byte FIFO
//                +0 DATA  oldest byte
//                +1 GET   write: drop it
//                +2 FLAGS b7 data available, b2 board installed, b1 SHIFT
//                         LOCK down, b0 shift lock off (write: the menu's
//                         scan sees no SHIFT from it)
//                +3 IRQEN b0: ITU high IRQ 4 while data is available
//   (Alex: everything else ignored, OPT-bling. Hier gilt fuer 0x600-0x6FF und 0x900-0x904 der Kopf oben; Lesen gibt 0.)
// BLING_LED carries a fixed WS2812 frame, refreshed all the time: 70 LEDs
// dark, the 71st is the C64U's power lamp (T159 D3/D4/D5, every core):
//   lamp_en = 0: dark, amber while SHIFT LOCK is locked
//   lamp_en = 1: red = the core runs (a real C64's power LED); SHIFT LOCK locked = yellow, steady, over everything;
//                else hd_act = blue/off flicker, else drive_act = red/off flicker (the red goes off); ~9 Hz, 50 %, from one free-running
//                phase; each activity is held for one full flicker period so a short access still shows. Levels 0x80 (the old 0x24 was
//                hardly visible on the board).
// WS2812: 800 kHz, 0 = 0.35 us high, 1 = 0.8 us high, then 310 us low.
module bling_io #(
    parameter integer CLK_HZ = 100000000,
    parameter integer FLICK_HALF = CLK_HZ / 18      // clocks per half period of the flicker: ~9 Hz
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        we,
    input  wire [11:0] addr,
    input  wire  [7:0] wdata,
    output reg   [7:0] rdata,               // one clock after addr
    output wire        irq,
    // from bling_keyboard (sys_clk): rx_tgl toggles with each byte in rx_byte
    input  wire        rx_tgl,
    input  wire  [7:0] rx_byte,
    input  wire        locked,
    input  wire        drive_act,           // a drive motor runs or the hard disk is accessed (cpu_clk); the floppy flicker
    input  wire        hd_act,              // the hard disk is accessed (cpu_clk): the blue flicker, wins over drive_act
    input  wire        lamp_en,             // the app switched "LED Load Indicator" on (cpu_clk)
    output reg         lock_off = 1'b0,
    output reg         bling_led = 1'b0,
    output reg         leiste_data = 1'b0,  // Gehaeuseleiste der Elite II (LED_DATA)
    output reg         leiste_clk = 1'b0    // (LED_CLOCK)
);
    wire sel_rx = addr[11:8] == 4'h8;

    // ---- Bling RX ----
    (* ASYNC_REG = "TRUE" *) reg [1:0] tgl_s = 2'b00, lock_s = 2'b00;
    reg        tgl_d = 1'b0;
    reg  [7:0] fifo [0:15];
    reg  [4:0] wp = 5'd0, rp = 5'd0;
    reg        irqen = 1'b0;
    wire       avail = wp != rp;
    wire       full  = (wp ^ rp) == 5'b10000;
    always @(posedge clk) begin
        tgl_s  <= {tgl_s[0], rx_tgl};
        lock_s <= {lock_s[0], locked};
        tgl_d  <= tgl_s[1];
        if (tgl_d != tgl_s[1] && !full) begin   // rx_byte has been still for 2 clocks
            fifo[wp[3:0]] <= rx_byte;
            wp <= wp + 5'd1;
        end
        if (we && sel_rx) case (addr[1:0])
            2'd1: if (avail) rp <= rp + 5'd1;
            2'd2: lock_off <= wdata[0];
            2'd3: irqen <= wdata[0];
            default: ;
        endcase
        if (rst) begin
            wp <= 5'd0; rp <= 5'd0; irqen <= 1'b0; lock_off <= 1'b0;
        end
    end
    assign irq = irqen & avail;

    reg        rsel = 1'b0;
    reg  [7:0] rx_rdata = 8'h00;
    always @(posedge clk) begin
        rsel <= sel_rx;
        case (addr[1:0])
        2'd0: rx_rdata <= fifo[rp[3:0]];
        2'd2: rx_rdata <= {avail, 4'd0, 1'b1, lock_s[1], lock_off};
        2'd3: rx_rdata <= {7'd0, irqen};
        default: rx_rdata <= 8'h00;
        endcase
    end
    always @(*) rdata = rsel ? rx_rdata : 8'h00;

    // ---- Farbspeicher (Lauf 24) ----
    wire       sel_col = addr[11:8] == 4'h6;            // 0x600-0x6FF, mehr laesst ultimate_sys.vhd nicht durch
    reg        seite = 1'b0;                            // 0x904: LED 64..127
    wire [6:0] sadr  = {seite, addr[7:2]};
    reg  [7:0] mem_r [0:127], mem_g [0:127], mem_b [0:127];
    reg  [4:0] mem_h [0:127];                           // Helligkeit je LED (Lauf 26), nur fuer die Gehaeuseleiste
    integer z;
    initial for (z = 0; z < 128; z = z + 1) begin mem_r[z] = 8'h00; mem_g[z] = 8'h00; mem_b[z] = 8'h00; mem_h[z] = 5'd0; end
    reg  [6:0] len  = 7'd71;                            // 0 = 128
    reg  [1:0] ctl  = 2'b00;
    reg  [4:0] hell = 5'd31;
    reg        ws   = 1'b0;                             // Art der Gehaeuseleiste, 0x903 b0
    reg        treiben = 1'b0;                          // 0x903 b1: die Pins der Gehaeuseleiste ueberhaupt treiben
    always @(posedge clk) begin
        if (we && sel_col) case (addr[1:0])
            2'd0: mem_r[sadr] <= wdata;
            2'd1: mem_g[sadr] <= wdata;
            2'd2: mem_b[sadr] <= wdata;
            2'd3: mem_h[sadr] <= wdata[4:0];
        endcase
    end
    always @(posedge clk) begin
        if (we && addr == 12'h900) len <= wdata[6:0];
        if (we && addr == 12'h901) ctl <= wdata[1:0];
        if (we && addr == 12'h902) hell <= wdata[4:0];
        if (we && addr == 12'h903) begin ws <= wdata[0]; treiben <= wdata[1]; end
        if (we && addr == 12'h904) seite <= wdata[0];
        if (rst) begin len <= 7'd71; ctl <= 2'b00; hell <= 5'd31; ws <= 1'b0; treiben <= 1'b0; seite <= 1'b0; end
    end

    // ---- der WS2812-Rahmen, G R B je LED; die 71. (Index 70) ist das Betriebslaempchen ----
    localparam integer T_BIT = CLK_HZ / 800000;             // 1.25 us
    localparam integer T_0H  = CLK_HZ / 1000 * 35 / 100000; // 0.35 us
    localparam integer T_1H  = CLK_HZ / 1000 * 80 / 100000; // 0.8 us
    localparam integer T_RES = CLK_HZ / 1000 * 310 / 1000;  // 310 us
    localparam [6:0]   LAMP  = 7'd70;
    localparam [23:0]  AMBER = 24'h1E2400;                  // SHIFT LOCK with the indicator off
    localparam [23:0]  YELLOW = 24'h808000;
    localparam [23:0]  RED   = 24'h008000;
    localparam [23:0]  BLUE  = 24'h000080;
    reg [14:0] t = 15'd0;                   // clocks in the bit, or in the reset gap
    reg  [6:0] k = 7'd0;                    // LED of the frame
    reg  [4:0] b = 5'd0;                    // bit of the LED, 0 = MSB (G7)
    reg        gap = 1'b1;
    reg [23:0] sh = 24'h000000;             // the LED being sent, MSB first
    reg [23:0] lamp = 24'h000000;           // the lamp's colour of this frame
    reg  [6:0] len_f = 7'd71;               // length and switches of this frame (held for a whole frame)
    reg  [1:0] ctl_f = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [1:0] act_s = 2'b00, hd_s = 2'b00, en_s = 2'b00;
    always @(posedge clk) begin act_s <= {act_s[0], drive_act}; hd_s <= {hd_s[0], hd_act}; en_s <= {en_s[0], lamp_en}; end
    reg [23:0] fl_cnt = 24'd0, act_hold = 24'd0, hd_hold = 24'd0;
    reg        ph = 1'b1;                   // flicker phase: 1 = lit
    always @(posedge clk) begin
        if (fl_cnt == FLICK_HALF - 1) begin fl_cnt <= 24'd0; ph <= ~ph; end else fl_cnt <= fl_cnt + 24'd1;
        if (act_s[1]) act_hold <= 2 * FLICK_HALF; else if (act_hold != 24'd0) act_hold <= act_hold - 24'd1;
        if (hd_s[1])  hd_hold  <= 2 * FLICK_HALF; else if (hd_hold  != 24'd0) hd_hold  <= hd_hold  - 24'd1;
    end
    wire        hd_on  = hd_s[1]  || hd_hold  != 24'd0;
    wire        act_on = act_s[1] || act_hold != 24'd0;
    wire [23:0] col_next = en_s[1] ? (lock_s[1] ? YELLOW :
                                      hd_on     ? (ph ? BLUE : 24'h000000) :
                                      act_on    ? (ph ? RED  : 24'h000000) : RED)
                                   : (lock_s[1] ? AMBER : 24'h000000);
    // die Farbe der LED kn, die als naechste geladen wird (im Gap: LED 0 des naechsten Rahmens, mit len/ctl von jetzt)
    wire        in_gap = gap;
    wire  [6:0] kn     = in_gap ? 7'd0 : k + 7'd1;
    wire  [1:0] cn     = in_gap ? ctl : ctl_f;
    wire [23:0] ram_c  = {mem_g[kn], mem_r[kn], mem_b[kn]};
    wire [23:0] lamp_n = in_gap ? col_next : lamp;
    // Der Rahmen ist immer mindestens 71 LEDs lang: WS2812 behalten ihren letzten Wert, eine kuerzere Laenge liesse die LEDs
    // dahinter und das Laempchen stehen (Gegenpruefung F5). LEDs ab der Laenge sind dunkel. Das Laempchen kommt nur dann aus dem
    // Speicher, wenn b0 UND b1 gesetzt sind und es innerhalb der Laenge liegt; sonst zeigt es der Host (F6).
    wire        jenseits = len_f != 7'd0 && kn >= len_f;     // gilt fuer die LED kn dieses Rahmens (im Gap nicht benutzt: kn = 0)
    wire        aus_ram  = cn[0] && !(in_gap ? (len != 7'd0 && kn >= len) : jenseits);
    wire [23:0] led_n  = (kn == LAMP && !(cn[1] && aus_ram)) ? lamp_n : (aus_ram ? ram_c : 24'h000000);
    wire  [6:0] last   = (len_f == 7'd0) ? 7'd127 : (len_f < 7'd71) ? 7'd70 : len_f - 7'd1;
    always @(posedge clk) begin
        if (gap) begin
            bling_led <= 1'b0;
            t <= t + 15'd1;
            if (t == T_RES) begin
                gap <= 1'b0; t <= 15'd0; k <= 7'd0; b <= 5'd0;
                sh <= led_n; lamp <= col_next; len_f <= len; ctl_f <= ctl;
            end
        end else begin
            bling_led <= t < (sh[23] ? T_1H : T_0H);
            if (t == T_BIT - 1) begin
                t <= 15'd0;
                if (b == 5'd23) begin
                    b <= 5'd0;
                    if (k == last) gap <= 1'b1;
                    else begin k <= k + 7'd1; sh <= led_n; end
                end else begin
                    b <= b + 5'd1; sh <= {sh[22:0], 1'b0};
                end
            end else
                t <= t + 15'd1;
        end
        if (rst) begin gap <= 1'b1; t <= 15'd0; k <= 7'd0; b <= 5'd0; bling_led <= 1'b0; end
    end
    // ---- die Gehaeuseleiste der Elite II: APA102 an LED_DATA/LED_CLOCK ----
    // Rahmen: 32 Nullen, je LED 32 Bit (111, Helligkeit 5 Bit, B, G, R, MSB zuerst), dann 64 Einsen (der Takt muss die Daten
    // durch alle LEDs schieben: je LED ein halbes Bit Verzug). Takt cpu_clk/64 = 1,56 MHz; die Daten wechseln an der fallenden
    // Flanke, die LEDs lesen an der steigenden. Ein Rahmen dauert 2,7 ms und wird ohne Pause wiederholt.
    // Gelesen wird ueber den Schreibport des Farbspeichers (der zweite Port gehoert der WS2812-Kette): so legt Vivado den
    // Speicher nicht doppelt an (Gegenpruefung 21.11.2026: +96 LUTRAM). a_puf holt die Farbe der naechsten LED in jedem Takt
    // ohne Schreibzugriff (davon gibt es zwischen zwei Worten 2048), und erst zu Beginn eines Worts wird das ganze Wort mit
    // Helligkeit und Schaltern in a_sh uebernommen - kein langer Pfad bis zum Pin, und kein Wort aus halb alten Werten.
    localparam [12:0] A_LEDS = 13'd32, A_ENDE = 13'd32 + 13'd4096, A_LETZT = 13'd32 + 13'd4096 + 13'd63;
    reg        apa_data = 1'b0, apa_clk = 1'b0;
    reg  [4:0] a_div = 5'd0;
    reg [12:0] a_bit = 13'd0;
    reg  [6:0] a_naechste = 7'd0;                       // die LED, deren Wort als naechstes beginnt
    reg [23:0] a_puf = 24'h000000;                      // ihre Farbe (B G R)
    reg  [4:0] a_hpuf = 5'd0;                           // ihre Helligkeit (0: die der ganzen Leiste)
    reg        treiben_f = 1'b0;                        // treiben, uebernommen an der Rahmengrenze
    reg [31:0] a_sh = 32'h00000000;
    wire       a_wahl = we && sel_col;
    wire [6:0] a_adr  = a_wahl ? sadr : a_naechste;
    always @(posedge clk) if (!a_wahl) begin a_puf <= {mem_b[a_adr], mem_g[a_adr], mem_r[a_adr]}; a_hpuf <= mem_h[a_adr]; end
    always @(posedge clk) begin
        a_div <= a_div + 5'd1;
        if (a_div == 5'd31) begin
            apa_clk <= ~apa_clk;
            if (apa_clk) begin                  // fallende Flanke: das naechste Bit anlegen
                a_bit <= (a_bit == A_LETZT) ? 13'd0 : a_bit + 13'd1;
                if (a_bit < A_LEDS || a_bit >= A_ENDE)
                    apa_data <= a_bit >= A_ENDE;            // Startrahmen 0, Endrahmen 1
                else if (a_bit[4:0] == 5'd0) begin         // erstes Bit einer LED: das Wort festhalten
                    apa_data   <= 1'b1;
                    a_sh       <= {2'b11, a_hpuf != 5'd0 ? a_hpuf : hell, (ctl[0] && !(len != 7'd0 && a_naechste >= len)) ? a_puf : 24'h000000, 1'b0};
                    a_naechste <= a_naechste + 7'd1;
                end else begin
                    apa_data <= a_sh[31];
                    a_sh     <= {a_sh[30:0], 1'b0};
                end
                if (a_bit == A_LETZT) a_naechste <= 7'd0;
                if (a_bit == 13'd0) treiben_f <= treiben && !ws;   // mit dem ersten Bit des Startrahmens: ganze Rahmen oder keine
            end
        end
        if (rst) begin a_div <= 5'd0; a_bit <= 13'd0; apa_clk <= 1'b0; apa_data <= 1'b0; a_naechste <= 7'd0; treiben_f <= 1'b0; end
    end
    // Ausgang: APA102 oder die WS2812-Kette (GRB, mindestens 71 LEDs, ein Takt spaeter - die Pulslaengen bleiben gleich).
    // Ohne 0x903 b1 bleiben beide Pins still auf 0 wie bei Alex: derselbe Bitstrom laeuft auch auf Geraeten, an deren
    // Anschluss eine andere Leiste haengt (oder keine), und die sollen nichts bekommen, solange niemand sie einschaltet.
    always @(posedge clk) begin
        leiste_data <= ws ? (treiben ? bling_led : 1'b0) : (treiben_f ? apa_data : 1'b0);
        leiste_clk  <= ws ? 1'b0 : (treiben_f ? apa_clk : 1'b0);
    end
endmodule
