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
// Output is signed 32-bit Q1.31 scaled to ~0.25 full-scale (-12 dBFS) so it
// mixes cleanly with live microphone speech without clipping.
// =============================================================================
module tone_nco (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               sample_tick,
    input  wire [1:0]         tone_sel,
    output reg  signed [31:0] tone_out
);

    // 32-bit phase increments at Fs = 44,091.71 Hz (100 MHz / 2268):
    //   inc = round(f * 2^32 / 44091.71)
    localparam [31:0] INC_60HZ   = 32'd5844577;   //  60.00 Hz
    localparam [31:0] INC_500HZ  = 32'd48704809;  // 500.00 Hz
    localparam [31:0] INC_520HZ  = 32'd50653002;  // 520.00 Hz
    localparam [31:0] INC_1000HZ = 32'd97409618;  // 1000.00 Hz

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

    // 64-entry quarter-wave sine LUT (256-entry full cycle, signed 16-bit Q1.15)
    function signed [15:0] quarter_sin;
        input [5:0] idx;
        begin
            case (idx)
                6'd0:  quarter_sin = 16'sd0;     6'd1:  quarter_sin = 16'sd804;
                6'd2:  quarter_sin = 16'sd1608;  6'd3:  quarter_sin = 16'sd2410;
                6'd4:  quarter_sin = 16'sd3212;  6'd5:  quarter_sin = 16'sd4011;
                6'd6:  quarter_sin = 16'sd4808;  6'd7:  quarter_sin = 16'sd5602;
                6'd8:  quarter_sin = 16'sd6393;  6'd9:  quarter_sin = 16'sd7179;
                6'd10: quarter_sin = 16'sd7962;  6'd11: quarter_sin = 16'sd8739;
                6'd12: quarter_sin = 16'sd9512;  6'd13: quarter_sin = 16'sd10278;
                6'd14: quarter_sin = 16'sd11039; 6'd15: quarter_sin = 16'sd11793;
                6'd16: quarter_sin = 16'sd12539; 6'd17: quarter_sin = 16'sd13279;
                6'd18: quarter_sin = 16'sd14010; 6'd19: quarter_sin = 16'sd14732;
                6'd20: quarter_sin = 16'sd15446; 6'd21: quarter_sin = 16'sd16151;
                6'd22: quarter_sin = 16'sd16846; 6'd23: quarter_sin = 16'sd17530;
                6'd24: quarter_sin = 16'sd18204; 6'd25: quarter_sin = 16'sd18868;
                6'd26: quarter_sin = 16'sd19519; 6'd27: quarter_sin = 16'sd20159;
                6'd28: quarter_sin = 16'sd20787; 6'd29: quarter_sin = 16'sd21403;
                6'd30: quarter_sin = 16'sd22005; 6'd31: quarter_sin = 16'sd22594;
                6'd32: quarter_sin = 16'sd23170; 6'd33: quarter_sin = 16'sd23731;
                6'd34: quarter_sin = 16'sd24279; 6'd35: quarter_sin = 16'sd24811;
                6'd36: quarter_sin = 16'sd25329; 6'd37: quarter_sin = 16'sd25832;
                6'd38: quarter_sin = 16'sd26319; 6'd39: quarter_sin = 16'sd26790;
                6'd40: quarter_sin = 16'sd27245; 6'd41: quarter_sin = 16'sd27683;
                6'd42: quarter_sin = 16'sd28105; 6'd43: quarter_sin = 16'sd28510;
                6'd44: quarter_sin = 16'sd28898; 6'd45: quarter_sin = 16'sd29268;
                6'd46: quarter_sin = 16'sd29621; 6'd47: quarter_sin = 16'sd29956;
                6'd48: quarter_sin = 16'sd30273; 6'd49: quarter_sin = 16'sd30571;
                6'd50: quarter_sin = 16'sd30852; 6'd51: quarter_sin = 16'sd31113;
                6'd52: quarter_sin = 16'sd31356; 6'd53: quarter_sin = 16'sd31580;
                6'd54: quarter_sin = 16'sd31785; 6'd55: quarter_sin = 16'sd31971;
                6'd56: quarter_sin = 16'sd32137; 6'd57: quarter_sin = 16'sd32285;
                6'd58: quarter_sin = 16'sd32412; 6'd59: quarter_sin = 16'sd32521;
                6'd60: quarter_sin = 16'sd32609; 6'd61: quarter_sin = 16'sd32678;
                6'd62: quarter_sin = 16'sd32728; 6'd63: quarter_sin = 16'sd32757;
            endcase
        end
    endfunction

    function signed [15:0] lut_sin;
        input [7:0] ph;
        reg [1:0] quad;
        reg [5:0] addr;
        reg signed [15:0] mag;
        begin
            quad = ph[7:6];
            addr = quad[0] ? (6'd63 - ph[5:0]) : ph[5:0];
            mag  = quarter_sin(addr);
            lut_sin = quad[1] ? -mag : mag;
        end
    endfunction

    wire signed [15:0] s1 = lut_sin(phase1[31:24]);
    wire signed [15:0] s2 = lut_sin(phase2[31:24]);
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
            // Scale signed 17-bit sum (max +/-65534) down to ~0.25 full-scale Q1.31
            tone_out <= {{3{s_mix[16]}}, s_mix, 12'd0};
        end
    end

endmodule
