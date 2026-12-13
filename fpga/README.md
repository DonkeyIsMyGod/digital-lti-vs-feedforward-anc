# Nexys A7 FPGA Implementation — Digital LTI Filtering vs. Feedforward ANC

Synthesizable, single-clock-domain Verilog-2001 implementation of the real-time audio DSP comparison targeting the **Digilent Nexys A7-100T** (`xc7a100tcsg324-1`, also pin-compatible with the **Nexys A7-50T** `xc7a50tcsg324-1`).

The design captures live speech from the onboard **ADMP421 PDM MEMS microphone**, injects calibrated tonal interference (`60 Hz`, `500 Hz`, `520 Hz`, or `500 + 1000 Hz`), processes the signal in real time through either **System 1 (Causal LTI Butterworth HPF / Switchable-Q IIR Notch)** or **System 2 (Feedforward ANC FIR Delay-Line Comb)**, and drives the onboard **3.5 mm mono audio jack**, **12-LED peak meter with four status LEDs**, and **8-digit 7-segment display**.

---

## Hardware Architecture

```text
  ADMP421 PDM Mic (2.7783 MHz)          DDS NCO (60 / 500 / 520 / 500+1000 Hz)
  ┌─────────────────────────┐          ┌────────────────────────────────────┐
  │ pdm_mic_rx.v            │          │ tone_nco.v (quarter-wave sine LUT) │
  │ 3rd-order CIC (R = 63)  │          └─────────────────┬──────────────────┘
  │ + DC blocker            │                            │ n[k] (Q1.31)
  │ Fs = 44,100 Hz average │                            ├──────────────────────┐
  └───────────┬─────────────┘                            ▼                      │
              │ s[k] (Q1.31)                         ( + ) sat32                │
              └────────────────────────────────────► x[k] = s[k] + n[k]         │
                                                         │                      │
                          ┌──────────────────────────────┼──────────────────┐   │
                          ▼                              ▼                  │   │
        ┌──────────────────────────────────┐  ┌──────────────────────────┐  │   │
        │ System 1: lti_filter_bank.v      │  │ System 2: anc_comb_fir.v │◄─┼───┘
        │ 2x DF1 SOS biquads (Q3.29 coeff) │  │ 256x32 circular delay    │  │ ref n[k]
        │ - 4th-ord 150 Hz Butterworth HPF │  │ d = 0..150, g in Q2.14   │  │
        │ - 2nd-ord 500 Hz Notch Q=10/4/20 │  │ y = sat(x[k]-g*n[k-d])   │  │
        └─────────────────┬────────────────┘  └────────────┬─────────────┘  │
                          └──────────────┬─────────────────┘                │
                                         ▼ (SW[1:0] Mux: Bypass / LTI / ANC / Clean)
                        ┌────────────────┴─────────────────┐
                        ▼                                  ▼
             ┌──────────────────────┐         ┌─────────────────────────┐
             │ pwm_audio_dac.v      │         │ LED[15:0] VU + Status   │
             │ 100 MHz 1-bit ΔΣ DAC │         │ seven_seg_driver.v      │
             │ -> AUD_PWM / AUD_SD  │         │ -> AN[7:0], CA..CG, DP  │
             └──────────────────────┘         └─────────────────────────┘
```

### Clocking & Fixed-Point Arithmetic
- **Clocking.** A fractional enable toggles the microphone clock every 17 or 18 system cycles. At a nominal 100 MHz, the PDM rate averages 2.7783 MHz. Decimation by 63 gives 44,100 samples/s with 2,267 or 2,268 clocks between samples. The receiver uses rising-edge capture with `M_LRSEL` low (Digilent Nexys A7 Reference Manual, section 14.2).
- **Tone generation.** The DDS interpolates between 65 quarter-wave endpoints. Each single tone peaks at about 0.125 full scale. The two-tone preset halves each component. The live microphone level determines the actual input SNR.
- **Processing.** Each biquad takes eight clocks from input acceptance to output valid. The multiplier and accumulator use separate pipeline stages. On reset or clear, delayed references are zero until enough new samples arrive.
- **Audio datapath:** signed 32-bit `Q1.31` (`[-1.0, 1.0 - 2^-31]`).
- **IIR coefficients:** signed 32-bit `Q3.29` (`[-4.0, 4.0 - 2^-29]`), representing `b1 = -2.0` (`32'shC0000000`) exactly with a 68-bit `Q8.60` accumulator and half-LSB rounding. Every quantized pole remains strictly inside the unit circle (`max |p| = 0.998221 < 1`).
- **ANC gain:** signed 16-bit `Q2.14` (`1.00`, `1.15`, `0.85`, `1.30`).

