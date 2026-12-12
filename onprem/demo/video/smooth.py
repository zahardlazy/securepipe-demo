# Polish the filmed take before the cards go on (record.sh smooth P):
#  - a terminal window pops up (grows from 90 % and fades in over the console) and pops away (shrinks and fades
#    out), instead of the plain cross-fade the stage films;
#  - each fast forward plays about a third faster, then slows down over its last stretch, so the moment the wait
#    ends is seen at nearly normal speed. The pictures still jump from one to the next, as filmed.
# Fast forward changes the length of the take, so the events file is rewritten with the new times, plus an
# "ffend" event where each fast forward ends (sfx.py plays the result sound when the result appears).
# usage: python smooth.py /out/events-P.json /out/motion-P.rgb /out/part-P.raw.mp4  -> writes /out/smooth-P.sh
import json
import sys

import numpy as np

events, motion, raw = sys.argv[1:4]
d = json.load(open(events))
m = np.fromfile(motion, np.uint8).reshape(-1, 108, 192, 3).astype(np.int16)
n_frames = len(m)
FPS = 30


def grid(t):
    return round(t * FPS) / FPS


# the amber "Fast forward" sign, bottom right; amber, not the red BLOCKED or green RELEASED tag in the same place
R, G, B = m[..., 0], m[..., 1], m[..., 2]
amber = ((R > 90) & (G > 0.6 * R) & (G < 0.85 * R) & (B < 0.5 * R))[:, 99:107, 160:192].sum(axis=(1, 2)) > 3


def ff_end(t0):
    i = int(t0 * 10) + 3
    while i < n_frames and amber[i:i + 3].any():
        i += 1
    return i / 10


ffs = [(grid(t), grid(ff_end(t))) for t, k in d["events"] if k == "ff"]
ffs = [(a, b) for a, b in ffs if b - a >= 2.5]


def which(t):   # a terminal window (light title bar at the top left) or the console
    i = min(int(t * 10), n_frames - 1)
    return "term" if m[i, 0:6, 0:40].mean() > 22 else "web"


pops = []
for t, k in d["events"]:
    a = grid(t - 0.03)
    b = a + 12 / FPS
    if k != "show" or a <= 0 or b > n_frames / 10 - 0.5 or any(a < y and b > x for x, y in ffs):
        continue
    before, after = which(t - 0.2), which(t + 0.6)
    if before != after:
        pops.append((a, b, "open" if after == "term" else "close"))

cuts = sorted([("ff", a, b, None) for a, b in ffs] + [("pop", a, b, w) for a, b, w in pops], key=lambda c: c[1])


# fast forward timing: input length L -> output L2; linear for most, then a smooth slow-down over the last tenth
def plan(L):
    L2 = max(1.5, 0.65 * L)
    E, e = min(1.2, 0.35 * L2), 0.1 * L
    k = (L2 - E) / (L - e)
    a = min(1.0, k * e / E)
    return L2, E, e, k, a


def g(T, L):
    L2, E, e, k, a = plan(L)
    if T <= L - e:
        return k * T
    u = (T - (L - e)) / e
    return (L2 - E) + E * (a * u + (1 - a) * u * u)


def remap(t):
    shift = 0.0
    for a, b in ffs:
        L = b - a
        if t <= a:
            break
        if t < b:
            return a + shift + g(t - a, L)
        shift += plan(L)[0] - L
    return t + shift


inputs, chains, k = [], [], 0
SRC = raw


def take(a, dur=None):
    inputs.append(f"-ss {a:.4f}" + (f" -t {dur:.4f}" if dur else "") + f" -i {SRC}")
    return len(inputs) - 1


def out(chain, n):
    global k
    chains.append(f"{chain},tpad=stop_mode=clone:stop_duration={n / FPS + 1:.3f},trim=end_frame={n},setpts=N/{FPS}/TB,format=yuv420p[s{k}]")
    k += 1


def plain(a, b):
    n = round((b - a) * FPS)
    if n > 0:
        out(f"[{take(a, b - a)}:v]null", n)


def ff(a, b):
    L = b - a
    L2, E, e, kk, aa = plan(L)
    expr = f"if(lt(T\\,{L - e:.4f})\\,{kk:.6f}*T\\,{L2 - E:.4f}+{E:.4f}*({aa:.6f}*(T-{L - e:.4f})/{e:.4f}+{1 - aa:.6f}*pow((T-{L - e:.4f})/{e:.4f}\\,2)))"
    out(f"[{take(a, L)}:v]setpts='({expr})/TB',fps={FPS}", round(L2 * FPS))


EASE = "(1-pow(1-min(t/0.3\\,1)\\,3))"


def pop(a, b, way):
    n = round((b - a) * FPS)
    still = lambda i: f"[{i}:v]trim=end_frame=1,loop=loop=-1:size=1,crop=1920:948:0:0,trim=end_frame={n},setpts=N/{FPS}/TB"
    A, Bf, C = take(a), take(b), take(a, b - a)
    if way == "open":   # the console stays; the terminal grows in over it
        bg, fg, size, fade = A, Bf, f"(0.9+0.1*{EASE})", "fade=t=in:st=0:d=0.2:alpha=1"
    else:               # the console is behind; the terminal shrinks away
        bg, fg, size, fade = Bf, A, f"(1-0.08*{EASE})", "fade=t=out:st=0:d=0.3:alpha=1"
    chains.append(f"{still(bg)}[bg{k}]")
    chains.append(f"{still(fg)},format=rgba,scale=w='trunc(1920*{size}/2)*2':h='trunc(948*{size}/2)*2':eval=frame,{fade}[fg{k}]")
    chains.append(f"[bg{k}][fg{k}]overlay=x='(W-w)/2':y='(H-h)/2':eval=frame[top{k}]")
    chains.append(f"[{C}:v]crop=1920:132:0:948,trim=end_frame={n},setpts=N/{FPS}/TB[bot{k}]")
    out(f"[top{k}][bot{k}]vstack", n)


at = 0.0
for how, a, b, way in cuts:
    plain(at, a)
    ff(a, b) if how == "ff" else pop(a, b, way)
    at = b
chains.append(f"[{take(at)}:v]setpts=PTS-STARTPTS,format=yuv420p[s{k}]")
k += 1

graph = ";".join(chains) + ";" + "".join(f"[s{i}]" for i in range(k)) + f"concat=n={k}:v=1:a=0[v]"
P = events.split("events-")[-1].replace(".json", "")
base = events.rsplit("/", 1)[0]
open(f"{base}/smooth-{P}.graph", "w").write(graph + "\n")
new = dict(d, seconds=round(remap(d["seconds"]), 3),
           events=sorted([[round(remap(t), 3), kind] for t, kind in d["events"]] + [[round(remap(b), 3), "ffend"] for _, b in ffs]))
json.dump(new, open(f"{base}/events-{P}.smooth.json", "w"))
tmp = raw.replace(".raw.mp4", ".smooth.mp4")
open(f"{base}/smooth-{P}.sh", "w").write(
    f"ffmpeg -v error -y {' '.join(inputs)} -filter_complex_script {base}/smooth-{P}.graph -map '[v]' -c:v libx264 -crf 16 -pix_fmt yuv420p -r {FPS} {tmp}"
    f" && mv {tmp} {raw} && mv {base}/events-{P}.smooth.json {events}\n")
print(json.dumps({"fast_forward": [[a, b, round(plan(b - a)[0], 2)] for a, b in ffs], "pops": [[a, w] for a, _, w in pops],
                  "seconds": [d["seconds"], new["seconds"]]}))
