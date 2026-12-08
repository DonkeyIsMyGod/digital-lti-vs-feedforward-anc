#!/usr/bin/env python3
"""Bit-exact fixed-point FPGA model, Q3.29 coefficient generator, and test vector exporter.

Matches the Verilog-2001 RTL in fpga/rtl/:
  - Audio datapath: signed 32-bit Q1.31  (range [-1.0, 1.0 - 2^-31])
  - Filter coeffs:  signed 32-bit Q3.29  (range [-4.0, 4.0 - 2^-29])
  - Biquad MAC:     signed 68-bit Q8.60  with half-LSB rounding (>>> 29) and saturation
  - ANC gain g:     signed 16-bit Q2.14  (range [-2.0, 2.0 - 2^-14])
  - ANC delay line: 256 x 32-bit circular RAM (d = 0..150)

Uses only the Python 3 standard library so it runs anywhere with zero pip dependencies.
"""

import json
import math
from pathlib import Path

FS = 44100
DURATION_SEC = 2.0
N_SAMPLES = int(FS * DURATION_SEC)
STEADY_START = 11025

Q31_SCALE = 1 << 31
Q31_MAX = (1 << 31) - 1
Q31_MIN = -(1 << 31)

Q29_SCALE = 1 << 29
Q29_MAX = (1 << 31) - 1
Q29_MIN = -(1 << 31)

Q14_SCALE = 1 << 14

# Exact SciPy / JS-verified double-precision SOS coefficients (Fs = 44.1 kHz)
SOS_FLOAT = {
    "hpf_4_150": [
        {
            "b0": 0.9724625877815699,
            "b1": -1.9449251755631398,
            "b2": 0.9724625877815699,
            "a1": -1.9608304562685266,
            "a2": 0.9612783322580798,
        },
        {
            "b0": 1.0,
            "b1": -2.0,
            "b2": 1.0,
            "a1": -1.9833239558223639,
            "a2": 0.9837769695831808,
        },
    ],
    "notch_500_q10": [
        {
            "b0": 0.9964507306870645,
            "b1": -1.9878467690678507,
            "b2": 0.9964507306870645,
            "a1": -1.9878467690678507,
            "a2": 0.9929014613741289,
        }
    ],
    "notch_500_q4": [
        {
            "b0": 0.9911736222317277,
            "b1": -1.9773193213276812,
            "b2": 0.9911736222317277,
            "a1": -1.9773193213276812,
            "a2": 0.9823472444634553,
        }
    ],
    "notch_500_q20": [
        {
            "b0": 0.9982222160452642,
            "b1": -1.9913807535763677,
            "b2": 0.9982222160452642,
            "a1": -1.9913807535763677,
            "a2": 0.9964444320905284,
        }
    ],
}


def clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def to_q31(x):
    return clamp(int(round(x * Q31_SCALE)), Q31_MIN, Q31_MAX)


def to_q29(x):
    return clamp(int(round(x * Q29_SCALE)), Q29_MIN, Q29_MAX)


def to_q14(x):
    return clamp(int(round(x * Q14_SCALE)), -(1 << 15), (1 << 15) - 1)


def to_hex32(v):
    return f"32'sh{v & 0xFFFFFFFF:08X}"


def quantize_sos(secs):
    out = []
    for s in secs:
        q = {
            "b0": to_q29(s["b0"]),
            "b1": to_q29(s["b1"]),
            "b2": to_q29(s["b2"]),
            "neg_a1": to_q29(-s["a1"]),
            "neg_a2": to_q29(-s["a2"]),
        }
        # Verify BIBO stability of quantized denominator 1 + a1*z^-1 + a2*z^-2
        a1_q = -q["neg_a1"] / Q29_SCALE
        a2_q = -q["neg_a2"] / Q29_SCALE
        disc = a1_q * a1_q - 4.0 * a2_q
        if disc < 0:
            max_p = math.sqrt(a2_q)
        else:
            r1 = abs((-a1_q + math.sqrt(disc)) * 0.5)
            r2 = abs((-a1_q - math.sqrt(disc)) * 0.5)
            max_p = max(r1, r2)
        assert max_p < 1.0, f"Unstable quantized SOS: |p|={max_p}"
        q["max_pole_q29"] = max_p
        out.append(q)
    return out


