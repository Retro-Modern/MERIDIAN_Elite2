// Zwei Kunden an einem DDR2-Port des Hosts (c_*): das Chip-RAM (mer_chipram, Kunde 0) und ZUSATZ samt
// Postfach (mer_zusatz, Kunde 1). Der Vertrag von TRX64U gibt einem Kern nur EINEN Port zum Lesen (e_* kann
// nur schreiben und gehoert dem Bild).
//
// Ein Auftrag steht bei c_en an, bis c_rdy ihn nimmt; erst danach wird neu gewaehlt. Wollen beide, kommt
// der dran, der zuletzt nicht dran war - sonst koennte PINSELs Vorausholen ZUSATZ beliebig lange aussperren.
// Die Antworten kommen in der Reihenfolge der Lesezugriffe zurueck (der Host haelt die Reihenfolge); eine
// kleine Liste merkt sich, wem jede gehoert.
`timescale 1ns / 1ps
module mer_ddrwahl (
    input  wire         ui_clk,
    input  wire         ui_rst,
    // Kunde 0
    input  wire [26:0]  a0_addr,
    input  wire [2:0]   a0_cmd,
    input  wire         a0_en,
    output wire         a0_rdy,
    input  wire [127:0] a0_wdf_data,
    input  wire [15:0]  a0_wdf_mask,
    input  wire         a0_wdf_wren,
    output wire         a0_rd_valid,
    // Kunde 1
    input  wire [26:0]  a1_addr,
    input  wire [2:0]   a1_cmd,
    input  wire         a1_en,
    output wire         a1_rdy,
    input  wire [127:0] a1_wdf_data,
    input  wire [15:0]  a1_wdf_mask,
    input  wire         a1_wdf_wren,
    output wire         a1_rd_valid,
    // Host
    output wire [26:0]  c_addr,
    output wire [2:0]   c_cmd,
    output wire         c_en,
    input  wire         c_rdy,
    output wire [127:0] c_wdf_data,
    output wire [15:0]  c_wdf_mask,
    output wire         c_wdf_wren,
    input  wire         c_rd_valid
);
    reg  belegt = 1'b0, wer = 1'b0, zuletzt = 1'b1;
    wire en_w = wer ? a1_en : a0_en;
    assign c_en       = belegt && en_w;
    assign c_addr     = wer ? a1_addr : a0_addr;
    assign c_cmd      = wer ? a1_cmd : a0_cmd;
    assign c_wdf_data = wer ? a1_wdf_data : a0_wdf_data;
    assign c_wdf_mask = wer ? a1_wdf_mask : a0_wdf_mask;
    assign c_wdf_wren = belegt && (wer ? a1_wdf_wren : a0_wdf_wren);
    wire genommen = c_en && c_rdy;
    assign a0_rdy = belegt && !wer && c_rdy;
    assign a1_rdy = belegt &&  wer && c_rdy;

    // wem gehoert die naechste Antwort (bis zu 16 Lesezugriffe unterwegs; mer_chipram hat hoechstens 4,
    // mer_zusatz 1)
    (* ram_style = "distributed" *) reg lq [0:15];
    reg  [3:0] lq_w = 4'd0, lq_r = 4'd0;
    wire       antw_wer = lq[lq_r];
    assign a0_rd_valid = c_rd_valid && !antw_wer;
    assign a1_rd_valid = c_rd_valid &&  antw_wer;

    always @(posedge ui_clk) begin
        if (ui_rst) begin
            belegt <= 1'b0; lq_w <= 4'd0; lq_r <= 4'd0;
        end else begin
            if (!belegt) begin
                if (a0_en && (!a1_en || zuletzt)) begin belegt <= 1'b1; wer <= 1'b0; zuletzt <= 1'b0; end
                else if (a1_en)                   begin belegt <= 1'b1; wer <= 1'b1; zuletzt <= 1'b1; end
            end else if (genommen) belegt <= 1'b0;
            if (genommen && c_cmd == 3'b001) begin lq[lq_w] <= wer; lq_w <= lq_w + 4'd1; end
            if (c_rd_valid) lq_r <= lq_r + 4'd1;
        end
    end
endmodule
