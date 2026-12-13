`timescale 1ns / 1ps
// =============================================================================
// biquad_sos_df1.v
// Synthesizable Direct Form I Second-Order Section (SOS) Fixed-Point IIR Filter
//
// Difference equation:
//   y[n] = b0*x[n] + b1*x[n-1] + b2*x[n-2] + (-a1)*y[n-1] + (-a2)*y[n-2]
//
// Fixed-point formats:
//   - Audio samples x_in, y_out : signed 32-bit Q1.31  ([-1.0, 1.0 - 2^-31])
//   - Coefficients b0..neg_a2   : signed 32-bit Q3.29  ([-4.0, 4.0 - 2^-29])
//   - Accumulator               : signed 68-bit Q8.60  (4 guard bits, zero overflow)
//
// Latency: 8 clock cycles from in_valid pulse to out_valid pulse (time-multiplexed
// single 32x32 signed MAC mapped to Artix-7 DSP48E1 slices).
// =============================================================================
module biquad_sos_df1 (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               clr,
    input  wire               in_valid,
    input  wire signed [31:0] x_in,
    input  wire signed [31:0] b0,
    input  wire signed [31:0] b1,
    input  wire signed [31:0] b2,
    input  wire signed [31:0] neg_a1,
    input  wire signed [31:0] neg_a2,
    output reg                out_valid,
    output reg  signed [31:0] y_out,
    output wire               busy
);

    localparam [3:0]
        S_IDLE = 4'd0,
        S_B0   = 4'd1,
        S_B1   = 4'd2,
        S_B2   = 4'd3,
        S_A1   = 4'd4,
        S_A2   = 4'd5,
        S_DRAIN = 4'd6,
        S_LAST  = 4'd7,
        S_DONE  = 4'd8;

    localparam signed [67:0] ROUND_BIAS = 68'sd268435456; // 1 << 28 (half LSB for >>> 29)
    localparam signed [38:0] Q31_MAX_EXT = 39'sd2147483647;
    localparam signed [38:0] Q31_MIN_EXT = -39'sd2147483648;

    reg [3:0] state;
    reg signed [31:0] x0_reg;
    reg signed [31:0] x1, x2;
    reg signed [31:0] y1, y2;
    reg signed [67:0] acc;

    reg signed [31:0] mac_a;
    reg signed [31:0] mac_b;
    reg signed [31:0] operand_a, operand_b;
    reg signed [63:0] mac_prod;
    // Isolate the operand mux, multiply, and 68-bit add in separate cycles.
    // The first two cycles of each SOS operation fill these registers.
    always @(posedge clk) begin
        operand_a <= mac_a;
        operand_b <= mac_b;
        mac_prod <= operand_a * operand_b;
    end

    assign busy = (state != S_IDLE);

    // Time-multiplexed signed 32x32 multiplier (inferred as Artix-7 DSP48E1)
    always @(*) begin
        case (state)
            S_B0: begin mac_a = b0;     mac_b = x0_reg; end
            S_B1: begin mac_a = b1;     mac_b = x1;     end
            S_B2: begin mac_a = b2;     mac_b = x2;     end
            S_A1: begin mac_a = neg_a1; mac_b = y1;     end
            S_A2: begin mac_a = neg_a2; mac_b = y2;     end
            default: begin mac_a = 32'sd0; mac_b = 32'sd0; end
        endcase
    end

    // Rounding and saturation combinational path for S_DONE
    wire signed [67:0] acc_rounded = acc + ROUND_BIAS;
    wire signed [38:0] acc_shifted = $signed(acc_rounded[67:29]);
    wire signed [67:0] mac_prod_ext = $signed({{4{mac_prod[63]}}, mac_prod});
    reg  signed [31:0] y_sat;

    always @(*) begin
        if (acc_shifted > Q31_MAX_EXT)
            y_sat = 32'sh7FFFFFFF;
        else if (acc_shifted < Q31_MIN_EXT)
            y_sat = 32'sh80000000;
        else
            y_sat = acc_shifted[31:0];
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            x0_reg    <= 32'sd0;
            x1        <= 32'sd0;
            x2        <= 32'sd0;
            y1        <= 32'sd0;
            y2        <= 32'sd0;
            acc       <= 68'sd0;
            y_out     <= 32'sd0;
            out_valid <= 1'b0;
        end else if (clr) begin
            state     <= S_IDLE;
            x0_reg    <= 32'sd0;
            x1        <= 32'sd0;
            x2        <= 32'sd0;
            y1        <= 32'sd0;
            y2        <= 32'sd0;
            acc       <= 68'sd0;
            y_out     <= 32'sd0;
            out_valid <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            case (state)
                S_IDLE: begin
                    if (in_valid) begin
                        x0_reg <= x_in;
                        acc    <= 68'sd0;
                        state  <= S_B0;
                    end
                end
                S_B0: state <= S_B1;
                S_B1: state <= S_B2;
                S_B2: begin
                    acc   <= mac_prod_ext; // b0 * x[n]
                    state <= S_A1;
                end
                S_A1: begin
                    acc   <= acc + mac_prod_ext;
                    state <= S_A2;
                end
                S_A2: begin
                    acc   <= acc + mac_prod_ext;
                    state <= S_DRAIN;
                end
                S_DRAIN: begin
                    acc   <= acc + mac_prod_ext;
                    state <= S_LAST;
                end
                S_LAST: begin
                    acc   <= acc + mac_prod_ext; // -a2 * y[n-2]
                    state <= S_DONE;
                end
                S_DONE: begin
                    y_out     <= y_sat;
                    out_valid <= 1'b1;
                    x2        <= x1;
                    x1        <= x0_reg;
                    y2        <= y1;
                    y1        <= y_sat;
                    state     <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
