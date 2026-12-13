"""Sound effects for the demo video, no music and no voice.

    python sfx.py events.json out.wav

events.json comes from film.js: {"seconds": video length, "events": [[second, kind], ...]}, written by film.js,
which draws the picture from the same numbers, so every sound lands on its action. Typing and the mouse click are
recordings (keysrc/, not in git); every other sound is synthesised here. Each has a fixed peak level. See STYLE.md for which action gets which sound, and why.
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


# ---- typing: a recording (keysrc/typing.wav next to the events file, not kept in git).
# Each burst of typing in the video gets an unbroken stretch of the recording, as long as the text takes to
# appear and cut between two keystrokes, so the rhythm is a person's.
REC = {}


def recording(folder):
    import os
    path = os.path.join(folder, "keysrc", "typing.wav")
    if REC:
        return REC
    with wave.open(path) as w:
        x = np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(float) / 32768
        if w.getnchannels() == 2:
            x = x.reshape(-1, 2).mean(axis=1)
        assert w.getframerate() == SR, "typing.wav must be 44.1 kHz"
    hop = int(SR * 0.005)
    db = 20 * np.log10(np.array([np.sqrt(np.mean(x[i:i + hop] ** 2)) for i in range(0, x.size - hop, hop)]) + 1e-9)
    loud = db[db > -100]
    floor = np.percentile(loud, 20) if loud.size else -100
    on = []
    for i in range(4, db.size):
        if db[i] > floor + 10 and db[i] - db[i - 4:i].min() > 8 and (not on or i - on[-1] > 12):
            on.append(i)
    on = np.array(on) * hop - int(SR * 0.004)                       # a hair before each stroke starts
    tops = np.array([np.abs(x[a:a + int(SR * 0.04)]).max() for a in on])
    REC.update(x=x / np.percentile(tops, 90) * 0.32, on=on, tops=tops)
    return REC


def stretch(dur):
    """the recording from a random keystroke for dur seconds, ending just before the next keystroke"""
    x, on = REC["x"], REC["on"]
    n = int(SR * dur)
    starts = [a for a in on if a + n < on[-1]] or [on[0]]
    a = starts[rng.integers(len(starts))]
    later = on[on > a + n]
    b = (later[0] if later.size else x.size) - int(SR * 0.002)
    s = x[a:b].copy()
    f = min(int(SR * 0.012), s.size // 4)
    s[:int(SR * 0.002)] *= np.linspace(0, 1, int(SR * 0.002))
    if f:
        s[-f:] *= np.linspace(1, 0, f)
    return s


def one(loudest=False):
    """a single keystroke of the recording; the loudest ones serve for Enter"""
    on, tops = REC["on"], REC["tops"]
    k = (np.argsort(tops)[-3:][rng.integers(3)] if loudest else rng.integers(on.size - 1))
    b = on[k + 1] if k + 1 < on.size else on[k] + int(SR * 0.15)
    s = REC["x"][on[k]:min(b, on[k] + int(SR * 0.18))].copy()
    f = min(int(SR * 0.012), s.size // 4)
    s[-f:] *= np.linspace(1, 0, f)
    return s


def typing(events):
    """keys -> one 'burst' event per stretch of typing (keys under 0.2 s apart), carrying its length"""
    keys = sorted(t for t, k in events if k == "key")
    bursts = []
    for t in keys:
        if bursts and t - bursts[-1][1] < 0.2:
            bursts[-1][1] = t
        else:
            bursts.append([t, t])
    return sorted([e for e in events if e[1] != "key"] + [[a, "burst", b - a + 0.04] for a, b in bursts])


def clicked(folder):
    """the owner's mouse click recording (keysrc/click.wav): press and release, from just before the press"""
    import os
    path = os.path.join(folder, "keysrc", "click.wav")
    with wave.open(path) as w:
        x = np.frombuffer(w.readframes(w.getnframes()), np.int16).astype(float) / 32768
        if w.getnchannels() == 2:
            x = x.reshape(-1, 2).mean(axis=1)
    a = max(0, int(np.argmax(np.abs(x) > 0.1 * np.abs(x).max())) - int(SR * 0.003))
    s = x[a:a + int(SR * 0.18)].copy()
    s[-int(SR * 0.012):] *= np.linspace(1, 0, int(SR * 0.012))
    return peak(s, 0.46)


def termopen():  # a terminal window pops up: a quick rising pop with a little air
    n = int(SR * 0.16)
    body = sine(np.geomspace(320, 980, n), 0.16)[:n] * env(n, 0.003, 0.05)
    air = band(rng.standard_normal(n), 1500, 6000) * env(n, 0.002, 0.03) * 0.25
    return peak(body + air, 0.22)


def termclose():  # it closes: the same, falling and softer
    n = int(SR * 0.16)
    body = sine(np.geomspace(820, 260, n), 0.16)[:n] * env(n, 0.003, 0.05)
    air = band(rng.standard_normal(n), 1200, 5000) * env(n, 0.002, 0.03) * 0.2
    return peak(body + air, 0.18)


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
SOUND = {"zoomin": zoomin, "zoomout": zoomout, "focus": pop, "mark": pop,
         "card": card, "show": show, "termopen": termopen, "termclose": termclose, "ok": ok, "bad": bad, "ff": ff, "swell": swell, "logo": logo, "pop": pop, "sparkle": sparkle,
         **{f"tick{k}": (lambda f=f: tick(f)) for k, f in enumerate(NOTES)}}
GAP = {"key": 0.06, "termopen": 0.5, "termclose": 0.5, "enter": 0.2, "focus": 0.5, "mark": 0.5, "show": 0.5}   # never two of a kind closer than this

if __name__ == "__main__":
    d = json.load(open(sys.argv[1]))
    track = np.zeros(int(SR * (d["seconds"] + 1.5)))
    last, counts = {}, {}
    import os
    folder = os.path.dirname(os.path.abspath(sys.argv[1]))
    recording(folder)
    SOUND["enter"] = lambda: one(True) * 1.15
    mouse = clicked(folder)
    SOUND["click"] = lambda: mouse
    evs = d["events"] + cards(sys.argv[1].replace("events-", "cards-"))
    for t, kind, *arg in typing(evs):
        if kind == "burst":
            s = stretch(arg[0])
            counts[kind] = counts.get(kind, 0) + 1
            i = int(t * SR)
            track[i:i + s.size] += s[: max(0, track.size - i)]
            continue
        if kind not in SOUND or t < 0 or t - last.get(kind, -9) < GAP.get(kind, 0.3):
            continue
        last[kind] = t
        counts[kind] = counts.get(kind, 0) + 1
        s = SOUND[kind]()
        i = int(t * SR)
        track[i:i + s.size] += s[: max(0, track.size - i)]
    track = np.tanh(track * 2.25) / np.tanh(2.25) * 0.89            # soft limit: quiet sounds about +4 dB, peaks stay under -1 dBFS
    pcm = (np.repeat(track[:, None], 2, axis=1) * 32767).astype(np.int16)
    with wave.open(sys.argv[2], "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())
    print(json.dumps({"seconds": d["seconds"], "sounds": counts}))
