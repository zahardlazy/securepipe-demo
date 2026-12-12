"""Sound effects for the demo video, no music and no voice.

    python sfx.py events.json out.wav

events.json comes from record.js: {"seconds": video length, "events": [[second, kind], ...]}, written by the
stage and the runner at the moment each thing happened, so every sound lands on its action. Every sound is
synthesised here (no sample files, nothing to license) and has its own fixed peak level, so the mix is the same
each time. See STYLE.md for which action gets which sound, and why.
"""
import json
import sys
import wave

import numpy as np

SR = 44100
rng = np.random.default_rng(7)


def t_(dur):
    return np.arange(int(SR * dur)) / SR


def env(n, attack, decay):
    x = np.arange(n) / SR
    return np.minimum(1, x / max(attack, 1e-4)) * np.exp(-x / decay)


def lowpass(x, cut, order=3):
    """low-pass made of `order` one-pole stages (6 dB per octave each); cut may be an array (a sweep)"""
    cut = np.broadcast_to(np.asarray(cut, float), x.shape)
    a = 1 - np.exp(-2 * np.pi * cut / SR)
    for _ in range(order):
        y, s = np.empty_like(x), 0.0
        for i in range(x.size):
            s += a[i] * (x[i] - s)
            y[i] = s
        x = y
    return x


def band(x, lo, hi):
    """band-pass in the spectrum, 24 dB per octave on both sides"""
    f = np.fft.rfftfreq(x.size, 1 / SR)
    f[0] = 1
    return np.fft.irfft(np.fft.rfft(x) / (1 + (lo / f) ** 4) / (1 + (f / hi) ** 4), x.size)


def peak(x, level):
    m = np.abs(x).max()
    return x * (level / m) if m else x


def sine(f, dur):
    f = np.broadcast_to(np.asarray(f, float), t_(dur).shape)
    return np.sin(2 * np.pi * np.cumsum(f) / SR)


# ---- typing: a mechanical keyboard, "clack": a sharp tick, the plastic case ringing at a few pitches and a
# small thud as the key bottoms out; then the softer, higher release. Every key a little different.
def stroke(base, level, thud_f):
    n = int(SR * 0.05)
    x = np.arange(n) / SR
    modes = [(base * (1 + 0.08 * rng.standard_normal()), 0.011, 1.0), (base * 1.62 * (1 + 0.05 * rng.standard_normal()), 0.007, 0.6),
             (base * 2.45 * (1 + 0.05 * rng.standard_normal()), 0.004, 0.35)]
    ring = sum(a * np.sin(2 * np.pi * f * x + rng.random() * 6.28) * np.exp(-x / d) for f, d, a in modes)
    tick = band(rng.standard_normal(n), 2500, 9000) * env(n, 0.0002, 0.0012) * 1.4
    thud = np.sin(2 * np.pi * thud_f * x) * env(n, 0.0008, 0.006) * 0.7
    return peak(ring + tick + thud, level)


def key():
    down = stroke(1500 + rng.random() * 500, 0.24 * (0.8 + 0.4 * rng.random()), 160 + rng.random() * 40)
    up = stroke(2000 + rng.random() * 600, 0.08, 220)
    out = np.zeros(int(SR * 0.17))
    out[:down.size] += down
    i = int(SR * (0.07 + 0.04 * rng.random()))
    out[i:i + up.size] += up
    return out


def enter():  # a bigger key: lower, heavier
    down = stroke(1050, 0.34, 110)
    up = stroke(1500, 0.12, 160)
    out = np.zeros(int(SR * 0.2))
    out[:down.size] += down
    i = int(SR * 0.1)
    out[i:i + up.size] += up
    return out


