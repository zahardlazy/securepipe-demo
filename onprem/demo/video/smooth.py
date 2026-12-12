# Smooth the filmed take before the cards go on (record.sh smooth P):
#  - every switch between terminal and console becomes a clean cross-fade (the screencast films the .3 s opacity
#    change with uneven frames, so it stutters);
#  - under the "fast forward" sign the pictures, taken every two seconds, dissolve into each other instead of
#    jumping.
# The length of the take does not change, so the logged events stay where they are.
# usage: python smooth.py /out/events-P.json /out/motion-P.rgb /out/part-P.raw.mp4  -> writes /out/smooth-P.sh
import json
import sys

import numpy as np

events, motion, raw = sys.argv[1:4]
d = json.load(open(events))
m = np.fromfile(motion, np.uint8).reshape(-1, 108, 192, 3).astype(np.int16)
R, B = m[..., 0], m[..., 2]
end = len(m) / 10

# the amber "fast forward" sign, bottom right
on = (((R - B > 60) & (R > 90))[:, 99:107, 160:192].sum(axis=(1, 2))) > 3
ff, s = [], None
for i, v in enumerate(list(on) + [False]):
    if v and s is None:
        s = i
    if not v and s is not None:
        if (i - s) / 10 > 0.5:
            if ff and s / 10 - ff[-1][1] < 1.5:
                ff[-1][1] = i / 10
            else:
                ff.append([s / 10, i / 10])
        s = None

cuts = [("ff", a, b) for a, b in ff]
for t, k in d["events"]:
    a, b = t - 0.03, t + 0.45
    if k == "show" and a > 0 and b < end - 0.1 and not any(a < y + 0.1 and b > x - 0.1 for _, x, y in cuts):
        cuts.append(("fade", a, b))
cuts.sort(key=lambda c: c[1])

FR = "framerate=fps=30:interp_start=0:interp_end=255:scene=100"
inputs, chains, k, at = [], [], 0, 0.0


def piece(a, b, how):
    global k
    a, b = round(a * 30) / 30, (None if b is None else round(b * 30) / 30)   # on the frame grid: no drift
    dur = (b or 0) - a
    if how == "tail":   # the rest, as it is
        inputs.append(f"-ss {a:.3f} -i {raw}")
        chains.append(f"[{k}:v]setpts=PTS-STARTPTS,format=yuv420p[s{k}]")
        k += 1
        return
    inputs.append(f"-ss {a:.3f} -t {dur:.3f} -i {raw}")
    if how == "plain":
        f = "null"
    elif how == "ff":
        f = f"mpdecimate=hi=768:lo=320:frac=0.1,{FR}"
    else:
        f = f"select='eq(n\\,0)+gte(t\\,{dur - 0.05:.3f})',{FR}"
    chains.append(f"[{k}:v]{f},tpad=stop_mode=clone:stop_duration={dur + 1:.3f},trim=end_frame={round(dur * 30)},setpts=N/30/TB,format=yuv420p[s{k}]")
    k += 1


for how, a, b in cuts:
    if a - at > 0.05:
        piece(at, a, "plain")
    piece(a, b, how)
    at = round(b * 30) / 30
piece(at, None, "tail")
graph = ";".join(chains) + ";" + "".join(f"[s{i}]" for i in range(k)) + f"concat=n={k}:v=1:a=0[v]"
out = raw.replace(".raw.mp4", ".smooth.mp4")
script = events.replace("events-", "smooth-").replace(".json", ".graph")
open(script, "w").write(graph + "\n")
open(events.replace("events-", "smooth-").replace(".json", ".sh"), "w").write(
    f"ffmpeg -v error -y {' '.join(inputs)} -filter_complex_script {script} -map '[v]' -c:v libx264 -crf 16 -pix_fmt yuv420p -r 30 {out} && mv {out} {raw}\n")
print(json.dumps({"fast_forward": ff, "fades": sum(c[0] == "fade" for c in cuts), "pieces": k}))
