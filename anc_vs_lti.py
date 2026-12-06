"""Digital LTI filtering vs. feedforward active noise cancellation.

Author: Kevin Tang.
Install numpy, scipy and matplotlib. Run this file with an optional WAV path.
Outputs default to ./outputs. --verify-json PATH writes the numerical record.
"""

import argparse
from hashlib import sha256
import json
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from scipy import signal
from scipy.io import wavfile

FS = 44100
DURATION_SEC = 2.0
STEADY_START = 11025
NFFT = 8192
PRESETS = {
    # Frequencies, reference delay in samples, fractional gain error.
    "60_hpf": ((60,), 0, 0),
    "500_ideal": ((500,), 0, 0),
    "500_anc": ((500,), 0, 0),
    "500_be": ((500,), 15, 0),
    "500_180": ((500,), 44, 0),
    "500_360": ((500,), 88, 0),
    "500_gain_only": ((500,), 0, 0.15),
    "500_delay_gain": ((500,), 5, 0.15),
    "520_detuned": ((520,), 0, 0),
    "500_1000_twotone": ((500, 1000), 44, 0),
    "60_zerophase": ((60,), 0, 0),
}


def generate_synthetic_speech(fs=FS, duration_sec=DURATION_SEC):
    """Six vowel-like syllables with integrated pitch and a 0.16 RMS level."""
    syllables = [
        (0.04, 0.34, 132, 148, 500, 1420, 2560, 0.95),
        (0.36, 0.68, 152, 138, 520, 1180, 2480, 1),
        (0.72, 1.02, 140, 162, 470, 1740, 2720, 0.90),
        (1.08, 1.38, 158, 144, 510, 1320, 2540, 0.98),
        (1.41, 1.70, 146, 134, 495, 1580, 2660, 0.92),
        (1.73, 1.96, 138, 122, 530, 1240, 2450, 0.85),
    ]
    t = np.arange(int(fs * duration_sec)) / fs
    x = np.zeros_like(t)
    increment = np.zeros_like(t)
    for start, end, p0, p1, *_ in syllables:
        idx = (t >= start) & (t <= end)
        f0 = p0 + (p1 - p0) * (t[idx] - start) / (end - start)
        increment[idx] = 2 * np.pi * f0 / fs
    phase = np.cumsum(increment)
    for start, end, p0, p1, f1, f2, f3, amp in syllables:
        idx = (t >= start) & (t <= end)
        u = (t[idx] - start) / (end - start)
        env = 0.25 * (1 - np.cos(np.pi * np.minimum(1, u / 0.14)))
        env *= 1 - np.cos(np.pi * np.minimum(1, (1 - u) / 0.18))
        voiced = np.zeros_like(u)
        for h in range(2, 23):
            fh = h * (p0 + (p1 - p0) * u)
            weight = np.exp(-0.5 * ((fh - f1) / 85) ** 2) + 0.62 * np.exp(
                -0.5 * ((fh - f2) / 145) ** 2
            )
            weight += 0.34 * np.exp(-0.5 * ((fh - f3) / 210) ** 2)
            voiced += (
                ((fh >= 280) & (fh <= 3450))
                * weight
                * np.sin(h * phase[idx] + h * 0.37)
                / h**0.35
            )
        x[idx] = amp * env * voiced * 0.35
    return normalize(x)


def normalize(x):
    rms = np.sqrt(np.mean(x * x)) if x.size else 0
    return x * (0.16 / rms) if rms else x


def load_speech_clip(path):
    if path is None:
        return generate_synthetic_speech(), FS
    rate, data = wavfile.read(path)
    unsigned = data.dtype == np.uint8
    data = data.astype(float)
    if unsigned:
        data -= 128
    if data.ndim == 2:
        data = data.mean(axis=1)
    if not len(data) or not np.isfinite(data).all():
        raise ValueError("WAV must contain finite samples")
    if rate != FS:
        data = signal.resample(data, max(1, round(len(data) * FS / rate)))
    return normalize(data), FS


