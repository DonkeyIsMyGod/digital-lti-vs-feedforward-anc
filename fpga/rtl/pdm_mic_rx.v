`timescale 1ns / 1ps
// =============================================================================
// pdm_mic_rx.v
// 3rd-Order CIC Decimator + DC Blocker for Digilent Nexys A7 ADMP421 PDM Mic
//
// Clocking (exact lock to Fs = 44,091.71 Hz from 100 MHz system clock):
//   - PDM clock M_CLK = 100 MHz / 36 = 2.7778 MHz (50% duty cycle, within ADMP421
//     1.0 - 3.3 MHz spec).
//   - Decimation ratio R = 63 -> Fs = 100 MHz / (36 * 63) = 44,091.71 Hz (-0.019%
//     from 44.1 kHz, zero sample-rate jitter, single clock domain).
//   - CIC order N = 3, differential delay M = 1 -> max gain = 63^3 = 250,047 (< 2^18).
//   - 24-bit signed two's-complement wraparound integrators & combs guarantee exact
//     CIC arithmetic without overflow distortion.
// =============================================================================
module pdm_mic_rx (
    input  wire               clk,         // 100 MHz
    input  wire               rst_n,       // Active-low synchronous reset
    input  wire               m_data,      // ADMP421 PDM data pin
    output reg                m_clk,       // ADMP421 PDM clock (2.778 MHz)
    output wire               m_lrsel,     // 0 = left channel (data valid on rising M_CLK)
    output reg                sample_tick, // 1-cycle pulse at 44,091.71 Hz
    output reg  signed [31:0] pcm_out      // Signed Q1.31 DC-blocked PCM
);

    localparam [5:0] HALF_DIV   = 6'd18; // 36 cycles per PDM bit
    localparam [5:0] DECIM_R    = 6'd63; // 63 PDM bits per PCM sample (36*63 = 2268)

    assign m_lrsel = 1'b0;

    // 2-FF input synchronizer for asynchronous PDM microphone data
    reg m_data_s1, m_data_s2;
    always @(posedge clk) begin
        if (!rst_n) begin
            m_data_s1 <= 1'b0;
            m_data_s2 <= 1'b0;
        end else begin
            m_data_s1 <= m_data;
            m_data_s2 <= m_data_s1;
        end
    end

    // PDM clock generator & decimation counter
    reg [5:0] clk_cnt;
    reg [5:0] dec_cnt;
    reg       pdm_sample_en;

    // 3rd-order CIC integrators (24-bit signed wraparound)
    reg signed [23:0] int1, int2, int3;
    // 3rd-order CIC comb delay registers
    reg signed [23:0] cmb1_d, cmb2_d, cmb3_d;

    // 1st-order leaky DC blocker (removes MEMS mic DC offset)
    reg signed [31:0] dc_est;

    wire signed [23:0] pdm_val = m_data_s2 ? 24'sd1 : -24'sd1;
    wire signed [23:0] c1_next = int3 - cmb1_d;
    wire signed [23:0] c2_next = c1_next - cmb2_d;
    wire signed [23:0] c3_next = c2_next - cmb3_d;

    // Scale CIC output (peak ~250,047 -> ~18 bits) up into signed Q1.31 with headroom
    wire signed [31:0] raw_q31 = {c3_next[19:0], 12'd0};
    wire signed [31:0] ac_q31  = raw_q31 - dc_est;

    always @(posedge clk) begin
        if (!rst_n) begin
            clk_cnt       <= 6'd0;
            dec_cnt       <= 6'd0;
            m_clk         <= 1'b0;
            pdm_sample_en <= 1'b0;
            sample_tick   <= 1'b0;
            int1          <= 24'sd0;
            int2          <= 24'sd0;
            int3          <= 24'sd0;
            cmb1_d        <= 24'sd0;
            cmb2_d        <= 24'sd0;
            cmb3_d        <= 24'sd0;
            dc_est        <= 32'sd0;
            pcm_out       <= 32'sd0;
        end else begin
            pdm_sample_en <= 1'b0;
            sample_tick   <= 1'b0;

            if (clk_cnt == HALF_DIV - 6'd1) begin
                clk_cnt <= 6'd0;
                m_clk   <= ~m_clk;
                // Sample PDM data on falling edge of M_CLK (180 ns after rising edge,
                // comfortably past ADMP421 t_DV <= 100 ns when m_lrsel = 0)
                if (m_clk)
                    pdm_sample_en <= 1'b1;
            end else begin
                clk_cnt <= clk_cnt + 6'd1;
            end

            if (pdm_sample_en) begin
                int1 <= int1 + pdm_val;
                int2 <= int2 + int1;
                int3 <= int3 + int2;

                if (dec_cnt == DECIM_R - 6'd1) begin
                    dec_cnt     <= 6'd0;
                    cmb1_d      <= int3;
                    cmb2_d      <= c1_next;
                    cmb3_d      <= c2_next;
                    pcm_out     <= ac_q31;
                    dc_est      <= dc_est + (ac_q31 >>> 10);
                    sample_tick <= 1'b1;
                end else begin
                    dec_cnt <= dec_cnt + 6'd1;
                end
            end
        end
    end

endmodule
