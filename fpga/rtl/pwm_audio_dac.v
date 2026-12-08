`timescale 1ns / 1ps
// =============================================================================
// pwm_audio_dac.v
// 1st-Order Delta-Sigma (Noise-Shaped) 1-Bit Audio DAC for Nexys A7 Mono Jack
//
// Operates directly at 100 MHz (2,268x oversampling at 44.1 kHz).
// Per Digilent Nexys A7 Reference Manual, AUD_PWM is driven open-drain
// (high-impedance 1'bz for logic 1, driven 1'b0 for logic 0) to feed the
// onboard Sallen-Key analog low-pass filter cleanly without Vcc rail noise.
// =============================================================================
module pwm_audio_dac (
    input  wire               clk,         // 100 MHz
    input  wire               rst_n,
    input  wire               mute,
    input  wire               sample_valid,
    input  wire signed [31:0] pcm_in,      // Signed Q1.31 audio sample
    output wire               aud_pwm,     // Open-drain 1-bit delta-sigma output
    output wire               aud_sd       // Audio amp shutdown (1 = enabled)
);

    reg [15:0] dac_sample;
    reg [16:0] sigma_acc;

    // Convert signed Q1.31 top 16 bits to unsigned offset-binary [0, 65535]
    wire [15:0] unsigned_pcm = {~pcm_in[31], pcm_in[30:16]};

    always @(posedge clk) begin
        if (!rst_n) begin
            dac_sample <= 16'h8000;
            sigma_acc  <= 17'd0;
        end else begin
            if (sample_valid)
                dac_sample <= mute ? 16'h8000 : unsigned_pcm;
            // 1st-order delta-sigma accumulator: carry bit sigma_acc[16] is 1-bit stream
            sigma_acc <= {1'b0, sigma_acc[15:0]} + {1'b0, dac_sample};
        end
    end

    assign aud_sd  = ~mute;
    assign aud_pwm = sigma_acc[16] ? 1'bz : 1'b0;

endmodule