def human(events):
    """The runner types 28 characters a second; a person types 8 to 11, unevenly. Keys closer than 0.2 s form
    one burst of typing; the burst gets strokes at a human pace over the same time, so sound and text agree."""
    keys = sorted(t for t, k in events if k == "key")
    rest = [e for e in events if e[1] != "key"]
    bursts, out = [], []
    for t in keys:
        if bursts and t - bursts[-1][1] < 0.2:
            bursts[-1][1] = t
        else:
            bursts.append([t, t])
    for a, b in bursts:
        t = a
        while t <= b + 0.02:
            out.append([t, "key"])
            t += float(np.clip(rng.lognormal(np.log(0.105), 0.25), 0.075, 0.17))
    return sorted(rest + out)


# ---- mouse: two sharp, high ticks (press and release); nothing like a key
def click():
    def tick(level):
        n = int(SR * 0.02)
        return (band(rng.standard_normal(n), 3000, 9000) * env(n, 0.0002, 0.0018)
                + np.sin(2 * np.pi * 2600 * np.arange(n) / SR) * env(n, 0.0002, 0.003) * 0.35) * level
    out = np.zeros(int(SR * 0.12))
    a, b = tick(1.0), tick(0.55)
    out[:a.size] += a
    out[int(SR * 0.075):int(SR * 0.075) + b.size] += b
    return peak(out, 0.46)


# ---- zoom: air that rises (in) or falls (out)
def whoosh(dur, lo, hi, rise=True):
    x = np.linspace(0, 1, int(SR * dur))
    shape = np.sin(np.pi * x) ** 1.5
    sweep = lo + (hi - lo) * (x if rise else 1 - x)
    air = lowpass(rng.standard_normal(x.size), sweep) * shape
    hum = sine((260 + 260 * x) if rise else (480 - 220 * x), dur) * shape * 0.12
    return air + hum * np.abs(air).max()


def zoomin():
    return peak(whoosh(0.7, 300, 4200, True), 0.30)


def zoomout():
    return peak(whoosh(0.5, 300, 3000, False), 0.20)


# ---- the frame around what to look at, the yellow line mark: a soft pop
def pop():
    n = int(SR * 0.12)
    return peak(sine(np.linspace(700, 1150, n), 0.12) * env(n, 0.002, 0.035), 0.20)


# ---- between parts: a sweep and a low hit
def card():
    sweep = whoosh(0.55, 250, 3500, True)
    n = int(SR * 0.9)
    out = np.zeros(n)
    out[:sweep.size] += peak(sweep, 0.25)
    m = int(SR * 0.45)
    hit = sine(np.linspace(95, 45, m), 0.45)[:m] * env(m, 0.004, 0.16)
    i = int(SR * 0.42)
    out[i:i + hit.size] += peak(hit, 0.55)
    return out


def show():  # terminal <-> console: barely there
    return peak(whoosh(0.25, 500, 2600, True), 0.10)


# ---- results: up for good, down for blocked
def chime(notes, gap, level):
    n = int(SR * 0.9)
    out = np.zeros(int(SR * gap * len(notes)) + n)
    for k, f in enumerate(notes):
        x = np.arange(n) / SR
        s = (np.sin(2 * np.pi * f * x) + 0.3 * np.sin(4 * np.pi * f * x)) * env(n, 0.003, 0.28)
        i = int(SR * gap * k)
        out[i:i + n] += s
    return peak(out, level)


def ok():
    return chime([880, 1318.5], 0.11, 0.42)


def bad():
    out = []
    for f in (330, 247):
        n = int(SR * 0.17)
        w = np.tanh(2.5 * np.sin(2 * np.pi * f * np.arange(n) / SR)) * env(n, 0.004, 0.10)
        out.append(lowpass(w, 1800))
    return peak(np.concatenate(out), 0.42)


def ff():  # fast forward: a short tape whir
    n = int(SR * 0.5)
    f = np.linspace(200, 1200, n) * (1 + 0.05 * np.sin(2 * np.pi * 28 * np.arange(n) / SR))
    return peak(sine(f, 0.5)[:n] * np.sin(np.pi * np.linspace(0, 1, n)), 0.14)