def biquad_df1_fixed(samples_q31, sec_q29):
    """Exact integer equivalent of fpga/rtl/biquad_sos_df1.v."""
    b0 = sec_q29["b0"]
    b1 = sec_q29["b1"]
    b2 = sec_q29["b2"]
    na1 = sec_q29["neg_a1"]
    na2 = sec_q29["neg_a2"]
    x1 = x2 = y1 = y2 = 0
    out = [0] * len(samples_q31)
    bias = 1 << 28
    for i, x0 in enumerate(samples_q31):
        acc = b0 * x0 + b1 * x1 + b2 * x2 + na1 * y1 + na2 * y2
        y_round = (acc + bias) >> 29
        y0 = clamp(y_round, Q31_MIN, Q31_MAX)
        out[i] = y0
        x2, x1 = x1, x0
        y2, y1 = y1, y0
    return out


def sos_fixed(samples_q31, secs_q29):
    y = samples_q31
    for s in secs_q29:
        y = biquad_df1_fixed(y, s)
    return y


def anc_comb_fixed(x_q31, ref_q31, delay_d, gain_q14):
    """Exact integer equivalent of fpga/rtl/anc_comb_fir.v (256-deep circular RAM)."""
    buf = [0] * 256
    wr = 0
    out = [0] * len(x_q31)
    bias = 1 << 13
    for i in range(len(x_q31)):
        buf[wr] = ref_q31[i]
        rd = (wr - delay_d) & 0xFF
        ref_d = buf[rd]
        scaled = (ref_d * gain_q14 + bias) >> 14
        y0 = clamp(x_q31[i] - scaled, Q31_MIN, Q31_MAX)
        out[i] = y0
        wr = (wr + 1) & 0xFF
    return out


def rms_q31(arr, start=0):
    n = len(arr) - start
    if n <= 0:
        return 0.0
    s = 0.0
    for i in range(start, len(arr)):
        v = arr[i] / Q31_SCALE
        s += v * v
    return math.sqrt(s / n)


def gen_sine_q31(freqs, n_samples, amp=0.25):
    scale = amp / len(freqs)
    out = [0] * n_samples
    for k in range(n_samples):
        v = 0.0
        for f in freqs:
            v += scale * math.sin(2.0 * math.pi * f * k / FS)
        out[k] = to_q31(v)
    return out


