#!/usr/bin/env python3
"""
Finds sustain loop points for a MusyngKite soundfont instrument that has none published, so a held note
loops its steady middle instead of stopping when the 3-second sample runs out.

For each note it takes a point early in the sustain and searches late in the sample for the spot whose
waveform matches it best (normalized cross-correlation around both points), so the jump back is smooth.
Output is the published loop data's format: {"C4": [startSample, endSample], ...} at 44.1 kHz.

    cd mac/Packages/LumoraAudio
    python3 Scripts/soundfont-loops.py string_ensemble_1 > Sources/LumoraAudio/Resources/string_ensemble_1-loop.json

Needs numpy and ffmpeg. Prints each note's match score to stderr (1.0 is a perfect match).
"""
import base64
import json
import re
import subprocess
import sys
import urllib.request

import numpy as np

SR = 44100
URL = "https://gleitz.github.io/midi-js-soundfonts/MusyngKite/{}-mp3.js"
START = (1.0, 1.5)  # where the loop may start (s): past the attack, into the steady part
END = (2.3, 2.95)  # where it may end (s): as late as possible, short of the sample's tail
WINDOW = 1024  # samples compared around each point: the shape right at the join is what must match


def decode(mp3: bytes) -> np.ndarray:
    raw = subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-i", "pipe:0", "-f", "f32le", "-ac", "1", "-ar", str(SR), "pipe:1"],
        input=mp3,
        capture_output=True,
        check=True,
    ).stdout
    return np.frombuffer(raw, dtype=np.float32).astype(np.float64)


def correlate(signal: np.ndarray, ref: np.ndarray) -> np.ndarray:
    """np.correlate(signal, ref, "valid"), through the FFT: the same numbers, thousands of times faster."""
    n = len(signal) + len(ref) - 1
    size = 1 << (n - 1).bit_length()
    full = np.fft.irfft(np.fft.rfft(signal, size) * np.conj(np.fft.rfft(ref, size)), size)
    return full[: len(signal) - len(ref) + 1]


def best_loop(x: np.ndarray) -> tuple[int, int, float]:
    half = WINDOW // 2
    lo, hi = int(END[0] * SR), min(int(END[1] * SR), len(x) - half - 1)
    late = x[lo - half : hi + half]
    energy = np.convolve(late * late, np.ones(WINDOW), "valid")  # energy of each window in the late part
    best = (0, 0, -1.0)
    # Candidate starts: upward zero crossings in the start range, up to about 120 of them spread out.
    s0, s1 = int(START[0] * SR), int(START[1] * SR)
    crossings = np.where((x[s0:s1 - 1] <= 0) & (x[s0 + 1 : s1] > 0))[0] + s0 + 1
    for p in crossings[:: max(1, len(crossings) // 120)]:
        ref = x[p - half : p + half]
        ref_energy = float(ref @ ref)
        if ref_energy == 0:
            continue
        corr = correlate(late, ref)
        score = corr / np.sqrt(energy * ref_energy + 1e-12)
        # Prefer a loop end at the same level as the start, so the loop doesn't pulse.
        level = np.sqrt(energy / ref_energy)
        score = score - 0.5 * np.abs(np.log(np.maximum(level, 1e-6)))
        i = int(np.argmax(score))
        if score[i] > best[2]:
            best = (int(p), lo + i, float(score[i]))
    return best


def main(instrument: str):
    js = urllib.request.urlopen(URL.format(instrument)).read().decode()
    notes = re.findall(r'"([A-G]b?\d)":\s*"data:audio/mp3;base64,([^"]+)"', js)
    loops = {}
    for name, data in notes:
        start, end, score = best_loop(decode(base64.b64decode(data)))
        loops[name] = [start, end]
        print(f"{name:4} {start / SR:.3f}s-{end / SR:.3f}s match {score:.3f}", file=sys.stderr)
    json.dump(loops, sys.stdout, separators=(",", ":"))


if __name__ == "__main__":
    main(sys.argv[1])
