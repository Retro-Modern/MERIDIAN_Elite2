// MERIDIAN (meridian_e2): der Bildschreiber in die Rahmenpuffer des Hosts. Kopie von TRX64U-MultiCore cores/cpc/trx/cpc_pixw.v
// (GPL-3 wie das ganze Projekt, Stand 20.11.2026), mit EINER Aenderung: der Zeilenabstand im DDR2 ist COLS Pixel statt fest 720.
//
// Warum eine Kopie: cpc_pixw rechnet die Zeilenadresse als drow * 720 (Schiebesumme), unabhaengig von COLS. Der MERIDIAN schreibt
// COLS = 640, die Kern-Anwendung meldet dem Host aber einen Abstand von 1280 Bytes (640 x 2, desc.h PX_STRIDE). Mit cpc_pixw lag
// Zeile n um n x 160 Bytes hinter der Stelle, an der der Host sie liest - das Bild waere verschert. Gefunden in der Gegenpruefung der DDR2-Belegung (LIESMICH, Befund 5); Alex bekommt den Vorschlag eines Parameters.
// Das Original faellt nicht auf, weil der CPC genau 720 Pixel breit ist.
//
// Der Rest ist unveraendert, die englische Beschreibung des Originals folgt:
//
// T92 D6: the CPC picture into a frame buffer in the DDR2 for the host's pixel layer (pix_layer.v): RGB565, 720 x 540 source pixels (every CPC
// line twice), 1,440 bytes a row, three buffers (the layer shows one, the app flips on the frame-done report, the core writes the next
// buffer in the ring). Written for this project (TREX), no upstream code; it follows cores/c264/rtl/trx/c264_pixw.v (the same line buffer in
// sys_clk, the same hand-over to ui_clk by a toggle), with the line written twice.
//
// Everything on the sys_clk side moves only on `dotst`, one strobe per Gate Array pixel (16 MHz) at the phase where the colour table's output is
// settled, so the pause (no Gate Array clocks) stops it too. A pixel is one 16 MHz clock; the window is COLS pixels wide from the X0'th pixel
// after `hblank` ends (the Gate Array's HSYNC) and LINES lines from the Y0'th line after `vblank` ends (its VSYNC). Pixels are packed little
// endian, 8 to a 128-bit word (90 words a row). A completed line goes to the ui_clk side by a toggle; that side writes each word through the
// host's e_ port twice, to row 2n and row 2n+1 (MIG command, data with the command, one command at a time).
`timescale 1ns / 1ps
module mer_pixw #(
    parameter integer X0 = 168,
    parameter integer Y0 = 31,
    parameter integer COLS = 720,
    parameter integer LINES = 270
) (
    input  wire         sys_clk,
    input  wire         sys_rst,
    input  wire         dotst,
    input  wire [15:0]  rgb565,
    input  wire         hblank,
    input  wire         vblank,
    output wire         quiet,                        // sys_clk: no line is on its way to the DDR2
    output reg          frame_tgl = 1'b0,             // toggles with every complete frame
    output reg  [7:0]   latest = 8'd0,                // b7 valid, b1:0 the buffer of the newest complete frame
    output reg  [7:0]   seq = 8'd0,
    output reg  [15:0]  overruns = 16'd0,
    // quasi static, from the app (cpu_clk)
    input  wire [31:0]  fb_base,                      // DDR2 byte address of buffer 0
    input  wire [31:0]  fb_stride,                    // bytes between the buffers
    // ui_clk: the host's e_ port
    input  wire         ui_clk,
    input  wire         ui_rst,
    output reg  [26:0]  e_addr = 27'd0,
    output reg  [2:0]   e_cmd = 3'd0,
    output reg          e_en = 1'b0,
    input  wire         e_rdy,
    output reg  [127:0] e_wdf_data = 128'd0,
    output wire [15:0]  e_wdf_mask,
    output wire         e_wdf_wren
);
    localparam integer WORDS = COLS / 8;
    // ------------------------------------------------------------------ sys_clk side
    reg         hb_d = 1'b1, vb_d = 1'b1;
    reg         in_frame = 1'b0;
    reg [10:0]  x = 11'd0;                            // pixels since hblank ended
    reg [9:0]   ly = 10'h3FF;                         // lines since vblank ended
    reg         cap = 1'b0;                           // this line is in the window
    reg [9:0]   cap_row = 10'd0;
    reg [127:0] acc = 128'd0;
    reg [2:0]   pk = 3'd0;
    reg [6:0]   grp = 7'd0;
    reg         half = 1'b0;
    reg [1:0]   fcnt = 2'd0;                          // buffer of the frame that starts next
    reg [1:0]   fwb = 2'd0;                           // buffer of this frame
    reg [63:0]  lb [0:511];                           // 64 bit entries (4 pixels): one RAMB36 instead of two for the 128 bit words
    reg         ln_tgl = 1'b0;
    reg [9:0]   ln_row = 10'd0;
    reg [1:0]   ln_wb = 2'd0;
    reg         ln_half = 1'b0;
    reg         waiting_last = 1'b0;
    wire        ack_tgl;
    (* ASYNC_REG = "TRUE" *) reg [1:0] ack_s = 2'b00;
    assign quiet = (ack_s[1] == ln_tgl);

    reg         ls, fs, fe, in_n, cap_n, last_word;
    reg [10:0]  x_n;
    reg [9:0]   ly_n, row_n;
    reg [2:0]   pk_n;
    reg [6:0]   grp_n;
    reg         pix_cap;
    always @* begin
        ls = hb_d & ~hblank;
        fs = vb_d & ~vblank;
        fe = ~vb_d & vblank;
        in_n = (in_frame | fs) & ~fe;
        x_n = x; ly_n = ly; cap_n = cap; pk_n = pk; grp_n = grp; row_n = cap_row;
        last_word = 1'b0;
        pix_cap = 1'b0;
        if (fs) begin ly_n = 10'h3FF; cap_n = 1'b0; end
        if (fe) cap_n = 1'b0;
        if (ls) begin
            x_n = 11'd0; pk_n = 3'd0; grp_n = 7'd0;
            if (in_n && !vblank) begin
                ly_n = ly_n + 10'd1;
                cap_n = (ly_n >= Y0) && (ly_n < Y0 + LINES);
                row_n = ly_n - Y0;
            end else cap_n = 1'b0;
        end
        if (!hblank) begin
            if (cap_n && x_n >= X0 && x_n < X0 + COLS) begin
                pix_cap = 1'b1;
                pk_n = pk_n + 3'd1;
                if (pk_n == 3'd0) begin
                    grp_n = grp_n + 7'd1;
                    if (grp_n == WORDS) last_word = 1'b1;
                end
            end
            x_n = x_n + 11'd1;
        end
    end

    always @(posedge sys_clk) begin
        ack_s <= {ack_s[0], ack_tgl};
        if (dotst) begin
            hb_d <= hblank; vb_d <= vblank;
            if (fs) begin fwb <= fcnt; fcnt <= (fcnt == 2'd2) ? 2'd0 : fcnt + 2'd1; waiting_last <= 1'b0; end
            if (pix_cap) begin
                acc <= {rgb565, acc[127:16]};
                if (pk_n == 3'd4 || pk_n == 3'd0) lb[{half, grp, pk_n == 3'd0}] <= {rgb565, acc[127:80]};      // one write port: the first four pixels of the word, then the last four
            end
            x <= x_n; ly <= ly_n; cap <= cap_n; pk <= pk_n; grp <= grp_n; cap_row <= row_n; in_frame <= in_n;
            if (last_word) begin
                if (ack_s[1] != ln_tgl) overruns <= overruns + 16'd1;
                ln_tgl <= ~ln_tgl;
                ln_row <= row_n; ln_wb <= fwb; ln_half <= half;
                half <= ~half;
                cap <= 1'b0;
                if (row_n == LINES - 1) waiting_last <= 1'b1;
            end
        end
        if (waiting_last && ack_s[1] == ln_tgl) begin
            waiting_last <= 1'b0;
            frame_tgl <= ~frame_tgl;
            latest <= {1'b1, 5'd0, fwb};
            seq <= seq + 8'd1;
        end
        if (sys_rst) begin in_frame <= 1'b0; waiting_last <= 1'b0; cap <= 1'b0; end
    end

    // ------------------------------------------------------------------ ui_clk side
    (* ASYNC_REG = "TRUE" *) reg [2:0] ln_s = 3'b000;
    reg         ack_r = 1'b0;
    assign ack_tgl = ack_r;
    reg [63:0]  lb_q = 64'd0, lb_lo = 64'd0;
    reg [8:0]   rd_a = 9'd0;
    reg [3:0]   us = 4'd0;
    reg [6:0]   ug = 7'd0;
    reg [9:0]   u_row = 10'd0;
    reg [1:0]   u_wb = 2'd0;
    reg         u_half = 1'b0;
    reg         u_pass = 1'b0;
    reg [31:0]  b_a = 32'd0, b_b = 32'd0, b_q = 32'h01D00000;
    reg [31:0]  s_a = 32'd0, s_b = 32'd0, s_q = 32'h00100000;
    reg [26:0]  buf_w = 27'd0;
    localparam U_IDLE = 4'd0, U_BASE = 4'd1, U_RD = 4'd2, U_W1 = 4'd3, U_W2 = 4'd4, U_W3 = 4'd7, U_PUT = 4'd5, U_NEXT = 4'd6;
    // 16-bit units: a source row is COLS, a word 8; the row of the DDR2 is 2n (first pass) or 2n+1 (second)
    // MERIDIAN: hier stand fest "x 720". Fuer 640 und 720 bleibt es eine Schiebesumme wie im Original (keine DSP, gleiche Tiefe),
    // jede andere Breite multipliziert.
    wire [9:0]  drow = {u_row[8:0], u_pass};
    wire [26:0] row_w;
    generate
        if (COLS == 640)      assign row_w = ({17'd0, drow} << 9) + ({17'd0, drow} << 7);                                                 // x 640
        else if (COLS == 720) assign row_w = ({17'd0, drow} << 9) + ({17'd0, drow} << 7) + ({17'd0, drow} << 6) + ({17'd0, drow} << 4);   // x 720
        else                  assign row_w = {17'd0, drow} * COLS;
    endgenerate
    wire [26:0] base_w = b_q[27:1];
    wire [26:0] stride_w = s_q[27:1];
    assign e_wdf_mask = 16'h0000;
    assign e_wdf_wren = e_en & (e_cmd == 3'b000);

    always @(posedge ui_clk) begin
        ln_s <= {ln_s[1:0], ln_tgl};
        lb_q <= lb[rd_a];
        b_a <= fb_base;   b_b <= b_a;   if (b_a == b_b) b_q <= b_b;
        s_a <= fb_stride; s_b <= s_a;   if (s_a == s_b) s_q <= s_b;
        if (ui_rst) begin
            us <= U_IDLE; e_en <= 1'b0;
        end else case (us)
        U_IDLE: if (ln_s[2] != ln_s[1]) begin
            u_row <= ln_row; u_wb <= ln_wb; u_half <= ln_half; ug <= 7'd0; u_pass <= 1'b0;
            us <= U_BASE;
        end
        U_BASE: begin
            buf_w <= base_w + (u_wb == 2'd0 ? 27'd0 : u_wb == 2'd1 ? stride_w : {stride_w[25:0], 1'b0});
            us <= U_RD;
        end
        U_RD: begin rd_a <= {u_half, ug, 1'b0}; us <= U_W1; end
        U_W1: begin rd_a <= {u_half, ug, 1'b1}; us <= U_W2; end                   // lb_q is taking the low half
        U_W2: begin lb_lo <= lb_q; us <= U_W3; end                                 // and now the high half
        U_W3: begin
            e_wdf_data <= {lb_q, lb_lo};
            e_addr <= buf_w + row_w + {17'd0, ug, 3'd0};
            e_cmd <= 3'b000;
            e_en <= 1'b1;
            us <= U_PUT;
        end
        U_PUT: if (e_rdy) begin e_en <= 1'b0; us <= U_NEXT; end
        U_NEXT: begin
            if (ug == WORDS - 1) begin
                if (!u_pass) begin u_pass <= 1'b1; ug <= 7'd0; us <= U_RD; end
                else begin ack_r <= ln_s[2]; us <= U_IDLE; end
            end else begin ug <= ug + 7'd1; us <= U_RD; end
        end
        default: us <= U_IDLE;
        endcase
    end
endmodule
