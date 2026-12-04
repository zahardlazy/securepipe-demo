#!/usr/bin/env bash
# Reversible OPNsense + Linux 802.1Q lab for C1NE10 VLAN 10/100/200.
set -euo pipefail

LAB_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$LAB_DIR/../.." && pwd)
RUNTIME=${SP_VLAN_RUNTIME_DIR:-$HOME/.local/share/securepipe-vlan-lab}
IMAGE=securepipe-vlan-router:local
PROBE_IMAGE=python:3.11-slim
OPNSENSE_VERSION=26.7
OPNSENSE_FILE="OPNsense-${OPNSENSE_VERSION}-nano-amd64.img.bz2"
OPNSENSE_URL="https://pkg.opnsense.org/releases/${OPNSENSE_VERSION}/${OPNSENSE_FILE}"
OPNSENSE_SHA256=28d5e2f37e40d87468a924e3006ef10e2ddc6de485b85333d9e3958c84d0cb9d
ENDPOINTS=(sp-dev sp-ci sp-prod sp-gitlab sp-vault sp-security sp-harbor sp-k3s-control)

usage() {
    printf 'Usage: %s {up [--no-configure]|down [--purge]|status [--quiet]|verify [--quiet]|configure|test}\n' "$0"
}

require_docker() {
    command -v docker >/dev/null 2>&1 || { echo "docker is required" >&2; exit 1; }
    docker info >/dev/null 2>&1 || { echo "Docker daemon is not available to this user" >&2; exit 1; }
}

build_router_image() {
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        echo "Building local QEMU/network router image"
        docker build --tag "$IMAGE" "$LAB_DIR"
    fi
    if ! docker image inspect "$PROBE_IMAGE" >/dev/null 2>&1; then
        docker pull "$PROBE_IMAGE"
    fi
}

prepare_disk() {
    install -d "$RUNTIME/images"
    local compressed="$RUNTIME/images/$OPNSENSE_FILE"
    local base="$RUNTIME/images/OPNsense-${OPNSENSE_VERSION}-nano-amd64.img"
    local overlay="$RUNTIME/opnsense.qcow2"

    if [[ ! -f "$compressed" ]]; then
        echo "Downloading official OPNsense ${OPNSENSE_VERSION} nano image"
        curl -fL --retry 3 --retry-delay 2 -o "$compressed.part" "$OPNSENSE_URL"
        actual=$(sha256sum "$compressed.part" | cut -d' ' -f1)
        [[ "$actual" == "$OPNSENSE_SHA256" ]] || {
            echo "OPNsense checksum mismatch: expected $OPNSENSE_SHA256 got $actual" >&2
            rm -f "$compressed.part"
            exit 1
        }
        mv "$compressed.part" "$compressed"
    fi
    actual=$(sha256sum "$compressed" | cut -d' ' -f1)
    [[ "$actual" == "$OPNSENSE_SHA256" ]] || { echo "Cached OPNsense image checksum mismatch" >&2; exit 1; }

    if [[ ! -f "$base" ]]; then
        echo "Decompressing OPNsense base image in the local router image"
        docker run --rm -v "$RUNTIME:/run/sp-vlan" \
            --entrypoint bzip2 "$IMAGE" \
            -dc "/run/sp-vlan/images/$OPNSENSE_FILE" > "$base.part"
        mv "$base.part" "$base"
    fi
    if [[ ! -f "$overlay" ]]; then
        echo "Creating persistent 8 GiB qcow2 overlay"
        docker run --rm \
            -v "$RUNTIME:/run/sp-vlan" \
            --entrypoint qemu-img "$IMAGE" \
            create -f qcow2 -F raw \
            -b "/run/sp-vlan/images/OPNsense-${OPNSENSE_VERSION}-nano-amd64.img" \
            /run/sp-vlan/opnsense.qcow2 8G
    fi
}

remove_containers() {
    local name
    for name in sp-router "${ENDPOINTS[@]}"; do
        docker rm -f "$name" >/dev/null 2>&1 || true
    done
}

cleanup_host_links() {
    docker run --rm --network host --pid host --privileged \
        -v "$LAB_DIR:/lab:ro" \
        --entrypoint /lab/cleanup.sh "$IMAGE" >/dev/null
}

down_lab() {
    local purge=${1:-false}
    remove_containers
    cleanup_host_links
    if [[ "$purge" == true ]]; then
        [[ "$RUNTIME" == "$HOME/.local/share/securepipe-vlan-lab" ]] || {
            echo "Refusing to purge custom runtime directory: $RUNTIME" >&2
            exit 1
        }
        rm -rf "$RUNTIME"
        echo "VLAN lab runtime data purged"
    else
        echo "VLAN lab stopped; persistent router disk kept at $RUNTIME"
    fi
}

all_running() {
    local name state
    for name in sp-router "${ENDPOINTS[@]}"; do
        state=$(docker inspect --format '{{.State.Running}}' "$name" 2>/dev/null || true)
        [[ "$state" == true ]] || return 1
    done
}

wait_healthy() {
    local name=$1 attempts=${2:-90} state i
    for ((i=0; i<attempts; i++)); do
        state=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$name" 2>/dev/null || true)
        [[ "$state" == healthy ]] && return 0
        sleep 2
    done
    echo "Timed out waiting for $name health (state=$state)" >&2
    docker logs --tail 40 "$name" >&2 || true
    return 1
}

