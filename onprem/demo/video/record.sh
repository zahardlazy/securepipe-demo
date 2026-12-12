#!/usr/bin/env bash
# onprem/demo/video/record.sh - record the demo video on the running lab.
#   record.sh build     parts 1 and 2 (about 15 minutes) -> part-build.mp4
#   record.sh attack    parts 3 and 4 (about 3 minutes)  -> part-attack.mp4
#   record.sh aws       part 5 on AWS and the end card   -> part-aws.mp4   (NO_AWS=1: only the end card)
#   record.sh join      the three takes                  -> securepipe-demo.mp4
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
if [ "$PART" = join ]; then
    printf "file part-%s.mp4\n" build attack aws >"$OUT/join.txt"
    ff 'ffmpeg -v error -y -f concat -i /out/join.txt -c copy -movflags +faststart /out/securepipe-demo.mp4 && ffprobe -v error -show_entries format=duration,size -of default=nk=1 /out/securepipe-demo.mp4; rm /out/join.txt'
    echo "video: $OUT/securepipe-demo.mp4"
    exit
fi
bash ../../console/start.sh start
VERSION=1.0; [ "$PART" = build ] || VERSION=1.1
curl -sf http://127.0.0.1:18080/ | grep -q "\"$VERSION\"" || { echo "ERROR: the application must answer version $VERSION on 18080 (demo/start-gui.sh)" >&2; exit 1; }
python3 runner.py docker run --rm --network host --ipc host --user "$ME" -e HOME=/tmp -e PART="$PART" ${NO_AWS:+-e NO_AWS=1} -v "$PWD:/w:ro" -v "$OUT:/out" sp-demo-recorder node /w/record.js
ff "ffmpeg -v error -y -f concat -i /out/frames/list.txt -vf fps=30,format=yuv420p -c:v libx264 -crf 20 -preset medium -movflags +faststart /out/part-$PART.mp4 && ffprobe -v error -show_entries format=duration,size -of default=nk=1 /out/part-$PART.mp4 && rm -rf /out/frames"
