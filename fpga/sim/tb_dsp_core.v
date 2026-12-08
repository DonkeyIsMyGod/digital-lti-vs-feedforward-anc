`timescale 1ns / 1ps
// =============================================================================
// tb_dsp_core.v
// Self-Checking Bit-Exact Testbench for Nexys A7 Digital LTI vs. ANC DSP Core
//
// Compatible with Vivado xsim and Icarus Verilog (iverilog -g2005).
// Run from fpga/ directory so relative paths to sim/vectors/*.hex resolve:
//   iverilog -g2005 -o sim/tb_dsp_core.vvp rtl/*.v sim/tb_dsp_core.v
//   vvp sim/tb_dsp_core.vvp
//
// Verifies 0-LSB bit-exact agreement across 2,048 samples per test against the
// golden vectors exported by sim/verify_fixed_point.py:
//   1. System 1: 4th-order 150 Hz Butterworth HPF on 60 Hz hum (+31.84 dB NR)
//   2. System 1: 2nd-order 500 Hz Q=10 Notch on 500 Hz tone
//   3. System 1: 2nd-order 500 Hz Q=10 Notch on 520 Hz drifted tone (+4.19 dB NR)
//   4. System 2: Feedforward ANC at d=0, g=1.00 (exact cancellation)
//   5. System 2: Feedforward ANC at d=44, g=1.00 (2x peak amplification)
//   6. System 2: Feedforward ANC at d=0, g=1.15 (+15% gain error -> +16.48 dB NR)
//   7. Top-level smoke test of nexys_a7_dsp_top (M_CLK, AUD_SD, LEDs, 7-seg)
// =============================================================================
module tb_dsp_core;

    localparam integer N_VEC = 2048;

    reg clk;
    reg rst_n;

    initial clk = 1'b0;
    always #5 clk = ~clk; // 100 MHz

    // Golden stimulus & expected output arrays (Q1.31)
    reg [31:0] v_hpf60_in    [0:N_VEC-1];
    reg [31:0] v_hpf60_exp   [0:N_VEC-1];
    reg [31:0] v_n500_in     [0:N_VEC-1];
    reg [31:0] v_n500_exp    [0:N_VEC-1];
    reg [31:0] v_n520_in     [0:N_VEC-1];
    reg [31:0] v_n520_exp    [0:N_VEC-1];
    reg [31:0] v_anc_mix_in  [0:N_VEC-1];
    reg [31:0] v_anc_ref_in  [0:N_VEC-1];
    reg [31:0] v_anc_d0_exp  [0:N_VEC-1];
    reg [31:0] v_anc_d44_exp [0:N_VEC-1];
    reg [31:0] v_anc_g115_exp[0:N_VEC-1];

    // -------------------------------------------------------------------------
    // DUT 1: System 1 LTI Filter Bank
    // -------------------------------------------------------------------------
    reg                lti_mode_notch;
    reg  [1:0]         lti_q_sel;
    reg                lti_in_valid;
    reg  signed [31:0] lti_x_in;
    wire               lti_out_valid;
    wire signed [31:0] lti_y_out;

    lti_filter_bank u_dut_lti (
        .clk         (clk),
        .rst_n       (rst_n),
        .mode_notch  (lti_mode_notch),
        .notch_q_sel (lti_q_sel),
        .in_valid    (lti_in_valid),
        .x_in        (lti_x_in),
        .out_valid   (lti_out_valid),
        .y_out       (lti_y_out)
    );

    // -------------------------------------------------------------------------
    // DUT 2a/2b/2c: Independent System 2 ANC Comb Instances (clean zeroed RAMs)
    // -------------------------------------------------------------------------
    reg                anc_in_valid;
    reg  signed [31:0] anc_x_in;
    reg  signed [31:0] anc_ref_in;

    wire               anc_d0_valid,   anc_d44_valid,   anc_g115_valid;
    wire signed [31:0] anc_d0_y,       anc_d44_y,       anc_g115_y;

    anc_comb_fir u_dut_anc_d0 (
        .clk       (clk),
        .rst_n     (rst_n),
        .clr       (1'b0),
        .delay_d   (8'd0),
        .gain_sel  (2'b00), // g = 1.00
        .in_valid  (anc_in_valid),
        .x_in      (anc_x_in),
        .ref_in    (anc_ref_in),
        .out_valid (anc_d0_valid),
        .y_out     (anc_d0_y)
    );

    anc_comb_fir u_dut_anc_d44 (
        .clk       (clk),
        .rst_n     (rst_n),
        .clr       (1'b0),
        .delay_d   (8'd44),
        .gain_sel  (2'b00), // g = 1.00
        .in_valid  (anc_in_valid),
        .x_in      (anc_x_in),
        .ref_in    (anc_ref_in),
        .out_valid (anc_d44_valid),
        .y_out     (anc_d44_y)
    );

    anc_comb_fir u_dut_anc_g115 (
        .clk       (clk),
        .rst_n     (rst_n),
        .clr       (1'b0),
        .delay_d   (8'd0),
        .gain_sel  (2'b01), // g = 1.15 (+15%)
        .in_valid  (anc_in_valid),
        .x_in      (anc_x_in),
        .ref_in    (anc_ref_in),
        .out_valid (anc_g115_valid),
        .y_out     (anc_g115_y)
    );

    // -------------------------------------------------------------------------
    // DUT 3: Top-level Nexys A7 Smoke Test Instance
    // -------------------------------------------------------------------------
    reg  [15:0] top_sw;
    reg         top_m_data;
    wire [15:0] top_led;
    wire [7:0]  top_an;
    wire        top_ca, top_cb, top_cc, top_cd, top_ce, top_cf, top_cg, top_dp;
    wire        top_m_clk, top_m_lrsel, top_aud_pwm, top_aud_sd;

    nexys_a7_dsp_top u_dut_top (
        .CLK100MHZ  (clk),
        .CPU_RESETN (rst_n),
        .SW         (top_sw),
        .BTNC       (1'b0),
        .BTNU       (1'b0),
        .BTNL       (1'b0),
        .BTNR       (1'b0),
        .BTND       (1'b0),
        .LED        (top_led),
        .AN         (top_an),
        .CA         (top_ca),
        .CB         (top_cb),
        .CC         (top_cc),
        .CD         (top_cd),
        .CE         (top_ce),
        .CF         (top_cf),
        .CG         (top_cg),
        .DP         (top_dp),
        .M_CLK      (top_m_clk),
        .M_DATA     (top_m_data),
        .M_LRSEL    (top_m_lrsel),
        .AUD_PWM    (top_aud_pwm),
        .AUD_SD     (top_aud_sd)
    );

    integer total_errors;
    integer idx;
    integer wait_cnt;
    integer m_clk_edges;
    reg     prev_m_clk;

    // Task to feed one sample into LTI filter bank and verify exact match
    task run_lti_sample;
        input signed [31:0] sample_in;
        input signed [31:0] sample_exp;
        input [8*24-1:0]    label;
        input integer       sample_idx;
        begin
            @(posedge clk);
            lti_x_in     <= sample_in;
            lti_in_valid <= 1'b1;
            @(posedge clk);
            lti_in_valid <= 1'b0;

            wait_cnt = 0;
            while (!lti_out_valid && wait_cnt < 32) begin
                @(posedge clk);
                wait_cnt = wait_cnt + 1;
            end

            if (!lti_out_valid) begin
                $display("FAIL [%0s] idx=%0d: timeout waiting for lti_out_valid", label, sample_idx);
                total_errors = total_errors + 1;
            end else if (lti_y_out !== sample_exp) begin
                if (total_errors < 20)
                    $display("FAIL [%0s] idx=%0d: got=0x%08h exp=0x%08h",
                             label, sample_idx, lti_y_out, sample_exp);
                total_errors = total_errors + 1;
            end
        end
    endtask

    // Task to reset LTI filter bank cleanly between test cases
    task reset_dut;
        begin
            rst_n        = 1'b0;
            lti_in_valid = 1'b0;
            lti_x_in     = 32'sd0;
            anc_in_valid = 1'b0;
            anc_x_in     = 32'sd0;
            anc_ref_in   = 32'sd0;
            repeat (6) @(posedge clk);
            rst_n = 1'b1;
            repeat (4) @(posedge clk);
        end
    endtask

    initial begin
        total_errors   = 0;
        lti_mode_notch = 1'b0;
        lti_q_sel      = 2'b00;
        top_sw         = 16'h2C06; // ANC mode (10), 500 Hz tone (01), d=44 (0x2C)
        top_m_data     = 1'b0;

        // Load bit-exact golden vectors generated by sim/verify_fixed_point.py
        $readmemh("sim/vectors/hpf60_in.hex",    v_hpf60_in);
        $readmemh("sim/vectors/hpf60_exp.hex",   v_hpf60_exp);
        $readmemh("sim/vectors/notch500_in.hex", v_n500_in);
        $readmemh("sim/vectors/notch500_exp.hex",v_n500_exp);
        $readmemh("sim/vectors/notch520_in.hex", v_n520_in);
        $readmemh("sim/vectors/notch520_exp.hex",v_n520_exp);
        $readmemh("sim/vectors/anc_mix_in.hex",  v_anc_mix_in);
        $readmemh("sim/vectors/anc_ref_in.hex",  v_anc_ref_in);
        $readmemh("sim/vectors/anc_d0_exp.hex",  v_anc_d0_exp);
        $readmemh("sim/vectors/anc_d44_exp.hex", v_anc_d44_exp);
        $readmemh("sim/vectors/anc_g115_exp.hex",v_anc_g115_exp);

        // ---------------------------------------------------------------------
        // Test 1: 4th-order 150 Hz Butterworth HPF on 60 Hz hum
        // ---------------------------------------------------------------------
        $display("--- Test 1: System 1 HPF (60 Hz hum, %0d samples) ---", N_VEC);
        lti_mode_notch = 1'b0;
        lti_q_sel      = 2'b00;
        reset_dut();
        for (idx = 0; idx < N_VEC; idx = idx + 1) begin
            run_lti_sample(v_hpf60_in[idx], v_hpf60_exp[idx], "HPF_60HZ", idx);
        end

        // ---------------------------------------------------------------------
        // Test 2: 2nd-order 500 Hz Notch (Q=10) on 500 Hz tone
        // ---------------------------------------------------------------------
        $display("--- Test 2: System 1 Notch Q=10 (500 Hz tone, %0d samples) ---", N_VEC);
        lti_mode_notch = 1'b1;
        lti_q_sel      = 2'b00;
        reset_dut();
        for (idx = 0; idx < N_VEC; idx = idx + 1) begin
            run_lti_sample(v_n500_in[idx], v_n500_exp[idx], "NOTCH_500HZ", idx);
        end

        // ---------------------------------------------------------------------
        // Test 3: 2nd-order 500 Hz Notch (Q=10) on 520 Hz drifted tone
        // ---------------------------------------------------------------------
        $display("--- Test 3: System 1 Notch Q=10 (520 Hz drift, %0d samples) ---", N_VEC);
        lti_mode_notch = 1'b1;
        lti_q_sel      = 2'b00;
        reset_dut();
        for (idx = 0; idx < N_VEC; idx = idx + 1) begin
            run_lti_sample(v_n520_in[idx], v_n520_exp[idx], "NOTCH_520HZ", idx);
        end

        // ---------------------------------------------------------------------
        // Tests 4, 5, 6: System 2 Feedforward ANC (d=0/g=1.00, d=44/g=1.00, d=0/g=1.15)
        // ---------------------------------------------------------------------
        $display("--- Tests 4-6: System 2 Feedforward ANC (%0d samples x 3 configs) ---", N_VEC);
        reset_dut();
        for (idx = 0; idx < N_VEC; idx = idx + 1) begin
            @(posedge clk);
            anc_x_in     <= v_anc_mix_in[idx];
            anc_ref_in   <= v_anc_ref_in[idx];
            anc_in_valid <= 1'b1;
            @(posedge clk);
            anc_in_valid <= 1'b0;

            wait_cnt = 0;
            while (!anc_d0_valid && wait_cnt < 10) begin
                @(posedge clk);
                wait_cnt = wait_cnt + 1;
            end

            if (!anc_d0_valid || !anc_d44_valid || !anc_g115_valid) begin
                $display("FAIL [ANC] idx=%0d: valid signal missing", idx);
                total_errors = total_errors + 1;
            end else begin
                if (anc_d0_y !== $signed(v_anc_d0_exp[idx])) begin
                    if (total_errors < 20)
                        $display("FAIL [ANC_D0] idx=%0d: got=0x%08h exp=0x%08h",
                                 idx, anc_d0_y, v_anc_d0_exp[idx]);
                    total_errors = total_errors + 1;
                end
                if (anc_d44_y !== $signed(v_anc_d44_exp[idx])) begin
                    if (total_errors < 20)
                        $display("FAIL [ANC_D44] idx=%0d: got=0x%08h exp=0x%08h",
                                 idx, anc_d44_y, v_anc_d44_exp[idx]);
                    total_errors = total_errors + 1;
                end
                if (anc_g115_y !== $signed(v_anc_g115_exp[idx])) begin
                    if (total_errors < 20)
                        $display("FAIL [ANC_G115] idx=%0d: got=0x%08h exp=0x%08h",
                                 idx, anc_g115_y, v_anc_g115_exp[idx]);
                    total_errors = total_errors + 1;
                end
            end
        end

        // ---------------------------------------------------------------------
        // Test 7: Top-Level Peripheral Smoke Test (M_CLK, AUD_SD, LEDs, 7-seg)
        // ---------------------------------------------------------------------
        $display("--- Test 7: Top-level Nexys A7 peripheral smoke test ---");
        m_clk_edges = 0;
        prev_m_clk  = top_m_clk;
        for (idx = 0; idx < 3000; idx = idx + 1) begin
            @(posedge clk);
            top_m_data <= idx[0]; // Alternating 50% PDM idle stream
            if (top_m_clk && !prev_m_clk)
                m_clk_edges = m_clk_edges + 1;
            prev_m_clk = top_m_clk;
        end

        if (m_clk_edges < 50) begin
            $display("FAIL [TOP] M_CLK not toggling as expected (edges=%0d)", m_clk_edges);
            total_errors = total_errors + 1;
        end
        if (top_aud_sd !== 1'b1) begin
            $display("FAIL [TOP] AUD_SD should be enabled (1'b1), got %b", top_aud_sd);
            total_errors = total_errors + 1;
        end
        if (top_m_lrsel !== 1'b0) begin
            $display("FAIL [TOP] M_LRSEL should be 1'b0, got %b", top_m_lrsel);
            total_errors = total_errors + 1;
        end
        if (^top_led === 1'bx || ^top_an === 1'bx) begin
            $display("FAIL [TOP] Unknown (X) bits on LED=%b AN=%b", top_led, top_an);
            total_errors = total_errors + 1;
        end

        // ---------------------------------------------------------------------
        // Summary
        // ---------------------------------------------------------------------
        if (total_errors == 0) begin
            $display("============================================================");
            $display("ALL_FPGA_TESTS_PASSED (0 errors across %0d x 6 vector checks)", N_VEC);
            $display("============================================================");
        end else begin
            $display("============================================================");
            $display("FPGA_TESTS_FAILED (total_errors = %0d)", total_errors);
            $display("============================================================");
        end
        $finish;
    end

endmodule
