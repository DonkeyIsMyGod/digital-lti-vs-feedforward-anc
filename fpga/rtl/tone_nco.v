`timescale 1ns / 1ps
// =============================================================================
// tone_nco.v
// Quarter-Wave LUT Direct Digital Synthesis (DDS) Tone Generator (Fs = 44.1 kHz)
//
// Generates pure sinusoidal tonal interference for live Nexys A7 demonstration:
//   tone_sel == 2'b00 :  60 Hz hum
//   tone_sel == 2'b01 : 500 Hz in-band tone
//   tone_sel == 2'b10 : 520 Hz drifted tone (+20 Hz off-notch)
//   tone_sel == 2'b11 : 500 Hz + 1000 Hz equal-amplitude two-tone sum
//
// Output is signed 32-bit Q1.31 scaled to ~0.125 full-scale (-18 dBFS) so it
// mixes cleanly with live microphone speech without clipping.
// =============================================================================
module tone_nco (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               sample_tick,
    input  wire [1:0]         tone_sel,
    output reg  signed [31:0] tone_out
);

    // Phase step = round(f * 2^32 / 44100).
    localparam [31:0] INC_60HZ = 32'd5843493;
    localparam [31:0] INC_500HZ = 32'd48695774;
    localparam [31:0] INC_520HZ = 32'd50643605;
    localparam [31:0] INC_1000HZ = 32'd97391549;

    reg [31:0] phase1;
    reg [31:0] phase2;

    reg [31:0] inc1;
    always @(*) begin
        case (tone_sel)
            2'b00:   inc1 = INC_60HZ;
            2'b01:   inc1 = INC_500HZ;
            2'b10:   inc1 = INC_520HZ;
            default: inc1 = INC_500HZ; // 500 + 1000 Hz uses phase1 + phase2
        endcase
    end

    // Include both endpoints so mirrored quadrants meet at the exact peak.
    function signed [15:0] quarter_sin;
        input [6:0] idx;
        begin
            case (idx)
                7'd0: quarter_sin = 16'sd0;
                7'd1: quarter_sin = 16'sd804;
                7'd2: quarter_sin = 16'sd1608;
                7'd3: quarter_sin = 16'sd2410;
                7'd4: quarter_sin = 16'sd3212;
                7'd5: quarter_sin = 16'sd4011;
                7'd6: quarter_sin = 16'sd4808;
                7'd7: quarter_sin = 16'sd5602;
                7'd8: quarter_sin = 16'sd6393;
                7'd9: quarter_sin = 16'sd7179;
                7'd10: quarter_sin = 16'sd7962;
                7'd11: quarter_sin = 16'sd8739;
                7'd12: quarter_sin = 16'sd9512;
                7'd13: quarter_sin = 16'sd10278;
                7'd14: quarter_sin = 16'sd11039;
                7'd15: quarter_sin = 16'sd11793;
                7'd16: quarter_sin = 16'sd12539;
                7'd17: quarter_sin = 16'sd13279;
                7'd18: quarter_sin = 16'sd14010;
                7'd19: quarter_sin = 16'sd14732;
                7'd20: quarter_sin = 16'sd15446;
                7'd21: quarter_sin = 16'sd16151;
                7'd22: quarter_sin = 16'sd16846;
                7'd23: quarter_sin = 16'sd17530;
                7'd24: quarter_sin = 16'sd18204;
                7'd25: quarter_sin = 16'sd18868;
                7'd26: quarter_sin = 16'sd19519;
                7'd27: quarter_sin = 16'sd20159;
                7'd28: quarter_sin = 16'sd20787;
                7'd29: quarter_sin = 16'sd21403;
                7'd30: quarter_sin = 16'sd22005;
                7'd31: quarter_sin = 16'sd22594;
                7'd32: quarter_sin = 16'sd23170;
                7'd33: quarter_sin = 16'sd23731;
                7'd34: quarter_sin = 16'sd24279;
                7'd35: quarter_sin = 16'sd24811;
                7'd36: quarter_sin = 16'sd25329;
                7'd37: quarter_sin = 16'sd25832;
                7'd38: quarter_sin = 16'sd26319;
                7'd39: quarter_sin = 16'sd26790;
                7'd40: quarter_sin = 16'sd27245;
                7'd41: quarter_sin = 16'sd27683;
                7'd42: quarter_sin = 16'sd28105;
                7'd43: quarter_sin = 16'sd28510;
                7'd44: quarter_sin = 16'sd28898;
                7'd45: quarter_sin = 16'sd29268;
                7'd46: quarter_sin = 16'sd29621;
                7'd47: quarter_sin = 16'sd29956;
                7'd48: quarter_sin = 16'sd30273;
                7'd49: quarter_sin = 16'sd30571;
                7'd50: quarter_sin = 16'sd30852;
                7'd51: quarter_sin = 16'sd31113;
                7'd52: quarter_sin = 16'sd31356;
                7'd53: quarter_sin = 16'sd31580;
                7'd54: quarter_sin = 16'sd31785;
                7'd55: quarter_sin = 16'sd31971;
                7'd56: quarter_sin = 16'sd32137;
                7'd57: quarter_sin = 16'sd32285;
                7'd58: quarter_sin = 16'sd32412;
                7'd59: quarter_sin = 16'sd32521;
                7'd60: quarter_sin = 16'sd32609;
                7'd61: quarter_sin = 16'sd32678;
                7'd62: quarter_sin = 16'sd32728;
                7'd63: quarter_sin = 16'sd32757;
                7'd64: quarter_sin = 16'sd32767;
                default: quarter_sin = 16'sd0;
            endcase
        end
    endfunction

    // Interpolate the 64 intervals with the next eight phase bits. The
    // quarter-wave slope is at most 805, so the product fits in 18 bits.
    function signed [15:0] lut_sin;
        input [15:0] ph;
        reg [6:0] idx;
        reg [15:0] lower, upper, magnitude;
        reg [17:0] correction;
        begin
            idx = {1'b0, ph[14] ? ~ph[13:8] : ph[13:8]};
            lower = quarter_sin(idx);
            upper = quarter_sin(idx + 7'd1);
            correction = (upper - lower) * ph[7:0] + 18'd128;
            if (ph[14])
                magnitude = upper - correction[17:8];
            else
                magnitude = lower + correction[17:8];
            lut_sin = ph[15] ? -magnitude : magnitude;
        end
    endfunction

    wire signed [15:0] s1 = lut_sin(phase1[31:16]);
    wire signed [15:0] s2 = lut_sin(phase2[31:16]);
    wire signed [16:0] s1_ext = $signed({s1[15], s1});
    wire signed [16:0] s2_ext = $signed({s2[15], s2});
    wire signed [16:0] s_mix  = (tone_sel == 2'b11) ? (s1_ext + s2_ext) : (s1_ext <<< 1);

    always @(posedge clk) begin
        if (!rst_n) begin
            phase1   <= 32'd0;
            phase2   <= 32'd0;
            tone_out <= 32'sd0;
        end else if (sample_tick) begin
            phase1   <= phase1 + inc1;
            phase2   <= phase2 + INC_1000HZ;
            // Scale signed 17-bit sum (max +/-65534) down to ~0.125 full-scale Q1.31
            tone_out <= {{3{s_mix[16]}}, s_mix, 12'd0};
        end
    end

endmodule
