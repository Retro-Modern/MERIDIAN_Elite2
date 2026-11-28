// MERIDIAN auf dem Elite II (TRX64U-Monolith): Tastatur. Die C64-Matrix des Hosts wird zu PS/2-Ereignissen,
// wie PFORTE sie vom MiSTer kennt: ps2_key = {Wechsel, gedrueckt, E0, Scancode Satz 2}.
//
// Eine Wanderung ueber die 64 Tasten, eine je Takt; jede Aenderung wird ein Ereignis.
// keys[Spalte*8 + Zeile] = 1, solange die Taste unten ist (host/c64u_keyboard.v; auf dem Elite II gemessen:
// A = 10, RETURN = 1, Leertaste = 60, C= = 61). Das ist genau die Nummerierung der Tasten 0-63 des MEGA65, die
// Tabelle ist daher die von meridian_m65/CORE/rtl/m65_tasten.sv. Die Zeichen nach C64-Aufdruck - Umschalt+3 = #,
// Umschalt+CRSR rechts/runter = links/hoch, Umschalt+INST/DEL = Einfuegen, Umschalt+F1 = F2 ... - macht das Kern-ROM,
// weil meridian_e2.v ihm layout_m65 = 1 gibt. RESTORE kommt ueber keys nicht herein und bleibt stumm.
// PFORTE nimmt jeden Wechsel von [10] im selben Takt in seinen FIFO (meridian/rtl/pforte.sv), zwei Ereignisse in
// aufeinanderfolgenden Takten gehen also beide hinein. Ein Ereignis ueber REST (rest_key) wartet, bis die Wanderung einen
// Takt ohne eigenes Ereignis hat; vorher ging es verloren, wenn im selben Takt eine Taste wechselte.
// C= + F1/F3/F5/F7 = F9/F10/F11/F12 (22.11.2026): Die C64-Tastatur hat
// nur F1-F8, HORIZONT braucht F10 fuer die Menues. Im Kern-ROM ist dafuer kein Platz (die Liste lief in die
// Sprungtabelle), deshalb hier. Ob eine F-Taste mit C= gedrueckt wurde, merkt sich fmega je Taste, damit das Loslassen
// denselben Code meldet, auch wenn C= schon vorher losgelassen wurde. C= selbst geht weiter als E0 1F (MEGA) hinaus;
// F-Tasten geben im ROM kein Zeichen, MEGA + F9 kommt deshalb unveraendert an (Umschalt + C= + F1 wird so zu F10).
module mer_tasten (
    input  wire        clk,
    input  wire [63:0] keys,            // vom Host, beliebiger Takt
    input  wire        rest_neu,        // ein Takt: rest_key ist neu (ueber REST getippt)
    input  wire [9:0]  rest_key,        // {gedrueckt, E0, Scancode}
    output reg  [10:0] ps2_key = 11'd0
);
    function [9:0] scancode(input [5:0] t);    // {belegt, E0, Scancode}
        case (t)
            6'd0:  scancode = {2'b10, 8'h66};   // INST/DEL   -> Rueckschritt
            6'd1:  scancode = {2'b10, 8'h5A};   // RETURN
            6'd2:  scancode = {2'b11, 8'h74};   // CRSR rechts
            6'd3:  scancode = {2'b10, 8'h83};   // F7
            6'd4:  scancode = {2'b10, 8'h05};   // F1
            6'd5:  scancode = {2'b10, 8'h04};   // F3
            6'd6:  scancode = {2'b10, 8'h03};   // F5
            6'd7:  scancode = {2'b11, 8'h72};   // CRSR runter
            6'd8:  scancode = {2'b10, 8'h26};   // 3
            6'd9:  scancode = {2'b10, 8'h1D};   // W
            6'd10: scancode = {2'b10, 8'h1C};   // A
            6'd11: scancode = {2'b10, 8'h25};   // 4
            6'd12: scancode = {2'b10, 8'h35};   // Z (deutsches ROM: Lage des US-Y)
            6'd13: scancode = {2'b10, 8'h1B};   // S
            6'd14: scancode = {2'b10, 8'h24};   // E
            6'd15: scancode = {2'b10, 8'h12};   // Umschalt links
            6'd16: scancode = {2'b10, 8'h2E};   // 5
            6'd17: scancode = {2'b10, 8'h2D};   // R
            6'd18: scancode = {2'b10, 8'h23};   // D
            6'd19: scancode = {2'b10, 8'h36};   // 6
            6'd20: scancode = {2'b10, 8'h21};   // C
            6'd21: scancode = {2'b10, 8'h2B};   // F
            6'd22: scancode = {2'b10, 8'h2C};   // T
            6'd23: scancode = {2'b10, 8'h22};   // X
            6'd24: scancode = {2'b10, 8'h3D};   // 7
            6'd25: scancode = {2'b10, 8'h1A};   // Y (deutsches ROM: Lage des US-Z)
            6'd26: scancode = {2'b10, 8'h34};   // G
            6'd27: scancode = {2'b10, 8'h3E};   // 8
            6'd28: scancode = {2'b10, 8'h32};   // B
            6'd29: scancode = {2'b10, 8'h33};   // H
            6'd30: scancode = {2'b10, 8'h3C};   // U
            6'd31: scancode = {2'b10, 8'h2A};   // V
            6'd32: scancode = {2'b10, 8'h46};   // 9
            6'd33: scancode = {2'b10, 8'h43};   // I
            6'd34: scancode = {2'b10, 8'h3B};   // J
            6'd35: scancode = {2'b10, 8'h45};   // 0
            6'd36: scancode = {2'b10, 8'h3A};   // M
            6'd37: scancode = {2'b10, 8'h42};   // K
            6'd38: scancode = {2'b10, 8'h44};   // O
            6'd39: scancode = {2'b10, 8'h31};   // N
            6'd40: scancode = {2'b10, 8'h5B};   // +
            6'd41: scancode = {2'b10, 8'h4D};   // P
            6'd42: scancode = {2'b10, 8'h4B};   // L
            6'd43: scancode = {2'b10, 8'h4A};   // -
            6'd44: scancode = {2'b10, 8'h49};   // .
            6'd45: scancode = {2'b10, 8'h4C};   // :
            6'd46: scancode = {2'b10, 8'h54};   // @
            6'd47: scancode = {2'b10, 8'h41};   // ,
            6'd48: scancode = {2'b10, 8'h5D};   // Pfund
            6'd49: scancode = {2'b10, 8'h7C};   // *          Ziffernblock *
            6'd50: scancode = {2'b10, 8'h52};   // ;
            6'd51: scancode = {2'b11, 8'h6C};   // CLR/HOME   -> Pos1
            6'd52: scancode = {2'b10, 8'h59};   // Umschalt rechts
            6'd53: scancode = {2'b10, 8'h55};   // =
            6'd54: scancode = {2'b10, 8'h0E};   // Pfeil hoch
            6'd55: scancode = {2'b11, 8'h4A};   // /          Ziffernblock /
            6'd56: scancode = {2'b10, 8'h16};   // 1
            6'd57: scancode = {2'b10, 8'h61};   // Pfeil links
            6'd58: scancode = {2'b10, 8'h14};   // CTRL       -> Strg
            6'd59: scancode = {2'b10, 8'h1E};   // 2
            6'd60: scancode = {2'b10, 8'h29};   // Leertaste
            6'd61: scancode = {2'b11, 8'h1F};   // C=         -> wie MEGA (Windows links): Umschalter fuer | { } ~ \ `
            6'd62: scancode = {2'b10, 8'h15};   // Q
            default: scancode = {2'b10, 8'h76}; // 63 RUN/STOP -> Esc
        endcase
    endfunction
    (* ASYNC_REG = "TRUE" *) reg [63:0] keys_s1 = 64'd0, keys_s2 = 64'd0;
    reg [63:0] keys_alt = 64'd0;
    reg [5:0]  kidx = 6'd0;
    reg        rest_offen = 1'b0;           // ein Ereignis ueber REST ist noch nicht weitergegeben
    wire [9:0] kcode = scancode(kidx);
    wire       kwechsel = keys_s2[kidx] != keys_alt[kidx];
    // F1 (4) -> F9 $01, F3 (5) -> F10 $09, F5 (6) -> F11 $78, F7 (3) -> F12 $07
    reg  [3:0] fmega = 4'd0;
    wire       fist = kidx == 6'd4 || kidx == 6'd5 || kidx == 6'd6 || kidx == 6'd3;
    wire [1:0] fi   = kidx == 6'd4 ? 2'd0 : kidx == 6'd5 ? 2'd1 : kidx == 6'd6 ? 2'd2 : 2'd3;
    wire [7:0] fcode = fi == 2'd0 ? 8'h01 : fi == 2'd1 ? 8'h09 : fi == 2'd2 ? 8'h78 : 8'h07;
    wire       fhoch = fist && (keys_s2[kidx] ? keys_alt[61] : fmega[fi]);   // dieses Ereignis als F9-F12
    always @(posedge clk) begin
        keys_s1 <= keys; keys_s2 <= keys_s1;
        kidx <= kidx + 6'd1;
        if (kwechsel) begin
            keys_alt[kidx] <= keys_s2[kidx];
            if (fist) fmega[fi] <= keys_s2[kidx] & keys_alt[61];
            ps2_key <= {~ps2_key[10], keys_s2[kidx], fhoch ? {1'b0, fcode} : kcode[8:0]};
        end else if (rest_offen) begin
            ps2_key <= {~ps2_key[10], rest_key};
        end
        if (rest_neu) rest_offen <= 1'b1;
        else if (!kwechsel && rest_offen) rest_offen <= 1'b0;
    end
endmodule