def main():
    fpga_dir = Path(__file__).resolve().parent.parent
    vec_dir = fpga_dir / "sim" / "vectors"
    vec_dir.mkdir(parents=True, exist_ok=True)

    quant = {name: quantize_sos(secs) for name, secs in SOS_FLOAT.items()}

    print("=== Q3.29 VERILOG COEFFICIENTS (Fs = 44.1 kHz) ===")
    for name, secs in quant.items():
        print(f"\n[{name}]")
        for idx, q in enumerate(secs):
            print(
                f"  sec{idx+1}: "
                f"B0={to_hex32(q['b0'])} B1={to_hex32(q['b1'])} B2={to_hex32(q['b2'])} "
                f"NEG_A1={to_hex32(q['neg_a1'])} NEG_A2={to_hex32(q['neg_a2'])} "
                f"(|p|={q['max_pole_q29']:.6f})"
            )

    # Run steady-state fixed-point DSP benchmarks (44,100 samples = 1.0 s, steady after 11,025)
    N_BENCH = 44100
    s60 = gen_sine_q31([60.0], N_BENCH, amp=0.25)
    s500 = gen_sine_q31([500.0], N_BENCH, amp=0.25)
    s520 = gen_sine_q31([520.0], N_BENCH, amp=0.25)
    s_two = gen_sine_q31([500.0, 1000.0], N_BENCH, amp=0.25)

    y_hpf60 = sos_fixed(s60, quant["hpf_4_150"])
    y_notch500 = sos_fixed(s500, quant["notch_500_q10"])
    y_notch520 = sos_fixed(s520, quant["notch_500_q10"])

    nr_hpf60 = -20.0 * math.log10(rms_q31(y_hpf60, STEADY_START) / rms_q31(s60, STEADY_START))
    nr_notch500 = -20.0 * math.log10(max(1e-12, rms_q31(y_notch500, STEADY_START) / rms_q31(s500, STEADY_START)))
    nr_notch520 = -20.0 * math.log10(rms_q31(y_notch520, STEADY_START) / rms_q31(s520, STEADY_START))

    g100 = to_q14(1.0)
    g115 = to_q14(1.15)
    anc_results = {}
    for label, sig, d, g in [
        ("500_d0_g100", s500, 0, g100),
        ("500_d15_g100", s500, 15, g100),
        ("500_d44_g100", s500, 44, g100),
        ("500_d88_g100", s500, 88, g100),
        ("500_d0_g115", s500, 0, g115),
        ("twotone_d44_g100", s_two, 44, g100),
    ]:
        y = anc_comb_fixed(sig, sig, d, g)
        st = max(STEADY_START, d)
        ratio = rms_q31(y, st) / rms_q31(sig, st)
        nr = float("inf") if ratio == 0.0 else -20.0 * math.log10(ratio)
        anc_results[label] = {"ratio": ratio, "nr_db": nr}

    print("\n=== FIXED-POINT FPGA BENCHMARKS (Q1.31 data, Q3.29 coeffs, Q2.14 ANC gain) ===")
    print(f"  60 Hz 4th-order Butterworth HPF NR : +{nr_hpf60:.2f} dB  (SciPy float: +31.84 dB)")
    print(f"  500 Hz Q=10 IIR Notch on-notch NR  : +{nr_notch500:.2f} dB  (Fixed-point floor, SciPy: >120 dB)")
    print(f"  520 Hz drift vs. 500 Hz Notch NR   : +{nr_notch520:.2f} dB  (SciPy float: +4.19 dB)")
    for k, v in anc_results.items():
        nr_str = "Inf (Exact)" if math.isinf(v["nr_db"]) else f"{v['nr_db']:+.2f} dB"
        print(f"  ANC {k:18s} : ratio={v['ratio']:.6f}  NR={nr_str}")

    # Export compact 2048-sample bit-exact test vectors for Verilog testbench tb_dsp_core.v
    N_VEC = 2048
    vec_hpf_in = gen_sine_q31([60.0], N_VEC, amp=0.25)
    vec_hpf_out = sos_fixed(vec_hpf_in, quant["hpf_4_150"])

    vec_n500_in = gen_sine_q31([500.0], N_VEC, amp=0.25)
    vec_n500_out = sos_fixed(vec_n500_in, quant["notch_500_q10"])

    vec_n520_in = gen_sine_q31([520.0], N_VEC, amp=0.25)
    vec_n520_out = sos_fixed(vec_n520_in, quant["notch_500_q10"])

    # Speech-like test mix + 500 Hz noise for ANC testbench (d=44, g=1.00 and d=0, g=1.15)
    vec_speech = [to_q31(0.15 * math.sin(2.0 * math.pi * 370.0 * k / FS) + 0.08 * math.sin(2.0 * math.pi * 1180.0 * k / FS)) for k in range(N_VEC)]
    vec_noise500 = gen_sine_q31([500.0], N_VEC, amp=0.20)
    vec_mix500 = [clamp(vec_speech[k] + vec_noise500[k], Q31_MIN, Q31_MAX) for k in range(N_VEC)]
    vec_anc_d0 = anc_comb_fixed(vec_mix500, vec_noise500, 0, g100)
    vec_anc_d44 = anc_comb_fixed(vec_mix500, vec_noise500, 44, g100)
    vec_anc_g115 = anc_comb_fixed(vec_mix500, vec_noise500, 0, g115)

    def write_hex(fname, arr):
        lines = [f"{v & 0xFFFFFFFF:08x}" for v in arr]
        (vec_dir / fname).write_text("\n".join(lines) + "\n", encoding="utf-8")

    write_hex("hpf60_in.hex", vec_hpf_in)
    write_hex("hpf60_exp.hex", vec_hpf_out)
    write_hex("notch500_in.hex", vec_n500_in)
    write_hex("notch500_exp.hex", vec_n500_out)
    write_hex("notch520_in.hex", vec_n520_in)
    write_hex("notch520_exp.hex", vec_n520_out)
    write_hex("anc_mix_in.hex", vec_mix500)
    write_hex("anc_ref_in.hex", vec_noise500)
    write_hex("anc_d0_exp.hex", vec_anc_d0)
    write_hex("anc_d44_exp.hex", vec_anc_d44)
    write_hex("anc_g115_exp.hex", vec_anc_g115)

    summary = {
        "q3_29_coeffs": quant,
        "benchmarks": {
            "hpf60_nr_db": round(nr_hpf60, 4),
            "notch500_nr_db": round(nr_notch500, 4),
            "notch520_nr_db": round(nr_notch520, 4),
            "anc": {
                k: {
                    "ratio": round(v["ratio"], 6),
                    "nr_db": "Inf" if math.isinf(v["nr_db"]) else round(v["nr_db"], 4),
                }
                for k, v in anc_results.items()
            },
        },
        "vector_samples": N_VEC,
    }
    (vec_dir / "fixed_point_summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(f"\nExported {N_VEC}-sample bit-exact hex vectors to {vec_dir}")


if __name__ == "__main__":
    main()
