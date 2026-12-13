`timescale 1ns / 1ps
// =============================================================================
// pdm_mic_rx.v
// 3rd-Order CIC Decimator + DC Blocker for Digilent Nexys A7 ADMP421 PDM Mic
//
// A fractional clock enable gives 44,100 samples/s on average from 100 MHz.
// M_CLK toggles every 17 or 18 clocks. All logic uses the 100 MHz clock.
//   - CIC order N = 3, differential delay M = 1 -> max gain = 63^3 = 250,047 (< 2^18).
//   - 24-bit signed two's-complement wraparound integrators & combs guarantee exact
//     CIC arithmetic without overflow distortion.
// =============================================================================
module pdm_mic_rx (
    input  wire               clk,         // 100 MHz
    input  wire               rst_n,       // Active-low synchronous reset
    input  wire               m_data,      // ADMP421 PDM data pin
    output reg                m_clk,       // ADMP421 PDM clock (2.7783 MHz)
    output wire               m_lrsel,     // 0 = left channel (data valid on rising M_CLK)
    output reg                sample_tick, // 1-cycle pulse at 44.1 kHz average
    output reg  signed [31:0] pcm_out      // Signed Q1.31 DC-blocked PCM
);

    // 2 * 63 * 44100 / 100000000 = 27783 / 500000.
    localparam [18:0] EDGE_STEP = 19'd27783;
    localparam [18:0] EDGE_THRESHOLD = 19'd500000 - EDGE_STEP;
    localparam [5:0] DECIM_R = 6'd63;

    assign m_lrsel = 1'b0;

    // 2-FF input synchronizer for asynchronous PDM microphone data
    (* ASYNC_REG = "TRUE" *) reg m_data_s1, m_data_s2;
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
    reg [18:0] edge_phase;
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
            edge_phase    <= 19'd0;
            dec_cnt       <= 6'd0;
            m_clk         <= 1'b1;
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

            if (edge_phase >= EDGE_THRESHOLD) begin
                edge_phase <= edge_phase - EDGE_THRESHOLD;
                m_clk <= ~m_clk;
                // LRSEL low selects rising-edge capture (Nexys A7 manual §14.2).
                if (!m_clk)
                    pdm_sample_en <= 1'b1;
            end else begin
                edge_phase <= edge_phase + EDGE_STEP;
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
