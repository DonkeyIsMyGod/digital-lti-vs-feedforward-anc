# Digital LTI Filtering vs. Feedforward Active Noise Cancellation

Project by Kevin Tang comparing causal discrete-time LTI filtering (high-pass and IIR notch filters) against simulated feedforward Active Noise Cancellation (ANC) on speech corrupted by steady tonal interference at `Fs = 44.1 kHz` and `0 dB` steady-state SNR.

[Open the interactive demo](https://donkeyismygod.github.io/digital-lti-vs-feedforward-anc/). Press **A** and **B** to compare matched-gain audio. Use the arrow keys to switch cases and **Esc** to stop. Try **520 Hz drift** in case 2, then play B and select **44 smp** in case 3. **Lab tools** opens the frequency probe, pole-zero plots, source controls and WAV exports.

## Deliverables

- Live Interactive Web Audio DSP Demo: https://donkeyismygod.github.io/digital-lti-vs-feedforward-anc/ (also works completely offline by opening [index.html](./index.html))
- Technical Report: [Report.pdf](./Report.pdf)
- Python Simulation Script: [anc_vs_lti.py](./anc_vs_lti.py)
- Nexys A7 FPGA Implementation (Verilog-2001, XDC, Vivado Tcl, & Testbench): [fpga/](./fpga/) ([FPGA README](./fpga/README.md))

## Key Verified Results

| Experiment | Summary Result |
| --- | --- |
| 60 Hz 4th-order Butterworth HPF (`fc = 150 Hz`) | `+31.84 dB` NR, `0.12%` spectral speech NRMSE, `68.75%` waveform NRMSE (`0.05%` interior waveform NRMSE with offline zero-phase `sosfiltfilt` vs. `126.56%` 2-pass causal) |
| 500 Hz 2nd-order IIR Notch (`Q = 10`) | `>120 dB` on-notch null, `11.50%` spectral speech NRMSE, `29.1 ms` `-40 dB` ringing tail; drops to `+4.19 dB` at 520 Hz drift |
| 500 Hz Feedforward ANC | `0.00%` speech distortion, amplifies past `d = 15` samples (`0.34 ms`), doubles noise (`2.0000x`, `-6.02 dB`) at `d = 44` samples (`1.0 ms`), `+16.48 dB` cap under `+15%` gain error |
| Two-Tone Comb (`500 + 1000 Hz`, `d = 44`) | Simultaneously amplifies 500 Hz (`1.999987x`) while cancelling 1000 Hz (`0.014247x`), aggregate `1.414240x` |
| Cross-Verification | `1.11e-15` max error vs. Euler theory across 1,208 ANC sweep points; `0` PCM sample difference between Python/SciPy and browser JS across all 55 matched-gain WAV exports |
| Nexys A7 FPGA Fixed-Point (`Q1.31` / `Q3.29` / `Q2.14`) | Matches SciPy to `0.00 dB` (`+31.84 dB` 60 Hz HPF, `+4.19 dB` 520 Hz drift, `2.0000x` ANC `d=44`, `+16.48 dB` at `+15%` gain error); single-clock `100 MHz` RTL with `44.1 kHz` average PDM mic CIC + 1-bit ΔΣ audio DAC |

## Running Locally

Run the Python simulation and export figures, WAV audio tracks, and verification JSON:

```bash
pip install -r requirements.txt
python anc_vs_lti.py --output-dir outputs --verify-json outputs/verify.json
```

To run the interactive demo locally, open [index.html](./index.html) directly in any modern browser (no local server required).

For the **Digilent Nexys A7 FPGA** implementation (`fpga/`), verify golden vectors, run the Verilog-2001 testbench, or synthesize a bitstream:

```bash
cd fpga
python3 sim/verify_fixed_point.py
iverilog -g2005 -o sim/tb_dsp_core.vvp rtl/*.v sim/tb_dsp_core.v && vvp sim/tb_dsp_core.vvp
iverilog -g2005 -s tb_signal_chain -o sim/tb_signal_chain.vvp rtl/*.v sim/tb_signal_chain.v && vvp sim/tb_signal_chain.vvp
vivado -mode batch -source vivado/build_nexys_a7.tcl
```
