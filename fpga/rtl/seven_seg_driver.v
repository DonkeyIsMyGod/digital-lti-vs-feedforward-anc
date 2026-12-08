`timescale 1ns / 1ps
// =============================================================================
// seven_seg_driver.v
// 8-Digit Active-Low 7-Segment Display Driver for Digilent Nexys A7
//
// Displays active DSP mode on digits 7..4 and delay/frequency on digits 3..0:
//   sys_mode == 2'b00 : "bYP " (Noisy bypass)
//   sys_mode == 2'b01 : "HPF " (60 Hz HPF) or "ntC " (500 Hz Notch)
//   sys_mode == 2'b10 : "AnC " + "dXXX" (ANC delay d = 000..150)
//   sys_mode == 2'b11 : "CLn " (Clean speech/mic)
// =============================================================================
module seven_seg_driver (
    input  wire       clk,       // 100 MHz
    input  wire       rst_n,
    input  wire [1:0] sys_mode,
    input  wire       is_notch,
    input  wire [1:0] tone_sel,
    input  wire [7:0] delay_d,
    output reg  [7:0] an,        // Active-low digit enables
    output reg  [6:0] seg,       // Active-low {CG, CF, CE, CD, CC, CB, CA}
    output wire       dp         // Active-low decimal point (unused)
);

    // Custom 5-bit glyph codes
    localparam [4:0]
        G_0     = 5'd0,  G_1 = 5'd1,  G_2 = 5'd2,  G_3 = 5'd3,
        G_4     = 5'd4,  G_5 = 5'd5,  G_6 = 5'd6,  G_7 = 5'd7,
        G_8     = 5'd8,  G_9 = 5'd9,
        G_A     = 5'd10, G_B = 5'd11, G_C = 5'd12, G_D = 5'd13,
        G_F     = 5'd14, G_H = 5'd15, G_L = 5'd16, G_N = 5'd17,
        G_O     = 5'd18, G_P = 5'd19, G_T = 5'd20, G_Y = 5'd21,
        G_BLANK = 5'd31;

    assign dp = 1'b1; // Off (active low)

    // ~763 Hz per-digit refresh (100 MHz / 2^17)
    reg [19:0] refresh_cnt;
    always @(posedge clk) begin
        if (!rst_n)
            refresh_cnt <= 20'd0;
        else
            refresh_cnt <= refresh_cnt + 20'd1;
    end
    wire [2:0] digit_idx = refresh_cnt[19:17];

    // Binary-to-BCD conversion for delay_d (clamped 0..150)
    wire [7:0] d_clamped = (delay_d > 8'd150) ? 8'd150 : delay_d;
    reg  [3:0] bcd_h, bcd_t, bcd_o;
    reg  [7:0] rem;
    always @(*) begin
        if (d_clamped >= 8'd100) begin
            bcd_h = 4'd1;
            rem   = d_clamped - 8'd100;
        end else begin
            bcd_h = 4'd0;
            rem   = d_clamped;
        end
        if      (rem >= 8'd90) begin bcd_t = 4'd9; bcd_o = rem - 8'd90; end
        else if (rem >= 8'd80) begin bcd_t = 4'd8; bcd_o = rem - 8'd80; end
        else if (rem >= 8'd70) begin bcd_t = 4'd7; bcd_o = rem - 8'd70; end
        else if (rem >= 8'd60) begin bcd_t = 4'd6; bcd_o = rem - 8'd60; end
        else if (rem >= 8'd50) begin bcd_t = 4'd5; bcd_o = rem - 8'd50; end
        else if (rem >= 8'd40) begin bcd_t = 4'd4; bcd_o = rem - 8'd40; end
        else if (rem >= 8'd30) begin bcd_t = 4'd3; bcd_o = rem - 8'd30; end
        else if (rem >= 8'd20) begin bcd_t = 4'd2; bcd_o = rem - 8'd20; end
        else if (rem >= 8'd10) begin bcd_t = 4'd1; bcd_o = rem - 8'd10; end
        else                   begin bcd_t = 4'd0; bcd_o = rem[3:0];    end
    end

    // Assemble the 8 glyphs
    reg [4:0] d7, d6, d5, d4, d3, d2, d1, d0;
    always @(*) begin
        case (sys_mode)
            2'b00: begin d7 = G_B; d6 = G_Y; d5 = G_P; d4 = G_BLANK; end
            2'b01: begin
                if (is_notch) begin d7 = G_N; d6 = G_T; d5 = G_C; d4 = G_BLANK; end
                else          begin d7 = G_H; d6 = G_P; d5 = G_F; d4 = G_BLANK; end
            end
            2'b10: begin d7 = G_A; d6 = G_N; d5 = G_C; d4 = G_BLANK; end
            default: begin d7 = G_C; d6 = G_L; d5 = G_N; d4 = G_BLANK; end
        endcase

        if (sys_mode == 2'b10) begin
            d3 = G_D;
            d2 = {1'b0, bcd_h};
            d1 = {1'b0, bcd_t};
            d0 = {1'b0, bcd_o};
        end else begin
            case (tone_sel)
                2'b00:   begin d3 = G_BLANK; d2 = G_BLANK; d1 = G_6; d0 = G_0; end //  60 Hz
                2'b01:   begin d3 = G_BLANK; d2 = G_5;     d1 = G_0; d0 = G_0; end // 500 Hz
                2'b10:   begin d3 = G_BLANK; d2 = G_5;     d1 = G_2; d0 = G_0; end // 520 Hz
                default: begin d3 = G_2;     d2 = G_T;     d1 = G_O; d0 = G_N; end // 2ton
            endcase
        end
    end

    reg [4:0] cur_glyph;
    always @(*) begin
        an = 8'hFF;
        an[digit_idx] = 1'b0;
        case (digit_idx)
            3'd0: cur_glyph = d0;
            3'd1: cur_glyph = d1;
            3'd2: cur_glyph = d2;
            3'd3: cur_glyph = d3;
            3'd4: cur_glyph = d4;
            3'd5: cur_glyph = d5;
            3'd6: cur_glyph = d6;
            default: cur_glyph = d7;
        endcase
    end

    // Active-low 7-segment encoder: {CG, CF, CE, CD, CC, CB, CA}
    always @(*) begin
        case (cur_glyph)
            G_0:     seg = 7'b1000000;
            G_1:     seg = 7'b1111001;
            G_2:     seg = 7'b0100100;
            G_3:     seg = 7'b0110000;
            G_4:     seg = 7'b0011001;
            G_5:     seg = 7'b0010010;
            G_6:     seg = 7'b0000010;
            G_7:     seg = 7'b1111000;
            G_8:     seg = 7'b0000000;
            G_9:     seg = 7'b0010000;
            G_A:     seg = 7'b0001000;
            G_B:     seg = 7'b0000011;
            G_C:     seg = 7'b1000110;
            G_D:     seg = 7'b0100001;
            G_F:     seg = 7'b0001110;
            G_H:     seg = 7'b0001001;
            G_L:     seg = 7'b1000111;
            G_N:     seg = 7'b0101011;
            G_O:     seg = 7'b0100011;
            G_P:     seg = 7'b0001100;
            G_T:     seg = 7'b0000111;
            G_Y:     seg = 7'b0010001;
            default: seg = 7'b1111111;
        endcase
    end

endmodule
