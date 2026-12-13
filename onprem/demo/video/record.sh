#!/usr/bin/env bash
# onprem/demo/video/record.sh - record the demo video on the running lab.
#   record.sh build     parts 1 and 2 (about 15 minutes) -> part-build.mp4
#   record.sh attack    parts 3 and 4 (about 3 minutes)  -> part-attack.mp4
#   record.sh aws       part 5 on AWS and the end card   -> part-aws.mp4   (NO_AWS=1: only the end card)
#   record.sh join      the three takes                  -> securepipe-demo.mp4
#   record.sh finish P  title cards (cards.js) and sounds (sfx.py) of take P again, no new recording
#   record.sh sound P   only the sounds of take P again
#   record.sh tighten P cut long still stretches of a freshly filmed take (before finish)
# Output: onprem/tmp/video/ (gitignored).
# Before "build": the application is at version 1.0.
# Before "attack" (after "build"): no admission-deny issue open (a second denial of the same workload opens no new one).
# Before "aws" (after "attack"): scripts/aws-demo.sh up is done.
# After: "python3 onprem/demo/video/restore.py" releases 1.0 again.
set -euo pipefail
cd "$(dirname "$0")"
PART=${1:?usage: record.sh build|attack|aws|join}
mkdir -p ../../tmp/video
OUT="$(cd ../../tmp/video && pwd)"
ME="$(id -u):$(id -g)"
docker build -q -t sp-demo-recorder . >/dev/null
ff() { docker run --rm --user "$ME" -v "$OUT:/out" sp-demo-recorder sh -c "$1"; }
# the sound of a take: one effect per action the stage and the runner logged (sfx.py, STYLE.md)
sound() {
    docker build -q -t sp-demo-sfx -f sfx.Dockerfile . >/dev/null
    motion "$1"
    docker run --rm --user "$ME" -v "$OUT:/out" -v "$PWD:/w:ro" sp-demo-sfx python /w/sfx.py "/out/events-$1.json" "/out/part-$1.wav"
    ff "ffmpeg -v error -y -i /out/part-$1.mp4 -i /out/part-$1.wav -map 0:v -map 1:a -c:v copy -c:a aac -b:a 192k -ar 48000 -shortest -movflags +faststart /out/part-$1.s.mp4 && mv /out/part-$1.s.mp4 /out/part-$1.mp4 && rm /out/part-$1.wav"
}
# a small copy of the filmed screen (192x108, 10 fps): sfx.py reads what was on screen from it
motion() { ff "ffmpeg -v error -y -i /out/part-$1.raw.mp4 -vf fps=10,scale=192:108 -pix_fmt rgb24 -f rawvideo /out/motion-$1.rgb"; }
# cut every stretch where the screen stands still for more than 2.4 s down to 2.4 s (tighten.py); cards are left alone
tighten() {
    docker build -q -t sp-demo-sfx -f sfx.Dockerfile . >/dev/null
    ff "ffmpeg -v error -y -i /out/part-$1.mp4 -vf scale=480:270,format=gray -f rawvideo /out/still-$1.gray"
    docker run --rm --user "$ME" -v "$OUT:/out" -v "$PWD:/w:ro" sp-demo-sfx python /w/tighten.py "/out/events-$1.json" "/out/still-$1.gray"
    ff "ffmpeg -v error -y -i /out/part-$1.mp4 -vf \"\$(cat /out/tighten-$1.txt)\" -c:v libx264 -crf 20 -preset medium -pix_fmt yuv420p -movflags +faststart /out/part-$1.t.mp4 && mv /out/part-$1.t.mp4 /out/part-$1.mp4 && rm -f /out/still-$1.gray /out/tighten-$1.txt /out/part-$1.raw.mp4"
}
# the title cards of a take, laid over the recorded ones (cards.js, cards.html)
cards() {
    docker run --rm --user "$ME" -e HOME=/tmp -e PART="$1" ${NO_AWS:+-e NO_AWS=1} -v "$PWD:/w:ro" -v "$(cd ../.. && pwd):/onprem:ro" -v "$OUT:/out" sp-demo-recorder node /w/cards.js
}
if [ "$PART" = sound ]; then sound "${2:?usage: record.sh sound build|attack|aws}"; exit; fi
if [ "$PART" = tighten ]; then tighten "${2:?usage: record.sh tighten build|attack|aws}"; exit; fi
if [ "$PART" = finish ]; then P=${2:?usage: record.sh finish build|attack|aws}; cards "$P"; sound "$P"; exit; fi
if [ "$PART" = join ]; then
    printf "file part-%s.mp4\n" build attack aws >"$OUT/join.txt"
    # chapters: one per title card, so a player can jump to each part
    docker run --rm --user "$ME" -v "$OUT:/out" -v "$PWD:/w:ro" sp-demo-recorder node /w/chapters.js
    ff 'ffmpeg -v error -y -f concat -i /out/join.txt -i /out/chapters.txt -map 0 -map_metadata 1 -map_chapters 1 -c copy -movflags +faststart /out/securepipe-demo.mp4 && ffprobe -v error -show_entries format=duration,size -of default=nk=1 /out/securepipe-demo.mp4 && ffmpeg -v error -y -ss 4 -i /out/securepipe-demo.mp4 -frames:v 1 /out/securepipe-demo-cover.png; rm /out/join.txt /out/chapters.txt'
    echo "video: $OUT/securepipe-demo.mp4"
    exit
fi
bash ../../console/start.sh start
VERSION=1.0; [ "$PART" = build ] || VERSION=1.1
curl -sf http://127.0.0.1:18080/ | grep -q "\"$VERSION\"" || { echo "ERROR: the application must answer version $VERSION on 18080 (demo/start-gui.sh)" >&2; exit 1; }
python3 runner.py docker run --rm --network host --ipc host --user "$ME" -e HOME=/tmp -e PART="$PART" ${NO_AWS:+-e NO_AWS=1} -v "$PWD:/w:ro" -v "$OUT:/out" sp-demo-recorder node /w/record.js
ff "rm -f /out/part-$PART.raw.mp4 && ffmpeg -v error -y -f concat -i /out/frames/list.txt -vf fps=30,format=yuv420p -c:v libx264 -crf 20 -preset medium -movflags +faststart /out/part-$PART.mp4 && ffprobe -v error -show_entries format=duration,size -of default=nk=1 /out/part-$PART.mp4 && rm -rf /out/frames"
tighten "$PART"
cards "$PART"
sound "$PART"