---

## Verified Fixed-Point Accuracy vs. Double-Precision SciPy

The [fixed-point model](sim/verify_fixed_point.py) uses ideal quantized input sinusoids. The [RTL signal-chain test](sim/tb_signal_chain.v) also measures the FPGA tone generator feeding the filters. In simulation the generated tones give 31.84 dB rejection at 60 Hz, 88.49 dB at 500 Hz, and 4.19 dB at 520 Hz. DDS quantization leaves harmonics outside the notch. Physical board measurements and post-route timing are pending.

| Scenario | Metric | Double-Precision SciPy | FPGA Fixed-Point (`Q1.31` / `Q3.29` / `Q2.14`) | Error |
|---|---|---:|---:|---:|
| **60 Hz hum** — 4th-order 150 Hz Butterworth HPF | Noise Reduction | `+31.84 dB` | `+31.84 dB` | `0.00 dB` |
| **500 Hz tone** — 500 Hz IIR Notch (`Q = 10`) | Noise Reduction | Deep null | `+111.11 dB` (fixed-point floor) | Finite precision |
| **520 Hz drift** — Fixed 500 Hz Notch (`Q = 10`) | Noise Reduction | `+4.19 dB` | `+4.19 dB` | `0.00 dB` |
| **ANC 500 Hz** — `d = 0`, `g = 1.00` | Residual / NR | `0.000x` / `∞` | `0.000000x` / `Inf (Exact)` | Exact |
| **ANC 500 Hz** — `d = 15`, `g = 1.00` | Residual / NR | `1.018x` / `-0.16 dB` | `1.018451x` / `-0.16 dB` | `0.00 dB` |
| **ANC 500 Hz** — `d = 44` (1 ms), `g = 1.00` | Residual / NR | `2.000x` / `-6.02 dB` | `1.999987x` / `-6.02 dB` | `0.00 dB` |
| **ANC 500 Hz** — `d = 88` (2 ms), `g = 1.00` | Residual / NR | `0.014x` / `+36.93 dB` | `0.014247x` / `+36.93 dB` | `0.00 dB` |
| **ANC 500 Hz** — `d = 0`, `g = 1.15` (`+15%`) | Residual / NR | `0.150x` / `+16.48 dB` | `0.150024x` / `+16.48 dB` | `0.00 dB` |
| **ANC 500+1000 Hz** — `d = 44`, `g = 1.00` | Residual / NR | `1.414x` / `-3.01 dB` | `1.414240x` / `-3.01 dB` | `0.00 dB` |

---

## Three quick board experiments

Start with the switches down. The four rightmost switches select the tone and output. The remaining switches set Q, gain error, and delay.

1. **Hum.** Toggle `SW0` between bypass and the high-pass filter. Listen for the 60 Hz component.
2. **Drift.** Set `SW[3:0]` to `0101` for the 500 Hz notch test, then `1001` for the 520 Hz tone. The notch stays centered at 500 Hz.
3. **Delay.** Select `0110` for 500 Hz ANC. Press center for cancellation, right for nearly twice the tone amplitude, then down for near realignment. The digital reference comes from the injected tone generator.

## Nexys A7 Controls & Indicators

| Control / Indicator | Function |
|---|---|
| **`SW[1:0]`** | Mode: `00` = Noisy Bypass (`bYP`), `01` = System 1 LTI (`HPF`/`ntC`), `10` = System 2 ANC (`AnC`), `11` = Clean Mic (`CLn`) |
| **`SW[3:2]`** | Injected Tone: `00` = `60 Hz`, `01` = `500 Hz`, `10` = `520 Hz` (drift), `11` = `500 + 1000 Hz` (`2ton`) |
| **`SW[5:4]`** | Notch `Q` (when `SW[3:2] != 00`): `00` = `Q=10`, `01` = `Q=4`, `10` = `Q=20` |
| **`SW[7:6]`** | ANC Gain Error `ε`: `00` = `0%` (`1.00`), `01` = `+15%` (`1.15`), `10` = `-15%` (`0.85`), `11` = `+30%` (`1.30`) |
| **`SW[15:8]`** | Binary ANC delay `d` (`0..150` samples, clamped at `150`) |
| **`BTNC / L / R / D`** | Quick ANC delay presets: `BTNC` = `d=0`, `BTNL` = `d=15`, `BTNR` = `d=44` (2x boost), `BTND` = `d=88` (360° wrap) |
| **`BTNU`** | Release delay preset and return control to `SW[15:8]` |
| **`CPU_RESETN`** | Active-low synchronous system reset |
| **`LED[11:0]`** | Live logarithmic-threshold output audio peak VU meter |
| **`LED[15:12]`** | Status: `15` = Near clip (250 ms hold), `14` = ANC Active, `13` = LTI Active, `12` = Tone Active |
| **8-Digit 7-Seg** | Digits 7–4: Mode (`bYP`, `HPF`, `ntC`, `AnC`, `CLn`); Digits 3–0: Delay (`d000`–`d150`) in ANC mode, or tone frequency (`60`, `500`, `520`, `2ton`) |

