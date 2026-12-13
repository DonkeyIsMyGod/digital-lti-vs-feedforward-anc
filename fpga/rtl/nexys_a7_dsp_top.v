`timescale 1ns / 1ps
// =============================================================================
// nexys_a7_dsp_top.v
// Top-Level Real-Time Audio DSP System for Digilent Nexys A7 (Artix-7 100T/50T)
//
// Compares System 1 (Causal Digital LTI High-Pass / Notch Filters) vs.
// System 2 (Feedforward ANC FIR Delay-Line Comb) in real time at Fs = 44.1 kHz.
//
// Board Controls:
//   SW[1:0]  : Output mode
//                00 = Noisy bypass (mic + injected tone)
//                01 = System 1: Causal LTI filter (HPF for 60 Hz, Notch for 500/520/2-tone)
//                10 = System 2: Feedforward ANC (subtracts g * n[k - d])
//                11 = Clean mic only (no injected noise)
//   SW[3:2]  : Injected tonal interference
//                00 =  60 Hz hum
//                01 = 500 Hz tone
//                10 = 520 Hz drifted tone (+20 Hz off fixed 500 Hz notch)
//                11 = 500 Hz + 1000 Hz two-tone sum
//   SW[5:4]  : Notch Q factor (when in 500 Hz notch mode)
//                00 = Q=10 (50 Hz BW, default)
//                01 = Q=4  (125 Hz BW, wider speech loss)
//                10 = Q=20 (25 Hz BW, longer ringing)
//   SW[7:6]  : ANC reference gain error eps
//                00 =  0% (g = 1.00)
//                01 = +15% (g = 1.15)
//                10 = -15% (g = 0.85)
//                11 = +30% (g = 1.30)
//   SW[15:8] : ANC delay d (0..150 samples) when BTNC..BTND preset is not latched
//   BTNC/BTNL/BTNR/BTND : Quick ANC delay presets (d = 0, 15, 44, 88 samples)
//   BTNU     : Return delay control to SW[15:8]
//   LED[11:0]: Live output audio VU peak meter
//   LED[15:12]: Active system indicator (15=Clip, 14=ANC, 13=LTI, 12=Tone active)
// =============================================================================
module nexys_a7_dsp_top (
    input  wire        CLK100MHZ,
    input  wire        CPU_RESETN,
    input  wire [15:0] SW,
    input  wire        BTNC,
    input  wire        BTNU,
    input  wire        BTNL,
    input  wire        BTNR,
    input  wire        BTND,
    output wire [15:0] LED,
    output wire [7:0]  AN,
    output wire        CA,
    output wire        CB,
    output wire        CC,
    output wire        CD,
    output wire        CE,
    output wire        CF,
    output wire        CG,
    output wire        DP,
    output wire        M_CLK,
    input  wire        M_DATA,
    output wire        M_LRSEL,
    output wire        AUD_PWM,
    output wire        AUD_SD
);

    // -------------------------------------------------------------------------
    // Reset & switch/button 2-FF input synchronizers
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] rst_sync = 2'b00;
    (* ASYNC_REG = "TRUE" *) reg [15:0] sw_s1, sw_s2;
    (* ASYNC_REG = "TRUE" *) reg [4:0] btn_s1, btn_s2;

    always @(posedge CLK100MHZ) begin
        rst_sync <= {rst_sync[0], CPU_RESETN};
        sw_s1    <= SW;
        sw_s2    <= sw_s1;
        btn_s1   <= {BTNU, BTND, BTNR, BTNL, BTNC};
        btn_s2   <= btn_s1;
    end

    wire rst_n = rst_sync[1];

    wire [1:0] sys_mode    = sw_s2[1:0];
    wire [1:0] tone_sel    = sw_s2[3:2];
    wire [1:0] notch_q_sel = sw_s2[5:4];
    wire [1:0] gain_sel    = sw_s2[7:6];
    wire [7:0] sw_delay    = sw_s2[15:8];
    wire       mode_notch  = (tone_sel != 2'b00); // HPF for 60 Hz, Notch for 500/520/2-tone

    // Quick ANC delay preset latch (d = 0, 15, 44, 88) or direct SW[15:8]
    reg       use_preset_d;
    reg [7:0] preset_d;
    always @(posedge CLK100MHZ) begin
        if (!rst_n) begin
            use_preset_d <= 1'b0;
            preset_d     <= 8'd0;
        end else begin
            if (btn_s2[0]) begin      // BTNC -> d = 0 (aligned)
                use_preset_d <= 1'b1;
                preset_d     <= 8'd0;
            end else if (btn_s2[1]) begin // BTNL -> d = 15 (first >1x at 500 Hz)
                use_preset_d <= 1'b1;
                preset_d     <= 8'd15;
            end else if (btn_s2[2]) begin // BTNR -> d = 44 (1 ms, 2x peak boost)
                use_preset_d <= 1'b1;
                preset_d     <= 8'd44;
            end else if (btn_s2[3]) begin // BTND -> d = 88 (near 360 deg wrap)
                use_preset_d <= 1'b1;
                preset_d     <= 8'd88;
            end else if (btn_s2[4]) begin // BTNU -> return to SW[15:8]
                use_preset_d <= 1'b0;
            end
        end
    end

    wire [7:0] active_delay = use_preset_d ? preset_d :
                              (sw_delay > 8'd150 ? 8'd150 : sw_delay);

    // -------------------------------------------------------------------------
    // 1. Onboard PDM Microphone -> 44.1 kHz signed Q1.31 PCM + sample_tick
    // -------------------------------------------------------------------------
    wire               sample_tick;
    wire signed [31:0] mic_pcm;

    pdm_mic_rx u_pdm_mic (
        .clk         (CLK100MHZ),
        .rst_n       (rst_n),
        .m_data      (M_DATA),
        .m_clk       (M_CLK),
        .m_lrsel     (M_LRSEL),
        .sample_tick (sample_tick),
        .pcm_out     (mic_pcm)
    );

    // -------------------------------------------------------------------------
    // 2. Tonal Interference Generator (60 / 500 / 520 / 500+1000 Hz) + Mixer
    // -------------------------------------------------------------------------
    wire signed [31:0] noise_tone;

    tone_nco u_nco (
        .clk         (CLK100MHZ),
        .rst_n       (rst_n),
        .sample_tick (sample_tick),
        .tone_sel    (tone_sel),
        .tone_out    (noise_tone)
    );

    // Saturating addition x[k] = s[k] + n[k]
    wire signed [32:0] mix_sum = $signed({mic_pcm[31], mic_pcm}) + $signed({noise_tone[31], noise_tone});
    reg  signed [31:0] noisy_mix;
    always @(*) begin
        if (mix_sum > 33'sd2147483647)
            noisy_mix = 32'sh7FFFFFFF;
        else if (mix_sum < -33'sd2147483648)
            noisy_mix = 32'sh80000000;
        else
            noisy_mix = mix_sum[31:0];
    end

    // -------------------------------------------------------------------------
    // 3. System 1: Causal LTI Filter Bank (HPF 4th-order / 500 Hz Notch)
    // -------------------------------------------------------------------------
    wire               lti_valid;
    wire signed [31:0] lti_out;

    lti_filter_bank u_lti (
        .clk         (CLK100MHZ),
        .rst_n       (rst_n),
        .mode_notch  (mode_notch),
        .notch_q_sel (notch_q_sel),
        .in_valid    (sample_tick),
        .x_in        (noisy_mix),
        .out_valid   (lti_valid),
        .y_out       (lti_out)
    );

    // -------------------------------------------------------------------------
    // 4. System 2: Feedforward ANC Comb (256-sample circular delay line)
    // -------------------------------------------------------------------------
    wire               anc_valid;
    wire signed [31:0] anc_out;

    anc_comb_fir u_anc (
        .clk       (CLK100MHZ),
        .rst_n     (rst_n),
        .clr       (1'b0),
        .delay_d   (active_delay),
        .gain_sel  (gain_sel),
        .in_valid  (sample_tick),
        .x_in      (noisy_mix),
        .ref_in    (noise_tone),
        .out_valid (anc_valid),
        .y_out     (anc_out)
    );

    // -------------------------------------------------------------------------
    // 5. Output Mux & 100 MHz Delta-Sigma Audio DAC
    // -------------------------------------------------------------------------
    reg               dac_valid;
    reg signed [31:0] dac_pcm;

    always @(posedge CLK100MHZ) begin
        if (!rst_n) begin
            dac_valid <= 1'b0;
            dac_pcm   <= 32'sd0;
        end else begin
            dac_valid <= 1'b0;
            case (sys_mode)
                2'b00: if (sample_tick) begin dac_valid <= 1'b1; dac_pcm <= noisy_mix; end
                2'b01: if (lti_valid)   begin dac_valid <= 1'b1; dac_pcm <= lti_out;   end
                2'b10: if (anc_valid)   begin dac_valid <= 1'b1; dac_pcm <= anc_out;   end
                2'b11: if (sample_tick) begin dac_valid <= 1'b1; dac_pcm <= mic_pcm;   end
            endcase
        end
    end

    pwm_audio_dac u_dac (
        .clk          (CLK100MHZ),
        .rst_n        (rst_n),
        .mute         (~rst_n),
        .sample_valid (dac_valid),
        .pcm_in       (dac_pcm),
        .aud_pwm      (AUD_PWM),
        .aud_sd       (AUD_SD)
    );

    // -------------------------------------------------------------------------
    // 6. Live Peak VU Meter LEDs + 8-Digit 7-Segment Display
    // -------------------------------------------------------------------------
    wire [31:0] abs_pcm = dac_pcm[31] ? -dac_pcm : dac_pcm;
    reg  [31:0] peak_hold;
    reg  [11:0] vu_bars;
    // Stretch a near-full-scale sample to a visible quarter-second indication.
    reg [13:0] clip_hold;

    always @(posedge CLK100MHZ) begin
        if (!rst_n) begin
            peak_hold <= 32'd0;
            clip_hold <= 14'd0;
        end else if (dac_valid) begin
            if (abs_pcm > peak_hold)
                peak_hold <= abs_pcm;
            else
                peak_hold <= peak_hold - (peak_hold >> 8); // Smooth VU decay
            if (abs_pcm >= 32'h7C000000)
                clip_hold <= 14'd11025;
            else if (clip_hold != 0)
                clip_hold <= clip_hold - 14'd1;
        end
    end

    // Logarithmic-like bar thresholds on upper 12 bits of peak_hold
    always @(*) begin
        vu_bars[0]  = (peak_hold > 31'h00200000);
        vu_bars[1]  = (peak_hold > 31'h00400000);
        vu_bars[2]  = (peak_hold > 31'h00800000);
        vu_bars[3]  = (peak_hold > 31'h01000000);
        vu_bars[4]  = (peak_hold > 31'h02000000);
        vu_bars[5]  = (peak_hold > 31'h04000000);
        vu_bars[6]  = (peak_hold > 31'h08000000);
        vu_bars[7]  = (peak_hold > 31'h10000000);
        vu_bars[8]  = (peak_hold > 31'h20000000);
        vu_bars[9]  = (peak_hold > 31'h38000000);
        vu_bars[10] = (peak_hold > 31'h58000000);
        vu_bars[11] = (peak_hold > 31'h70000000);
    end

    assign LED[11:0] = vu_bars;
    assign LED[12]   = (sys_mode != 2'b11); // Injected tone active
    assign LED[13]   = (sys_mode == 2'b01); // System 1 (LTI) active
    assign LED[14]   = (sys_mode == 2'b10); // System 2 (ANC) active
    assign LED[15]   = (clip_hold != 0);           // Saturation/clip indicator

    wire [6:0] seg_bus;
    seven_seg_driver u_7seg (
        .clk      (CLK100MHZ),
        .rst_n    (rst_n),
        .sys_mode (sys_mode),
        .is_notch (mode_notch),
        .tone_sel (tone_sel),
        .delay_d  (active_delay),
        .an       (AN),
        .seg      (seg_bus),
        .dp       (DP)
    );
    assign {CG, CF, CE, CD, CC, CB, CA} = seg_bus;

endmodule