up_lab() {
    local configure=$1
    require_docker
    build_router_image
    down_lab false
    prepare_disk

    local metadata
    metadata=$(python3 - "$LAB_DIR/topology.py" <<'PY'
import importlib.util
import sys
spec = importlib.util.spec_from_file_location("topology", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
if module.validate_topology():
    raise SystemExit("invalid topology: " + "; ".join(module.validate_topology()))
for item in module.probe_specs():
    print("\t".join([
        item["name"], item["container"], item["ip"], str(item["zone_vlan"]),
        item["gateway"], ",".join(str(port) for port in item["ports"]),
    ]))
PY
)

    local entries=""
    local name container address vlan gateway ports container_id pid
    while IFS=$'\t' read -r name container address vlan gateway ports; do
        echo "Starting $container ($vlan, $address)"
        docker run -d \
            --name "$container" --hostname "$name" --network none \
            --restart unless-stopped --read-only --tmpfs /tmp \
            --security-opt no-new-privileges \
            --cap-drop ALL --cap-add NET_BIND_SERVICE --cap-add NET_RAW \
            --env "PYTHONDONTWRITEBYTECODE=1" --env "SP_EXPECTED_IP=$address" \
            --mount "type=bind,source=$LAB_DIR/probe,target=/probe,readonly" \
            --health-cmd "python3 /probe/probe_server.py health --ports $ports" \
            --health-interval 5s --health-timeout 4s --health-retries 12 --health-start-period 5s \
            "$PROBE_IMAGE" python3 /probe/probe_server.py serve --ports "$ports" >/dev/null
        container_id=$(docker inspect --format '{{.Id}}' "$container")
        entries+="${name}:${container_id}:${vlan}:${address}:${gateway},"
    done <<< "$metadata"
    entries=${entries%,}

    echo "Starting OPNsense KVM router and tagged trunk"
    docker run -d \
        --name sp-router --hostname sp-router --network host --pid host \
        --privileged --restart unless-stopped \
        --device /dev/kvm --device /dev/net/tun \
        --env "SP_ENDPOINTS=$entries" --env SP_QEMU_MEMORY=${SP_VLAN_MEMORY:-2048} \
        --mount "type=bind,source=$RUNTIME,target=/run/sp-vlan" \
        --mount "type=bind,source=$LAB_DIR,target=/lab,readonly" \
        --health-cmd "curl -sk --max-time 3 https://127.0.0.1:18443/api/core/system/status >/dev/null" \
        --health-interval 10s --health-timeout 5s --health-retries 18 --health-start-period 20s \
        "$IMAGE" >/dev/null

    wait_healthy sp-router 120
    local endpoint
    for endpoint in "${ENDPOINTS[@]}"; do
        wait_healthy "$endpoint" 45
    done

    if [[ "$configure" == true && ! -f "$RUNTIME/configured" ]]; then
        "$LAB_DIR/configure_router.py"
        touch "$RUNTIME/configured"
    fi
    echo "VLAN lab is up (OPNsense management https://127.0.0.1:18443)"
}

status_lab() {
    local quiet=${1:-false}
    if ! all_running; then
        [[ "$quiet" == true ]] || echo "VLAN lab is not fully running" >&2
        return 1
    fi
    if [[ "$quiet" != true ]]; then
        docker ps --filter name='^sp-' --format '{{.Names}}\t{{.Status}}'
        docker exec sp-router bridge vlan show
        echo "runtime=$RUNTIME"
    fi
}

verify_lab() {
    local quiet=${1:-false}
    status_lab true
    local endpoint
    for endpoint in sp-dev sp-ci sp-prod; do
        docker exec "$endpoint" python3 /probe/runtime_checks.py --check-ip-only
    done
    local vlans
    vlans=$(docker exec sp-router bridge vlan show)
    for vlan in 10 100 200; do
        grep -Eq "sp-tap-lan[[:space:]]+$vlan[[:space:]]" <<< "$vlans" || {
            echo "VLAN $vlan missing from TAP trunk" >&2
            return 1
        }
    done
    docker exec sp-router python3 /lab/verify_trunk.py
    [[ -f "$RUNTIME/configured" ]] || { echo "router configuration marker missing" >&2; return 1; }
    if [[ "$quiet" != true ]]; then
        echo "VLAN trunk verification: PASS"
    fi
}

configure_router() {
    require_docker
    status_lab true
    python3 "$LAB_DIR/configure_router.py"
    touch "$RUNTIME/configured"
}

case "${1:-}" in
    up)
        configure=true
        [[ "${2:-}" == --no-configure ]] && configure=false
        up_lab "$configure"
        ;;
    down)
        require_docker
        down_lab "${2:-false}"
        ;;
    status)
        status_lab "${2:-false}"
        ;;
    verify)
        verify_lab "${2:-false}"
        ;;
    configure)
        configure_router
        ;;
    test)
        require_docker
        bash "$REPO_ROOT/onprem/tests/test_vlan_lab.sh"
        ;;
    *)
        usage
        exit 2
        ;;
esac
