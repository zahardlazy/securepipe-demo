#!/usr/bin/env bash
# onprem/demo/video/login.sh - open a browser window (WSLg) to sign in to GitLab as reviewer1 once.
# The session goes to ~/secrets/browser/ (outside the repo) and is used by capture.js for the review scene.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p -m 700 "$HOME/secrets/browser"
docker build -q -t sp-demo-recorder . >/dev/null
docker run --rm --network host --ipc host --user "$(id -u):$(id -g)" -e HOME=/tmp -e DISPLAY=:0 \
    -v /mnt/wslg/.X11-unix:/tmp/.X11-unix -v "$PWD:/w:ro" -v "$HOME/lab-certs/lab-rootCA.pem:/ca.pem:ro" \
    -v "$HOME/secrets/browser:/state" sp-demo-recorder node /w/gitlab-login.js
chmod 600 "$HOME/secrets/browser/gitlab-reviewer1.json"
