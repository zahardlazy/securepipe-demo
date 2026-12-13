#!/usr/bin/env python3
"""Cut long still stretches out of a take (record.sh tighten P).

The recorder waits for real things (a console refresh, a rollout, reading time), and the screen can stand
still for ten seconds. Every stretch where nothing on screen changes for more than MAX seconds keeps its first
MAX seconds; the rest is cut. Both sides of a cut are the same still picture, so the cut cannot be seen.
Title cards are left alone. The events file is rewritten with the new times.

  python tighten.py /out/events-P.json /out/still-P.gray      reads 480x270 grey frames at 30 fps
  writes /out/tighten-P.txt (the ffmpeg select expression) and prints what it cut
"""
import json
import sys

import numpy as np

W, H, FPS, MAX = 480, 270, 30, 2.4
events, gray = sys.argv[1], sys.argv[2]
d = json.load(open(events))
ev = d["events"]
frames = np.memmap(gray, np.uint8, "r").reshape(-1, H, W)

# a frame counts as changed when at least 6 pixels moved by more than 40 grey levels from the still picture:
# one typed character is about 15 such pixels at this size, a pulsing status dot stays under it
still, ref, start = [], frames[0].astype(np.int16), 0
for i in range(1, len(frames)):
    f = frames[i].astype(np.int16)
    if np.count_nonzero(np.abs(f - ref) > 40) >= 6:
        if (i - start) / FPS > MAX:
            still.append((start / FPS, i / FPS))
        ref, start = f, i
if (len(frames) - start) / FPS > MAX:
    still.append((start / FPS, len(frames) / FPS))

# title cards: from a card until the screen after it is shown, plus the intro and the end card
cards = []
times = sorted(t for t, k in ev if k in ("card", "show"))
for t, k in ev:
    if k == "card":
        nxt = next((u for u in times if u > t + 0.05), d["seconds"])
        cards.append((t - 0.5, nxt + 1.0))
if events.endswith("events-build.json"):
    first = min((t for t, k in ev if k == "card" and t > 0.5), default=0)
    cards.append((0, first + 0.5))

cuts = []
for a, b in still:
    s = round((a + MAX) * FPS) / FPS
    for x, y in cards:              # stop at the edge of a card; a still that starts inside a card is left alone
        if x <= s < y:
            s = b
        elif s < x < b:
            b = round(x * FPS) / FPS
    if b - s >= 1 / FPS:
        cuts.append((s, b))


def remap(t):
    out = t
    for a, b in cuts:
        if t >= b:
            out -= b - a
        elif t > a:
            out -= t - a
    return round(out, 3)


d["events"] = [[remap(t), k] for t, k in ev]
d["seconds"] = remap(d["seconds"])
json.dump(d, open(events, "w"))
P = events.split("events-")[-1].replace(".json", "")
expr = "+".join(f"between(t,{a:.4f},{b - 0.5 / FPS:.4f})" for a, b in cuts) or "0"
open(f"/out/tighten-{P}.txt", "w").write(f"select='not({expr})',setpts=N/{FPS}/TB")
print(json.dumps({"take": P, "cut": [[round(a, 2), round(b, 2)] for a, b in cuts],
                  "seconds_removed": round(sum(b - a for a, b in cuts), 2), "seconds": d["seconds"]}))