# ---- the title cards (cards.js): sounds that follow the motion
def swell():
    return peak(whoosh(0.9, 150, 1800, True), 0.16)


def bell(freqs, dur, decay):
    n = int(SR * dur)
    x = np.arange(n) / SR
    s = sum(np.sin(2 * np.pi * f * x) * (0.7 ** k) + 0.25 * np.sin(2 * np.pi * f * 2.76 * x) * np.exp(-x / 0.15) * (0.7 ** k) for k, f in enumerate(freqs))
    return s * env(n, 0.004, decay)


def logo():  # the shield fills: a low hit and a bright, soft chord
    n = int(SR * 1.8)
    out = np.zeros(n)
    m = int(SR * 0.5)
    out[:m] += peak(sine(np.linspace(110, 48, m), 0.5)[:m] * env(m, 0.003, 0.18), 0.5)
    out += peak(bell([523.25, 659.25, 783.99, 1046.5], 1.8, 0.6), 0.32)
    return out


def sparkle():
    n = int(SR * 0.35)
    return peak(band(rng.standard_normal(n), 5000, 12000) * np.sin(np.pi * np.linspace(0, 1, n)) ** 2, 0.06)


def tick(f, level=0.16):
    n = int(SR * 0.16)
    return peak(bell([f], 0.16, 0.05), level)


def cards(path):
    """extra events for the motion of the title cards, from cards-<take>.json next to the events file"""
    import os
    if not os.path.exists(path):
        return []
    out = []
    for c in json.load(open(path)):
        b, t0 = c["beats"].get(c["kind"], {}), c["start"]
        if c["kind"] == "intro":
            out += [[t0 + b["outline"], "swell"], [t0 + b["fill"], "logo"], [t0 + b["check"], "pop"], [t0 + b["glint"], "sparkle"]]
            out += [[t0 + t, f"tick{k}"] for k, t in enumerate(b["nodes"])]
        elif c["kind"] == "part":
            out.append([t0, "card"])          # the sweep, also when the card was logged before filming started
        elif c["kind"] == "end":
            out += [[t0 + t, f"tick{k}"] for k, t in enumerate(b["tiles"])]
    return out


NOTES = [659.25, 739.99, 830.61, 987.77, 1108.73, 1318.51]   # the ticks rise along a pentatonic scale
SOUND = {"key": key, "enter": enter, "click": click, "zoomin": zoomin, "zoomout": zoomout, "focus": pop, "mark": pop,
         "card": card, "show": show, "ok": ok, "bad": bad, "ff": ff, "swell": swell, "logo": logo, "pop": pop, "sparkle": sparkle,
         **{f"tick{k}": (lambda f=f: tick(f)) for k, f in enumerate(NOTES)}}
GAP = {"key": 0.06, "enter": 0.2, "focus": 0.5, "mark": 0.5, "show": 0.5}   # never two of a kind closer than this

if __name__ == "__main__":
    d = json.load(open(sys.argv[1]))
    track = np.zeros(int(SR * (d["seconds"] + 1.5)))
    last, counts = {}, {}
    for t, kind in human(d["events"] + cards(sys.argv[1].replace("events-", "cards-"))):
        if kind not in SOUND or t < 0 or t - last.get(kind, -9) < GAP.get(kind, 0.3):
            continue
        last[kind] = t
        counts[kind] = counts.get(kind, 0) + 1
        s = SOUND[kind]()
        i = int(t * SR)
        track[i:i + s.size] += s[: max(0, track.size - i)]
    track = np.tanh(track * 2.0) / np.tanh(2.0) * 0.89            # soft limit: quiet sounds +3.6 dB, peaks stay under -1 dBFS
    pcm = (np.repeat(track[:, None], 2, axis=1) * 32767).astype(np.int16)
    with wave.open(sys.argv[2], "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())
    print(json.dumps({"seconds": d["seconds"], "sounds": counts}))