---

## Directory Layout

```text
fpga/
├── rtl/
│   ├── biquad_sos_df1.v        # 6-cycle sequential Q1.31/Q3.29 DF1 SOS biquad MAC
│   ├── lti_filter_bank.v       # System 1: 4th-order Butterworth HPF + switchable-Q Notch
│   ├── anc_comb_fir.v          # System 2: 256-sample circular delay comb + Q2.14 gain
│   ├── tone_nco.v              # Quarter-wave LUT DDS tone generator
│   ├── pdm_mic_rx.v            # ADMP421 3rd-order CIC decimator + DC blocker
│   ├── pwm_audio_dac.v         # 100 MHz 1st-order delta-sigma 1-bit audio DAC
│   ├── seven_seg_driver.v      # 8-digit active-low 7-segment display controller
│   └── nexys_a7_dsp_top.v      # Nexys A7 top-level wrapper
├── constraints/
│   └── nexys_a7_100t.xdc       # Complete Nexys A7-100T / 50T pinout & timing constraints
├── vivado/
│   └── build_nexys_a7.tcl      # Batch Vivado synth -> place/route -> bitstream script
└── sim/
    ├── verify_fixed_point.py   # Bit-exact Python reference & golden vector generator
    ├── tb_dsp_core.v           # Self-checking Verilog-2001 testbench (xsim & iverilog)
    ├── tb_signal_chain.v       # Clock, DDS, filter response and RAM clear tests
    └── vectors/                # 11 golden Q1.31 .hex files + fixed_point_summary.json
```

---

## How to Simulate & Build

### 1. Regenerate & Verify Golden Fixed-Point Vectors (Python 3 stdlib only)
```bash
cd fpga
python3 sim/verify_fixed_point.py
```

### 2. Run Bit-Exact RTL Simulation
**With Icarus Verilog:**
```bash
cd fpga
iverilog -g2005 -o sim/tb_dsp_core.vvp rtl/*.v sim/tb_dsp_core.v
vvp sim/tb_dsp_core.vvp
iverilog -g2005 -Wall -s tb_signal_chain -o sim/tb_signal_chain.vvp rtl/*.v sim/tb_signal_chain.v
vvp sim/tb_signal_chain.vvp
```

**With Xilinx Vivado `xsim`:**
```bash
cd fpga
xvlog rtl/biquad_sos_df1.v rtl/lti_filter_bank.v rtl/anc_comb_fir.v rtl/tone_nco.v rtl/pdm_mic_rx.v rtl/pwm_audio_dac.v rtl/seven_seg_driver.v rtl/nexys_a7_dsp_top.v sim/tb_dsp_core.v
xelab tb_dsp_core -s tb_sim
xsim tb_sim -R
```

### 3. Synthesize & Generate Bitstream in Vivado
**Nexys A7-100T (default):**
```bash
cd fpga
vivado -mode batch -source vivado/build_nexys_a7.tcl
```

**Nexys A7-50T:**
```bash
cd fpga
vivado -mode batch -source vivado/build_nexys_a7.tcl -tclargs xc7a50tcsg324-1
```

Outputs are written to `fpga/vivado/out/` including `nexys_a7_dsp_top.bit`, utilization, timing, power, and DRC reports. Plug headphones into the Nexys A7 mono jack (`J8`), program `nexys_a7_dsp_top.bit` via Vivado Hardware Manager, speak into the onboard PDM microphone (`J10`), and toggle `SW[1:0]` / `BTNC`–`BTND` to hear System 1 vs. System 2 in real time.
