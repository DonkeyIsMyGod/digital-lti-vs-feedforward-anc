`timescale 1ns / 1ps
// Exercise the actual fractional clock, DDS, filters, and reference RAM.
module tb_signal_chain;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst_n = 0;
    reg clear_history = 0;
    reg tick = 0;
    reg [1:0] tone_sel = 0;
    reg [7:0] delay_d = 0;
    wire mic_clk, sample_tick, anc_valid, lti_valid;
    wire signed [31:0] mic_pcm;
    // Only drive the selected channel during the half-cycle before capture.
    wire mic_data = mic_clk ? 1'bz : 1'b1;
    wire signed [31:0] tone, residual, filtered;

    pdm_mic_rx mic(.clk(clk), .rst_n(rst_n), .m_data(mic_data), .m_clk(mic_clk),
                   .sample_tick(sample_tick), .pcm_out(mic_pcm), .m_lrsel());
    tone_nco nco(.clk(clk), .rst_n(rst_n), .sample_tick(tick),
                 .tone_sel(tone_sel), .tone_out(tone));
    lti_filter_bank lti(.clk(clk), .rst_n(rst_n), .mode_notch(tone_sel != 0),
                        .notch_q_sel(2'b00), .in_valid(tick), .x_in(tone),
                        .out_valid(lti_valid), .y_out(filtered));
    anc_comb_fir anc(.clk(clk), .rst_n(rst_n), .clr(clear_history), .delay_d(delay_d),
                     .gain_sel(2'b00), .in_valid(tick), .x_in(tone), .ref_in(tone),
                     .out_valid(anc_valid), .y_out(residual));

    integer cycles, last_tick, samples, last_edge;
    reg previous_clk;
    task check_clock;
        begin
            @(negedge clk);
            rst_n = 1;
            samples = 0;
            last_tick = 0;
            last_edge = 0;
            previous_clk = 1;
            // Exactly 441 PCM intervals in 10 ms, allowing the one-cycle CIC strobe.
            for (cycles = 1; cycles <= 1000001; cycles = cycles + 1) begin
                @(negedge clk);
                if (mic_clk != previous_clk) begin
                    if (cycles-last_edge < 17 || cycles-last_edge > 18)
                        $fatal(1, "Unexpected PDM clock width");
                    last_edge = cycles;
                    previous_clk = mic_clk;
                end
                if (sample_tick) begin
                    if (^mic_pcm === 1'bx || mic_pcm <= 0)
                        $fatal(1, "Invalid microphone capture");
                    if (samples > 0 && (cycles-last_tick < 2267 || cycles-last_tick > 2268))
                        $fatal(1, "Unexpected sample interval %d", cycles-last_tick);
                    last_tick = cycles;
                    samples = samples + 1;
                end
            end
            if (samples != 441 || last_tick != 1000001)
                $fatal(1, "Clock drift: %d samples, last tick %d", samples, last_tick);
            $display("Clock: 441 samples in 10 ms");
        end
    endtask

    // Accelerate the sample enable for long audio tests, leaving the MAC time to finish.
    reg signed [31:0] input_sample, anc_sample;
    task send_sample;
        integer timeout;
        begin
            input_sample = tone;
            tick = 1;
            @(negedge clk);
            tick = 0;
            @(negedge clk);
            if (anc_valid !== 1 || ^residual === 1'bx) $fatal(1, "Invalid ANC output");
            anc_sample = residual;
            for (timeout = 0; timeout < 24 && !lti_valid; timeout = timeout+1)
                @(negedge clk);
            if (lti_valid !== 1 || ^filtered === 1'bx) $fatal(1, "Invalid LTI output");
        end
    endtask

    task check_tone;
        input [1:0] selection;
        input integer frequency;
        integer i;
        real reference, error, power_in, power_out, power_anc, amplitude, ratio, rejection;
        begin
            rst_n = 0;
            tone_sel = selection;
            delay_d = 44;
            repeat (3) @(negedge clk);
            rst_n = 1;
            repeat (2) @(negedge clk);
            power_in = 0;
            power_out = 0;
            power_anc = 0;
            send_sample;
            for (i = 0; i < 13230; i = i+1) begin
                send_sample;
                reference = $sin(6.283185307179586 * frequency * i / 44100.0);
                if (selection == 3)
                    reference = (reference + $sin(6.283185307179586 * 1000 * i / 44100.0)) / 2.0;
                amplitude = $itor(input_sample) / 268435456.0;
                error = amplitude - reference;
                if (error > 0.00025 || error < -0.00025)
                    $fatal(1, "DDS error at sample %d: %f", i, error);
                if (i >= 8820) begin
                    power_in = power_in + $itor(input_sample)**2;
                    power_out = power_out + $itor(filtered)**2;
                    power_anc = power_anc + $itor(anc_sample)**2;
                end
            end
            rejection = 10 * $log10(power_in / power_out);
            ratio = $sqrt(power_anc / power_in);
            $display("Tone mode %d: LTI rejection %0.2f dB, ANC d44 ratio %0.6f", selection, rejection, ratio);
            case (selection)
                0: if (rejection < 31.8 || rejection > 31.9) $fatal(1, "HPF mismatch");
                1: if (rejection < 75 || ratio < 1.9999 || ratio > 2.0001) $fatal(1, "500 Hz mismatch");
                2: if (rejection < 4.17 || rejection > 4.21) $fatal(1, "520 Hz mismatch");
                3: if (ratio < 1.414 || ratio > 1.415) $fatal(1, "Two-tone mismatch");
            endcase
        end
    endtask

    integer index;
    reg signed [31:0] first_ref;
    initial begin
        repeat (4) @(negedge clk);
        check_clock;
        check_tone(0, 60);
        check_tone(1, 500);
        check_tone(2, 520);
        check_tone(3, 500);
        // Clear previously populated RAM, then request a tap beyond the allowed range.
        clear_history = 1;
        @(negedge clk);
        clear_history = 0;
        delay_d = 255;
        first_ref = tone;
        for (index = 0; index < 150; index = index+1) begin
            send_sample;
            if (anc_sample !== input_sample) $fatal(1, "Stale history at %d", index);
        end
        send_sample;
        if (anc_sample !== input_sample - first_ref) $fatal(1, "Delay clamp mismatch");
        delay_d = 0;
        send_sample;
        if (anc_sample !== 0) $fatal(1, "Unity-gain cancellation failed");
        $display("SIGNAL_CHAIN_PASSED");
        $finish;
    end
endmodule