def spectrum(x):
    """Welch power per bin, one-sided RMS. Short records use a zero-padded FFT."""
    m = min(len(x), NFFT)
    if not m:
        return np.fft.rfftfreq(NFFT, 1 / FS), np.zeros(NFFT // 2 + 1)
    f, p = signal.welch(
        x,
        fs=FS,
        window=signal.windows.hann(m, sym=False),
        nperseg=m,
        noverlap=m // 2,
        nfft=NFFT,
        detrend="constant",
        scaling="spectrum",
        return_onesided=True,
    )
    return f, np.sqrt(p)


def db(r):
    """Amplitude dB. A genuine zero has an infinite logarithm."""
    with np.errstate(divide="ignore"):
        return 20 * np.log10(r)


def rms_ratio(n, e):
    power = np.mean(n * n) if n.size else 0
    return np.sqrt(np.mean(e * e) / power) if power else None


def distortion(x, y):
    f, a = spectrum(x)
    _, b = spectrum(y)
    band = (f >= 250) & (f <= 3500)
    return dict(waveNrmse=rms_ratio(x, y - x), specNrmse=rms_ratio(a[band], b[band] - a[band]))


def design(f, q=10, order=4, fc=150):
    if f == 60:
        return signal.butter(order, fc, "high", fs=FS, output="sos")
    b, a = signal.iirnotch(500, q, fs=FS)
    return np.array([[*b, *a]])


def group_delay(sos, hz):
    """Group delay adds across SOS. Phase and delay are undefined at a null."""
    hz = np.atleast_1d(hz).astype(float)
    _, h = signal.sosfreqz(sos, worN=hz, fs=FS)
    valid = abs(h) > 1e-9
    gd = np.full(len(hz), np.nan)
    if valid.any():
        gd[valid] = sum(signal.group_delay((s[:3], s[3:]), w=hz[valid], fs=FS)[1] for s in sos)
    return gd


def impulse(sos):
    delta = np.zeros(FS // 2)
    delta[0] = 1
    h = signal.sosfilt(sos, delta)
    tail = np.abs(h[1:])
    above = np.flatnonzero(tail >= 0.01 * max(tail)) if max(tail) > 0 else []
    last = int(above[-1] + 1) if len(above) else 0
    return h, last


def analytical_anc_ratio(f, d, eps=0):
    return np.hypot(eps, 2 * np.sqrt(1 + eps) * np.sin(np.pi * f * np.asarray(d) / FS))


def residual(n, d, eps):
    lag = np.zeros_like(n)
    if d < len(n):
        lag[d:] = n[: len(n) - d]
    return n - (1 + eps) * lag


def noise_track(speech, freqs):
    k = np.arange(len(speech))
    n = sum(np.sin(2 * np.pi * f * k / FS) for f in freqs)
    start = STEADY_START if len(n) > STEADY_START else 0
    ratio = rms_ratio(n[start:], speech[start:])
    return n * (ratio if ratio is not None else 0)


def two_tone(n, e, freqs, d, eps, start, valid):
    """Simultaneous sine/cosine fit of input and residual, including phase."""
    k = np.arange(start, len(n))
    theo = np.array([analytical_anc_ratio(f, d, eps) for f in freqs])
    ratios = [None] * len(freqs)
    if valid:
        basis = np.column_stack(
            [fn(2 * np.pi * f * k / FS) for f in freqs for fn in (np.sin, np.cos)]
        )
        fit = np.linalg.lstsq(basis, np.column_stack([n[start:], e[start:]]), rcond=None)[0]
        amps = np.hypot(fit[::2], fit[1::2])
        ratios = amps[:, 1] / amps[:, 0]
    ratio = rms_ratio(n[start:], e[start:]) if valid else None
    tones = []
    for f, pred, est in zip(freqs, theo, ratios):
        phase = 360 * f * d / FS
        tones.append(
            dict(
                f=f,
                theoRatio=pred,
                empRatio=est,
                theoDb=db(pred),
                empDb=db(est) if est is not None else None,
                phaseDeg=phase,
                wrappedDeg=phase % 360,
                isAmplifying=bool(pred > 1),
            )
        )
    return dict(
        tones=tones,
        aggregateEmpRatio=ratio,
        aggregateTheoRatio=np.sqrt(np.mean(theo**2)),
        aggregateNrDb=-db(ratio) if ratio is not None else None,
    )


def phase_comparison(x, sos):
    """SciPy SOS odd-extension method, with explicit padding for short clips."""
    one = signal.sosfilt(sos, x)
    two = signal.sosfilt(sos, one)
    pad = min(3 * (2 * len(sos) + 1), len(x) - 1)
    zero = signal.sosfiltfilt(sos, x, padtype="odd", padlen=pad)
    interior = slice(STEADY_START, len(x) - STEADY_START)
    valid = len(x[interior]) >= int(np.ceil(FS / 60)) and np.any(x[interior])
    metrics = {}
    tracks = dict(causal1Pass=one, causal2Pass=two, zeroPhase=zero)
    for name, track in tracks.items():
        metrics[name] = (
            distortion(x[interior], track[interior])
            if valid
            else dict(waveNrmse=None, specNrmse=None)
        )
    return metrics, tracks


def experiment(s, freqs, d, eps, q=10, order=4, fc=150):
    n = noise_track(s, freqs)
    sos = design(freqs[0], q, order, fc)
    noisy = s + n
    lti, voice, tone = [signal.sosfilt(sos, x) for x in (noisy, s, n)]
    e = residual(n, d, eps)
    start = STEADY_START
    anc_start = max(d, start)
    cycle = int(np.ceil(FS / min(freqs)))
    valid = len(s) >= start + cycle and np.any(n[start:])
    valid_anc = valid and len(s) >= anc_start + cycle and np.any(n[anc_start:])
    ratio = rms_ratio(n[start:], tone[start:]) if valid else None
    anc = rms_ratio(n[anc_start:], e[anc_start:]) if valid_anc else None
    err = (
        distortion(s[start:], voice[start:]) if valid else dict(waveNrmse=None, specNrmse=None)
    )
    radius = max(abs(p) for row in sos for p in np.roots(row[3:]))
    _, last = impulse(sos)
    stats = dict(
        lti=dict(ratio=ratio, nrDb=-db(ratio) if valid else None, **err),
        anc=dict(empRatio=anc, nrDb=-db(anc) if valid_anc else None),
        maxPoleRadius=radius,
        settlingIndex=last,
        settlingMs=last * 1000 / FS,
        groupDelaySamples=dict(
            zip(("60", "150", "500", "1000"), group_delay(sos, [60, 150, 500, 1000]))
        ),
    )
    if len(freqs) > 1:
        stats["twoTone"] = two_tone(n, e, freqs, d, eps, anc_start, valid_anc)
    return stats, dict(clean=s, noisy=noisy, lti=lti, ltiSpeech=voice, anc=s + e)


def write_set(out, prefix, tracks):
    """One gain per comparison, so track switching preserves relative loudness."""
    peak = max(np.max(np.abs(track)) for track in tracks.values())
    gain = 0.92 / peak if peak > 1e-9 else 1.0
    hashes = {}
    for name, track in tracks.items():
        path = out / f"{prefix}_{name}.wav"
        pcm = np.int16(np.round(np.clip(track * gain, -1, 1) * 32767))
        wavfile.write(path, FS, pcm)
        hashes[name] = sha256(path.read_bytes()).hexdigest()
    return dict(gain=gain, peak=peak, sha256=hashes)


def delay_sweep():
    """Independent steady sine measurements for both trials and all four gains."""
    k = np.arange(2 * FS)
    grid = np.arange(151)
    rows = []
    for f in (60, 500):
        n = np.sin(2 * np.pi * f * k / FS)
        for eps in (-0.30, 0, 0.15, 0.30):
            measured = [
                rms_ratio(n[STEADY_START:], residual(n, d, eps)[STEADY_START:]) for d in grid
            ]
            predicted = analytical_anc_ratio(f, grid, eps)
            error = max(abs(predicted - measured))
            if error >= 0.0005:
                raise AssertionError(f"ANC sweep failed at {f} Hz, gain error {eps}: {error}")
            rows.append(dict(f=f, eps=eps, empirical=measured, maxError=error))
    return rows


BLUE, GOLD, GREEN, INK = "#205b91", "#ad5b12", "#157365", "#233950"


def finish(fig, out, name):
    fig.savefig(out / f"{name}.png", dpi=200, facecolor="white")
    plt.close(fig)


def make_figures(out, record, tracks, phase_tracks):
    """Generate every report illustration from the measured experiment."""
    plt.rcParams.update(
        {
            "font.size": 9,
            "axes.titlesize": 10,
            "axes.labelsize": 9,
            "axes.spines.top": False,
            "axes.spines.right": False,
            "axes.titlelocation": "left",
            "axes.labelcolor": INK,
            "text.color": INK,
        }
    )
    fig, ax = plt.subplots(figsize=(7.6, 2.6), layout="constrained")
    ax.set(xlim=(0, 1), ylim=(0, 1))
    ax.axis("off")

    def node(x, y, label):
        return ax.text(
            x,
            y,
            label,
            ha="center",
            va="center",
            bbox=dict(boxstyle="round,pad=0.45", edgecolor="#8ca3b4", facecolor="#f0f5f8"),
        )

    speech = node(0.10, 0.78, "Speech  s[k]")
    noise = node(0.10, 0.37, "Noise  n[k]")
    mix = node(0.35, 0.65, "x[k] = s[k] + n[k]")
    filt = node(0.64, 0.80, "Causal filter  H(z)")
    out_lti = node(0.91, 0.80, "Filtered mix")
    subtract = node(0.64, 0.36, "Subtract")
    out_anc = node(0.89, 0.36, "Speech + residual")
    reference = node(0.35, 0.14, "Reference gain + delay")
    for start, end in [
        (speech, mix),
        (noise, mix),
        (mix, filt),
        (filt, out_lti),
        (mix, subtract),
        (subtract, out_anc),
        (noise, reference),
        (reference, subtract),
    ]:
        ax.annotate(
            "",
            xy=end.get_position(),
            xytext=start.get_position(),
            arrowprops=dict(
                arrowstyle="-|>",
                color=INK,
                lw=1.3,
                patchA=start.get_bbox_patch(),
                patchB=end.get_bbox_patch(),
            ),
        )
    finish(fig, out, "fig1_flow")

    fig, axes = plt.subplots(4, 2, figsize=(7.6, 7.3), layout="constrained")
    hz = np.unique(np.r_[np.arange(15.0, 1201.0, 1), 60, 150, 500])
    for row, f in enumerate((60, 500)):
        sos = design(f)
        _, h = signal.sosfreqz(sos, worN=hz, fs=FS)
        a, phase_ax, b, c = axes[:, row]
        title = "150 Hz high-pass" if f == 60 else "500 Hz notch"
        a.plot(hz, np.maximum(db(abs(h)), -65), color=BLUE)
        a.set(title=title, xlabel="Frequency (Hz)", ylabel="Magnitude (dB)", ylim=(-68, 4))
        b.plot(hz, group_delay(sos, hz), color=GREEN)
        b.set(title="Group delay", xlabel="Frequency (Hz)", ylabel="Samples")
        phases = np.angle(h, deg=True)
        phases[abs(h) <= 1e-9] = np.nan
        phases[1:][abs(np.diff(phases)) > 180] = np.nan
        phase_ax.plot(hz, phases, color=GOLD)
        phase_ax.set(xlabel="Frequency (Hz)", ylabel="Phase (degrees)")
        t = np.linspace(0, 2 * np.pi, 361)
        c.plot(np.cos(t), np.sin(t), color="#9daab4", lw=0.9)
        z, p, _ = signal.sos2zpk(sos)
        c.scatter(z.real, z.imag, s=60, facecolors="none", edgecolors=GREEN, linewidth=1.5)
        c.scatter(p.real, p.imag, s=38, marker="x", color=BLUE)
        # Zoom near z=1 to resolve neighboring poles and unit-circle zeros.
        c.set(
            title="Poles ×   /   zeros ○",
            xlabel="Re z",
            ylabel="Im z",
            xlim=(0.968, 1.009),
            ylim=(-0.091, 0.091),
        )
        c.text(
            0.03,
            0.04,
            "z = 1 (×4)" if f == 60 else "conjugate pair",
            transform=c.transAxes,
            fontsize=8,
        )
        for ax in (a, phase_ax, b, c):
            ax.grid(alpha=0.18)
        full = c.inset_axes([0.06, 0.44, 0.28, 0.50])
        full.plot(np.cos(t), np.sin(t), color="#8e9eab", lw=0.7)
        full.plot(z.real, z.imag, "o", ms=4, mfc="none", color=GREEN)
        full.plot(p.real, p.imag, "x", ms=3, color=BLUE)
        full.set(aspect="equal", xlim=(-1.2, 1.2), ylim=(-1.2, 1.2), xticks=[], yticks=[])
    finish(fig, out, "fig2_response")

    fig, axes = plt.subplots(2, 2, figsize=(7.8, 4.4), sharex="col", layout="constrained")
    for col, id_ in enumerate(("60_hpf", "500_ideal")):
        tr = tracks[id_]
        st = STEADY_START if len(tr["clean"]) > STEADY_START else 0
        curves = {n: spectrum(tr[n][st:])[1] for n in ("clean", "noisy", "lti", "ltiSpeech")}
        f = np.fft.rfftfreq(NFFT, 1 / FS)
        for name, color, style, label in [
            ("noisy", GOLD, "-", "Noisy"),
            ("lti", BLUE, "-", "LTI mix"),
            ("clean", GREEN, "--", "Ideal ANC"),
        ]:
            axes[0, col].plot(
                f, np.maximum(-110, db(curves[name])), style, color=color, lw=1, label=label
            )
        ax = axes[1, col]
        clean, voice = (np.maximum(-110, db(curves[n])) for n in ("clean", "ltiSpeech"))
        ax.fill_between(
            f, voice, clean, where=clean > voice, color="#f0c791", label="Speech loss"
        )
        ax.plot(f, clean, "--", lw=1, color=GREEN, label="Clean")
        ax.plot(f, voice, color=BLUE, lw=1, label="Filtered speech")
        axes[0, col].set_title("60 Hz interference" if not col else "500 Hz interference")
        for a in axes[:, col]:
            a.set(xlim=(0, 1100), ylim=(-83, -11), ylabel="RMS dBFS")
            a.grid(alpha=0.18)
        ax.set_xlabel("Frequency (Hz)")
    for a in axes[:, 0]:
        a.legend(
            loc="lower left",
            ncol=3,
            bbox_to_anchor=(0, 1.01),
            fontsize=7,
            frameon=False,
            borderaxespad=0,
            handlelength=1,
        )
    axes[0, 0].set_title("60 Hz interference", pad=20)
    finish(fig, out, "fig3_spectra")

    fig, (a, b) = plt.subplots(
        1, 2, figsize=(7.7, 2.9), layout="constrained", width_ratios=(1.35, 1)
    )
    d = np.arange(151)
    for f, color in [(60, GREEN), (500, BLUE)]:
        row = next(r for r in record["sweep"] if r["f"] == f and r["eps"] == 0)
        a.plot(d, analytical_anc_ratio(f, d), color=color, label=f"{f} Hz theory")
        a.scatter(d[::8], row["empirical"][::8], s=17, facecolors="white", edgecolors=color)
    a.axhline(1, color=INK, ls=":", lw=1)
    a.set(
        xlabel="Reference lag (samples)",
        ylabel="Residual / input RMS",
        title="Measured points on theory",
    )
    a.legend(loc="upper center", bbox_to_anchor=(0.5, -0.25), ncol=2, frameon=False)
    phase = 2 * np.pi * 500 * 44 / FS
    ref = np.exp(-1j * phase)
    for end, start, color in [
        (1 + 0j, 0j, GREEN),
        (ref, 0j, BLUE),
        (1 + 0.12j, ref + 0.12j, GOLD),
    ]:
        b.annotate(
            "",
            xy=(end.real, end.imag),
            xytext=(start.real, start.imag),
            arrowprops=dict(arrowstyle="-|>", lw=2, color=color),
        )
    circle = np.exp(1j * np.linspace(0, 2 * np.pi, 361))
    b.plot(circle.real, circle.imag, ":", color="#99a8b3")
    b.text(-0.98, -0.22, "Reference", color=BLUE)
    b.text(0.65, -0.22, "Input", color=GREEN)
    b.text(0, 0.26, "Residual ≈ 2", color=GOLD, ha="center")
    b.set(
        title="500 Hz at 44 samples",
        xlabel="Real",
        ylabel="Imaginary",
        aspect="equal",
        xlim=(-1.25, 1.25),
        ylim=(-1.1, 1.1),
    )
    finish(fig, out, "fig4_delay")

    fig, axes = plt.subplots(1, 3, figsize=(8, 2.8), layout="constrained")
    errors = np.linspace(-0.30, 0.30, 121)
    for d, style in [(0, "-"), (5, "--"), (15, ":")]:
        axes[0].plot(errors * 100, analytical_anc_ratio(500, d, errors), style, label=f"d={d}")
    axes[0].set(title="Gain sensitivity", xlabel="Gain error (%)", ylabel="Residual / input")
    rows = record["qSweep"]
    axes[1].plot(
        [r["q"] for r in rows],
        [100 * r["specNrmse"] if r["specNrmse"] is not None else np.nan for r in rows],
        "o-",
        color=BLUE,
    )
    axes[1].set(title="Speech-band error", xlabel="Notch Q", ylabel="Spectral NRMSE (%)")
    for q, style, color in [(4, ":", GOLD), (10, "-", BLUE), (20, "--", GREEN)]:
        h, _ = impulse(design(500, q))
        # Bin maxima retain the oscillatory tail's peaks at print resolution.
        peaks = abs(h[1:4001]).reshape(-1, 40).max(axis=1)
        axes[2].plot(
            np.arange(1, len(peaks) + 1) * 40 * 1000 / FS,
            db(peaks / max(abs(h[1:]))),
            style,
            color=color,
            label=f"Q={q}",
        )
    axes[2].axhline(-40, color=INK, lw=0.9)
    axes[2].set(
        title="Impulse tail after h[0]",
        xlabel="Time (ms)",
        ylabel="Peak-relative dB",
        ylim=(-66, 2),
    )
    for ax in (axes[0], axes[2]):
        ax.legend(
            loc="upper center",
            bbox_to_anchor=(0.5, -0.28),
            ncol=3,
            fontsize=7,
            frameon=False,
            handlelength=1,
        )
    finish(fig, out, "fig5_tradeoffs")

    fig, (a, b) = plt.subplots(1, 2, figsize=(7.6, 2.8), layout="constrained")
    hz = np.linspace(0, 2100, 1500)
    a.plot(hz, analytical_anc_ratio(hz, 44), color=BLUE)
    tones = record["presets"]["500_1000_twotone"]["twoTone"]["tones"]
    for row, color in zip(tones, (GOLD, GREEN)):
        a.plot(row["f"], row["theoRatio"], "o", color=color)
    a.set(title="44-sample reference comb", xlabel="Frequency (Hz)", ylabel="Residual / input")
    x = np.arange(2)
    b.bar(x - 0.16, [r["theoRatio"] for r in tones], 0.32, label="Theory", color=BLUE)
    b.bar(
        x + 0.16,
        [r["empRatio"] if r["empRatio"] is not None else np.nan for r in tones],
        0.32,
        label="Joint sine fit",
        color=GOLD,
    )
    b.set(
        title="Components of the same signal",
        xticks=x,
        xticklabels=["500 Hz", "1000 Hz"],
        ylabel="Amplitude ratio",
    )
    b.legend(loc="upper center", bbox_to_anchor=(0.5, -0.15), ncol=2, frameon=False)
    finish(fig, out, "fig6_comb")

    fig, (a, b) = plt.subplots(1, 2, figsize=(7.6, 2.9), layout="constrained")
    clean = tracks["60_hpf"]["clean"]
    start = min(round(0.44 * FS), max(0, len(clean) - 400))
    sample = slice(start, min(start + 400, len(clean)))
    time = np.arange(sample.start, sample.stop) * 1000 / FS
    for sig, label, style, color in [
        (clean, "Clean", "-", INK),
        (phase_tracks["causal2Pass"], "Causal ×2", "--", GOLD),
        (phase_tracks["zeroPhase"], "Zero phase", ":", GREEN),
    ]:
        a.plot(time, sig[sample], style, color=color, lw=1.4, label=label)
    a.set(title="Filtered speech excerpt", xlabel="Time (ms)", ylabel="Amplitude")
    a.legend(loc="upper center", bbox_to_anchor=(0.5, -0.25), ncol=3, frameon=False, fontsize=7)
    hz = np.linspace(30, 1500, 500)
    _, h = signal.sosfreqz(design(60), worN=hz, fs=FS)
    for phase, label, style, color in [
        (np.angle(h), "Causal ×1", "-", BLUE),
        (np.angle(h * h), "Causal ×2", "--", GOLD),
        (np.zeros_like(hz), "Zero phase", ":", GREEN),
    ]:
        angle = np.rad2deg(phase)
        angle[1:][abs(np.diff(angle)) > 180] = np.nan
        b.plot(hz, angle, style, color=color, label=label)
    b.set(title="Transfer phase", xlabel="Frequency (Hz)", ylabel="Degrees")
    b.legend(loc="upper center", bbox_to_anchor=(0.5, -0.25), ncol=3, frameon=False, fontsize=7)
    finish(fig, out, "fig7_phase")


def json_safe(value):
    # Standard JSON has no infinities. Exact-zero attenuation is tagged.
    if isinstance(value, dict):
        return {k: json_safe(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [json_safe(v) for v in value]
    if isinstance(value, (float, np.floating)) and not np.isfinite(value):
        return None if np.isnan(value) else ("Infinity" if value > 0 else "-Infinity")
    return value


def run(s, out):
    out.mkdir(parents=True, exist_ok=True)
    record = dict(
        fs=FS, steadyStart=STEADY_START, presets={}, trialWavs={}, qSweep=[], hpfSweep=[]
    )
    tracks = {}
    for id_, (freqs, d, eps) in PRESETS.items():
        stats, tr = experiment(s, freqs, d, eps)
        stats["wav"] = write_set(out, id_, tr)
        record["presets"][id_] = stats
        tracks[id_] = tr
    stats, extra = experiment(s, (60,), 123, 0)
    record["anc60d123"] = stats["anc"]
    # Historical trial groups include multiple ANC lags. Their gain follows
    # their own largest peak. The five-file preset sets match the browser.
    for f, id_, delays, filter_name in [
        (60, "60_hpf", [123], "hpf"),
        (500, "500_ideal", [15, 44], "notch"),
    ]:
        tr = tracks[id_]
        group = {
            "clean": s,
            "noisy": tr["noisy"],
            "lti_" + filter_name: tr["lti"],
            "lti_speech": tr["ltiSpeech"],
            "anc_ideal": tr["anc"],
        }
        for d in delays:
            group[f"anc_d{d}"] = (
                extra["anc"] if f == 60 else tracks["500_be" if d == 15 else "500_180"]["anc"]
            )
        record["trialWavs"][str(f)] = write_set(out, f"audio_{f}hz", group)
    for q in [2, 4, 5, 10, 15, 20, 30]:
        stats, _ = experiment(s, (500,), 0, 0, q=q)
        record["qSweep"].append(
            dict(q=q, bw=500 / q, settlingMs=stats["settlingMs"], **stats["lti"])
        )
    for order, fc in [(2, 120), (2, 150), (4, 120), (4, 150), (4, 200), (6, 150)]:
        stats, _ = experiment(s, (60,), 0, 0, order=order, fc=fc)
        record["hpfSweep"].append(dict(order=order, fc=fc, **stats["lti"]))
    record["zeroPhase"], phase_tracks = phase_comparison(s, design(60))
    record["sweep"] = delay_sweep()
    record["sweepMaxError"] = max(r["maxError"] for r in record["sweep"])
    probe_hz = np.array([60.0, 150.0, 400.0, 600.0, 1000.0])
    step = 0.001
    gd_errors = {}
    for f in (60, 500):
        sos = design(f)
        _, left = signal.sosfreqz(sos, worN=probe_hz - step, fs=FS)
        _, right = signal.sosfreqz(sos, worN=probe_hz + step, fs=FS)
        slope = -np.angle(right / left) / (4 * np.pi * step / FS)
        gd_errors[str(f)] = max(abs(slope - group_delay(sos, probe_hz)))
    two = record["presets"]["500_1000_twotone"]["twoTone"]["tones"]
    fit_error = max(
        (abs(t["empRatio"] - t["theoRatio"]) for t in two if t["empRatio"] is not None),
        default=None,
    )
    _, response = signal.sosfreqz(design(60), worN=2048)
    mag_error = np.max(abs(abs(response**2) - abs(response) ** 2))
    record["checks"] = dict(
        groupDelayFiniteDifferenceErrors=gd_errors,
        twoToneFitMaxError=fit_error,
        matchedTwoPassMagnitudeError=mag_error,
    )
    if max(gd_errors.values()) >= 0.1 or mag_error > 1e-12:
        raise AssertionError("Group delay or matched-magnitude proof failed")
    if fit_error is not None and fit_error >= 0.0005:
        raise AssertionError("Two-tone fit failed")
    if any(v["maxPoleRadius"] >= 1 for v in record["presets"].values()):
        raise AssertionError("Unstable filter")
    make_figures(out, record, tracks, phase_tracks)
    return json_safe(record)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wav", nargs="?", type=Path)
    parser.add_argument("--verify-json", type=Path, metavar="PATH")
    parser.add_argument("--output-dir", type=Path, default=Path("outputs"))
    args = parser.parse_args()
    s, _ = load_speech_clip(args.wav)
    result = run(s, args.output_dir)
    if args.verify_json:
        args.verify_json.parent.mkdir(parents=True, exist_ok=True)
        args.verify_json.write_text(
            json.dumps(result, indent=2, allow_nan=False), encoding="utf-8"
        )

    def number(value, scale=1):
        return "n/a" if value is None else f"{float(value) * scale:.5g}"

    print("Preset              LTI NR/dB   Wave/%    Spec/%   ANC ratio   WAV gain")
    for key, stats in result["presets"].items():
        lti = stats["lti"]
        print(
            f"{key:18s} {number(lti['nrDb']):>9} {number(lti['waveNrmse'], 100):>8} "
            f"{number(lti['specNrmse'], 100):>9} {number(stats['anc']['empRatio']):>11} "
            f"{number(stats['wav']['gain']):>10}"
        )
    print("Notch Q   Width/Hz   Spec/%   Ring/ms")
    for row in result["qSweep"]:
        print(
            f"{row['q']:7d} {row['bw']:10.2f} {number(row['specNrmse'], 100):>8} "
            f"{row['settlingMs']:9.2f}"
        )
    print("HPF order   Cutoff/Hz   NR/dB   Wave/%")
    for row in result["hpfSweep"]:
        print(
            f"{row['order']:9d} {row['fc']:11d} {number(row['nrDb']):>8} "
            f"{number(row['waveNrmse'], 100):>8}"
        )
    print(
        f"Sweep max absolute error {result['sweepMaxError']:.3g}; figures and WAVs in {args.output_dir}"
    )


if __name__ == "__main__":
    main()
