#!/usr/bin/env bash
# onprem/demo/video/record.sh - record the demo video on the running lab.
#   record.sh build     parts 1 and 2 (about 15 minutes on the lab) -> part-build.mp4
#   record.sh attack    parts 3 and 4 (about 3 minutes)             -> part-attack.mp4
#   record.sh aws       part 5 on AWS and the end card              -> part-aws.mp4   (NO_AWS=1: only the end card)
#   record.sh join      the three takes                             -> securepipe-demo.mp4
#   record.sh film P    draw take P again from what was captured (film.js) and add its sounds; the lab is not needed
#   record.sh sound P   only the sounds of take P again (sfx.py)
# A take is two steps: capture.js does everything for real and notes it (take-P/), film.js draws the video.
# Output: onprem/tmp/video/ (gitignored).
# Before "build": the application is at version 1.0.
# Before "attack" (after "build"): no admission-deny issue open (a second denial of the same workload opens no new one).
# Before "aws" (after "attack"): scripts/aws-demo.sh up is done.
# Once: login.sh (a person signs in to GitLab as reviewer1; the session is kept in ~/secrets/browser).
# After: "python3 onprem/demo/video/restore.py" releases 1.0 again.
set -euo pipefail
cd "$(dirname "$0")"
PART=${1:?usage: record.sh build|attack|aws|join}
mkdir -p ../../tmp/video
# the lab's read-only credentials stay in the main checkout (also when this runs from a worktree)
[ -f ../../dashboard/.env ] || export DASH_ENV="${DASH_ENV:-$HOME/securepipe-demo/onprem/dashboard/.env}"
OUT="$(cd ../../tmp/video && pwd)"
ME="$(id -u):$(id -g)"
docker build -q -t sp-demo-recorder . >/dev/null
ff() { docker run --rm --user "$ME" -v "$OUT:/out" sp-demo-recorder sh -c "$1"; }
# the sound of a take: one effect per action film.js drew (sfx.py, STYLE.md)
sound() {
    docker build -q -t sp-demo-sfx -f sfx.Dockerfile . >/dev/null
    docker run --rm --user "$ME" -v "$OUT:/out" -v "$PWD:/w:ro" sp-demo-sfx python /w/sfx.py "/out/events-$1.json" "/out/part-$1.wav"
    ff "ffmpeg -v error -y -i /out/part-$1.mp4 -i /out/part-$1.wav -map 0:v -map 1:a -c:v copy -c:a aac -b:a 192k -ar 48000 -shortest -movflags +faststart /out/part-$1.s.mp4 && mv /out/part-$1.s.mp4 /out/part-$1.mp4 && rm /out/part-$1.wav"
}
# the picture of a take, drawn from what capture.js noted
film() {
    docker run --rm --user "$ME" -e HOME=/tmp --shm-size=2g -v "$PWD:/w:ro" -v "$(cd ../.. && pwd):/onprem:ro" -v "$OUT:/out" sp-demo-recorder node /w/film.js "$1"
}
if [ "$PART" = sound ]; then sound "${2:?usage: record.sh sound build|attack|aws}"; exit; fi
if [ "$PART" = film ]; then P=${2:?usage: record.sh film build|attack|aws}; film "$P"; sound "$P"; exit; fi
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
# the reviewer's GitLab session (login.sh) and the lab CA, for the GitLab pages
[ -f "$HOME/secrets/browser/gitlab-reviewer1.json" ] || { echo "ERROR: no GitLab session: run demo/video/login.sh once" >&2; exit 1; }
PART=$PART python3 runner.py docker run --rm --network host --ipc host --user "$ME" -e HOME=/tmp -e PART="$PART" ${NO_AWS:+-e NO_AWS=1} \
    -v "$PWD:/w:ro" -v "$OUT:/out" -v "$HOME/lab-certs/lab-rootCA.pem:/ca.pem:ro" -v "$HOME/secrets/browser:/state:ro" sp-demo-recorder node /w/capture.js
film "$PART"
sound "$PART"
