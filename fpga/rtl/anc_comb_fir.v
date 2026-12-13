`timescale 1ns / 1ps
// =============================================================================
// anc_comb_fir.v
// System 2: Feedforward Active Noise Cancellation (FIR Delay-Line Comb)
//
// Difference equation:
//   y_ANC[k] = sat32( x[k] - round( g * n[k - d] ) )
//   Noise-path transfer function: H_e(z) = 1 - g * z^(-d), always BIBO-stable.
//
// Features:
//   - 256 x 32-bit circular delay buffer (supports runtime d = 0..150 samples)
//   - Runtime programmable reference gain g = 1 + eps in signed Q2.14:
//       gain_sel == 2'b00 : g = 1.00 (eps =  0%) -> 16'sd16384
//       gain_sel == 2'b01 : g = 1.15 (eps = +15%) -> 16'sd18842
//       gain_sel == 2'b10 : g = 0.85 (eps = -15%) -> 16'sd13926
//       gain_sel == 2'b11 : g = 1.30 (eps = +30%) -> 16'sd21299
//   - Latency: 2 clock cycles from in_valid to out_valid.
// =============================================================================
module anc_comb_fir (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               clr,
    input  wire [7:0]         delay_d,
    input  wire [1:0]         gain_sel,
    input  wire               in_valid,
    input  wire signed [31:0] x_in,
    input  wire signed [31:0] ref_in,
    output reg                out_valid,
    output reg  signed [31:0] y_out
);

    localparam signed [47:0] Q14_BIAS = 48'sd8192; // 1 << 13
    localparam signed [34:0] Q31_MAX  = 35'sd2147483647;
    localparam signed [34:0] Q31_MIN  = -35'sd2147483648;

    // 256 x 32-bit circular RAM (inferred as distributed/block RAM on Artix-7)
    reg signed [31:0] delay_ram [0:255];
    reg [7:0] wr_ptr;

    // Only accept taps written since the most recent reset or clear.
    reg [7:0] history_count;

    // Clamp delay to 0..150 matching the analytical & software sweep
    wire [7:0] d_clamped = (delay_d > 8'd150) ? 8'd150 : delay_d;
    wire [7:0] rd_ptr    = wr_ptr - d_clamped;

    // Decode gain_sel into Q2.14 signed multiplier
    reg signed [15:0] gain_q14;
    always @(*) begin
        case (gain_sel)
            2'b01:   gain_q14 = 16'sd18842; // 1.15 * 2^14
            2'b10:   gain_q14 = 16'sd13926; // 0.85 * 2^14
            2'b11:   gain_q14 = 16'sd21299; // 1.30 * 2^14
            default: gain_q14 = 16'sd16384; // 1.00 * 2^14
        endcase
    end

    // Stage 1 registers (RAM read + input pipeline)
    reg               s1_valid;
    reg signed [31:0] s1_x;
    reg signed [31:0] s1_ref_d;
    reg signed [15:0] s1_gain;

    // Stage 2 arithmetic: signed 32x16 -> 48-bit Q3.45 -> >>> 14 -> Q3.31 -> saturate
    wire signed [47:0] prod_q45    = s1_ref_d * s1_gain;
    wire signed [47:0] prod_biased = prod_q45 + Q14_BIAS;
    wire signed [33:0] scaled_ref  = $signed(prod_biased[47:14]);
    wire signed [34:0] diff_ext    = $signed({{3{s1_x[31]}}, s1_x}) - $signed({scaled_ref[33], scaled_ref});

    reg signed [31:0] y_sat;
    always @(*) begin
        if (diff_ext > Q31_MAX)
            y_sat = 32'sh7FFFFFFF;
        else if (diff_ext < Q31_MIN)
            y_sat = 32'sh80000000;
        else
            y_sat = diff_ext[31:0];
    end

    always @(posedge clk) begin
        if (!rst_n || clr) begin
            history_count <= 8'd0;
            wr_ptr    <= 8'd0;
            s1_valid  <= 1'b0;
            s1_x      <= 32'sd0;
            s1_ref_d  <= 32'sd0;
            s1_gain   <= 16'sd16384;
            out_valid <= 1'b0;
            y_out     <= 32'sd0;
        end else begin
            // Stage 1: write reference sample and fetch delayed sample
            s1_valid <= in_valid;
            if (in_valid) begin
                delay_ram[wr_ptr] <= ref_in;
                s1_x              <= x_in;
                if (history_count < 8'd150)
                    history_count <= history_count + 8'd1;
                if (d_clamped == 0)
                    s1_ref_d <= ref_in;
                else if (d_clamped <= history_count)
                    s1_ref_d <= delay_ram[rd_ptr];
                else
                    s1_ref_d <= 32'sd0;
                s1_gain           <= gain_q14;
                wr_ptr            <= wr_ptr + 8'd1;
            end

            // Stage 2: scale, subtract, and saturate
            out_valid <= s1_valid;
            if (s1_valid) begin
                y_out <= y_sat;
            end
        end
    end

endmodule
