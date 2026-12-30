#!/usr/bin/env python3
"""Generate restrained, velvet-soft dictation cue sounds for Quill."""

import math
import os
import struct
import wave

SAMPLE_RATE = 24_000


def render_cue(
    duration_ms: float,
    freq_start: float,
    freq_end: float,
    peak_dbfs: float,
    attack_ms: float,
    decay_tau_ms: float,
    fifth_gain: float,
) -> list[int]:
    count = int(SAMPLE_RATE * duration_ms / 1_000.0)
    attack_samples = max(1, int(SAMPLE_RATE * attack_ms / 1_000.0))
    release_samples = max(1, int(SAMPLE_RATE * 14.0 / 1_000.0))
    tau = decay_tau_ms / 1_000.0
    amp = 10.0 ** (peak_dbfs / 20.0)

    samples: list[float] = []
    phase = 0.0
    phase_harm = 0.0
    for i in range(count):
        t = i / SAMPLE_RATE
        u = i / max(1, count - 1)
        glide = u * u * (3.0 - 2.0 * u)
        freq = freq_start + (freq_end - freq_start) * glide
        phase += 2.0 * math.pi * freq / SAMPLE_RATE
        phase_harm += 2.0 * math.pi * (freq * 1.5) / SAMPLE_RATE

        if i < attack_samples:
            env = 0.5 * (1.0 - math.cos(math.pi * i / attack_samples))
        else:
            env = math.exp(-(t - attack_ms / 1_000.0) / tau)

        tail = count - 1 - i
        if tail < release_samples:
            env *= 0.5 * (1.0 - math.cos(math.pi * tail / release_samples))

        wave_val = math.sin(phase) + fifth_gain * math.sin(phase_harm) * math.exp(-t / (tau * 0.65))
        samples.append(wave_val * env)

    peak = max(abs(s) for s in samples) or 1.0
    scale = (amp / peak) * 32_767.0
    return [max(-32_768, min(32_767, int(round(s * scale)))) for s in samples]


def render_warning_cue() -> list[int]:
    # Gentle two-beat descending marimba alert (F5 -> D5) for insertion failure.
    first = render_cue(
        duration_ms=82.0,
        freq_start=698.46,
        freq_end=690.0,
        peak_dbfs=-11.5,
        attack_ms=4.5,
        decay_tau_ms=30.0,
        fifth_gain=0.16,
    )
    gap = [0] * int(SAMPLE_RATE * 48.0 / 1_000.0)
    second = render_cue(
        duration_ms=135.0,
        freq_start=587.33,
        freq_end=580.0,
        peak_dbfs=-12.0,
        attack_ms=4.5,
        decay_tau_ms=48.0,
        fifth_gain=0.14,
    )
    return first + gap + second


def render_copy_cue() -> list[int]:
    # Crisp ascending two-note confirmation chime (G5 -> C6) for clipboard copy.
    first = render_cue(
        duration_ms=48.0,
        freq_start=783.99,
        freq_end=800.0,
        peak_dbfs=-14.5,
        attack_ms=3.5,
        decay_tau_ms=18.0,
        fifth_gain=0.10,
    )
    gap = [0] * int(SAMPLE_RATE * 20.0 / 1_000.0)
    second = render_cue(
        duration_ms=92.0,
        freq_start=1046.50,
        freq_end=1052.0,
        peak_dbfs=-13.0,
        attack_ms=4.0,
        decay_tau_ms=32.0,
        fifth_gain=0.12,
    )
    return first + gap + second


def write_wav(path: str, pcm: list[int]) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with wave.open(path, "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(SAMPLE_RATE)
        wf.writeframes(struct.pack(f"<{len(pcm)}h", *pcm))


def main() -> None:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(root, "Sources", "QuillApp", "Resources", "sounds")

    # Warm ascending fourth droplet: C5 -> F5 with subtle fifth shimmer.
    start_pcm = render_cue(
        duration_ms=108.0,
        freq_start=523.25,
        freq_end=698.46,
        peak_dbfs=-14.0,
        attack_ms=7.0,
        decay_tau_ms=36.0,
        fifth_gain=0.14,
    )
    # Soft descending fourth tap: E5 -> B4, drier decay for clean closure.
    stop_pcm = render_cue(
        duration_ms=96.0,
        freq_start=659.25,
        freq_end=493.88,
        peak_dbfs=-15.5,
        attack_ms=5.5,
        decay_tau_ms=28.0,
        fifth_gain=0.08,
    )

    warning_pcm = render_warning_cue()
    copy_pcm = render_copy_cue()

    write_wav(os.path.join(out_dir, "cue-start.wav"), start_pcm)
    write_wav(os.path.join(out_dir, "cue-stop.wav"), stop_pcm)
    write_wav(os.path.join(out_dir, "cue-warning.wav"), warning_pcm)
    write_wav(os.path.join(out_dir, "cue-copy.wav"), copy_pcm)
    for name in ("cue-start.wav", "cue-stop.wav", "cue-warning.wav", "cue-copy.wav"):
        full = os.path.join(out_dir, name)
        print(f"{name}: {os.path.getsize(full)} bytes")


if __name__ == "__main__":
    main()
