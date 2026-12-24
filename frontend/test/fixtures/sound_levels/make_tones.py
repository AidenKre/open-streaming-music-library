#!/usr/bin/env python3
"""Writes tones.json: test tones and the levels of their 16 bands.

Every source of sound levels is tested against it. The levels are computed
here from the definition in lib/models/sound_bands.dart, with nothing shared
with the app. Run `python3 make_tones.py` from this folder after a change of
that definition; the tests only read the JSON.

A tone lists its channels, and each channel the sines added up in it: `hz` and
`amplitude`, where 1 is full scale. Every level holds for any window inside the
tone, wherever in the wave it starts, to within `allowedDifference`.
"""

import cmath
import json
import math

EDGES_HZ = [
    int(edge)
    for edge in "40 58 85 123 179 260 378 550 800 1163 1692 2460 3578 5203 7566 11002 16000".split()
]
QUIETEST_DECIBELS = -60
ALLOWED_DIFFERENCE = 0.02
FRAMES = {44100: 4096, 48000: 4096, 96000: 8192}


def sine(hz, amplitude=1.0):
    return {"hz": hz, "amplitude": amplitude}


TONES = [
    ("silence", 44100, [[]]),
    ("1 kHz at full scale", 44100, [[sine(1000)]]),
    ("1 kHz, 30 dB down", 44100, [[sine(1000, 0.0316228)]]),
    ("1 kHz, 70 dB down", 44100, [[sine(1000, 0.000316228)]]),
    ("1 kHz in the left channel alone", 44100, [[sine(1000)], []]),
    ("1 kHz with the channels in opposite phase", 44100, [[sine(1000)], [sine(1000, -1.0)]]),
    ("150 Hz and 6 kHz together", 48000, [[sine(150, 0.5), sine(6000, 0.05)]]),
    ("9 kHz at a rate of 96 kHz", 96000, [[sine(9000, 0.1)]]),
    ("18 kHz, above the highest band", 48000, [[sine(18000)]]),
]


def transform(values):
    count = len(values)
    if count == 1:
        return values
    even, odd = transform(values[::2]), transform(values[1::2])
    turned = [cmath.exp(-2j * math.pi * k / count) * odd[k] for k in range(count // 2)]
    return [e + t for e, t in zip(even, turned)] + [e - t for e, t in zip(even, turned)]


def band_powers(sines, rate, start):
    frames = FRAMES[rate]
    hann = [0.5 - 0.5 * math.cos(2 * math.pi * n / frames) for n in range(frames)]
    window = [
        weight * sum(s["amplitude"] * math.sin(2 * math.pi * s["hz"] * (n + start) / rate) for s in sines)
        for n, weight in enumerate(hann)
    ]
    bins = transform(window)
    scale = 4 / (frames * sum(weight * weight for weight in hann))
    return [
        scale * sum(abs(bins[k]) ** 2 for k in range(frames // 2) if low <= k * rate / frames < high)
        for low, high in zip(EDGES_HZ, EDGES_HZ[1:])
    ]


def level(power):
    if power <= 0:
        return 0.0
    return min(1.0, max(0.0, 1 - 10 * math.log10(power) / QUIETEST_DECIBELS))


def levels(channels, rate, start):
    powers = [band_powers(sines, rate, start) for sines in channels]
    return [level(sum(band) / len(channels)) for band in zip(*powers)]


def main():
    tones = []
    for name, rate, channels in TONES:
        windows = [levels(channels, rate, start) for start in range(0, 200, 23)]
        middle = [(min(band) + max(band)) / 2 for band in zip(*windows)]
        spread = max(max(band) - min(band) for band in zip(*windows))
        assert spread < ALLOWED_DIFFERENCE, f"{name} depends on where the window starts: {spread}"
        tones.append(
            {
                "name": name,
                "sampleRate": rate,
                "windowFrames": FRAMES[rate],
                "channels": channels,
                "levels": [round(value, 3) for value in middle],
            }
        )
    with open("tones.json", "w", encoding="utf-8") as file:
        json.dump(
            {"edgesHz": EDGES_HZ, "allowedDifference": ALLOWED_DIFFERENCE, "tones": tones},
            file,
            indent=1,
        )
        file.write("\n")


if __name__ == "__main__":
    main()
