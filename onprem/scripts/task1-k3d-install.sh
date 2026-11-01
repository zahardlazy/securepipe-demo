#!/usr/bin/env bash
# Task 1: install pinned k3d + kubectl user-local (no sudo), verify checksums.
set -euo pipefail
mkdir -p "$HOME/.local/bin"
K3D_TAG="v5.9.0"
K3D_SHA="06d8f25bc3a971c4eb29e0ff08429b180402db0f4dec838c9eac427e296800a0"
KUBECTL_VER="v1.35.10"
KUBECTL_SHA="c49a28f1f4efc4d475ed05f47f2ce8e563bf7bef69ed77fe1b924ea6d83b6327"
curl -fsSL -o /tmp/k3d "https://github.com/k3d-io/k3d/releases/download/$K3D_TAG/k3d-linux-amd64"
echo "$K3D_SHA  /tmp/k3d" | (cd /tmp && sha256sum -c -)
install -m 0755 /tmp/k3d "$HOME/.local/bin/k3d"
curl -fsSL -o /tmp/kubectl "https://dl.k8s.io/release/$KUBECTL_VER/bin/linux/amd64/kubectl"
echo "$KUBECTL_SHA  /tmp/kubectl" | (cd /tmp && sha256sum -c -)
install -m 0755 /tmp/kubectl "$HOME/.local/bin/kubectl"
k3d version && kubectl version --client
