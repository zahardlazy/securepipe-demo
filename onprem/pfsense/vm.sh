#!/usr/bin/env bash
# onprem/pfsense/vm.sh - the pfSense guest: a plain QEMU/KVM process in WSL.
#
# No Docker around it. The old onprem/vlan-lab/ wrapped qemu-system inside a
# privileged container; that added a layer with no security benefit (the
# container was --privileged --network host --pid host, i.e. root on the host)
# and tied the VM's lifecycle to the Docker daemon. Here the VM is a normal
# process, its NICs are taps on the bridges built by setup-root.sh, and 802.1Q
# is real end to end.
#
#   em0 -> sp-tap-wan0 on sp-br-wan     WAN, untagged, NAT'd out of WSL
#   em1 -> sp-tap-lan0 on sp-br-trunk   LAN trunk, tagged 10/100/200
#
# e1000 (em) rather than virtio-net: pfSense builds VLANs with if_vlan(4) on top
# of the parent NIC, and a NIC offering 802.1Q acceleration hands the guest
# already-stripped tags, which silently defeats the point of the demo. em(4) has
# no such offload.
set -uo pipefail

RUNTIME=${SP_PFSENSE_RUNTIME:-/var/lib/securepipe-pfsense}
DISK="$RUNTIME/pfsense.qcow2"
CD="$RUNTIME/pfsense-cd.iso"
BASE_IMG="$RUNTIME/pfsense-base.img"
SOLE="$RUNTIME/console.sock"
LOG="$RUNTIME/console.log"
PIDF="$RUNTIME/qemu.pid"
LOGPID="$RUNTIME/console.pid"
WAN_TAP=sp-tap-wan0
LAN_TAP=sp-tap-lan0
MEM=${SP_PFSENSE_MEMORY:-2048}
SMP=${SP_PFSENSE_SMP:-2}
DISK_GB=${SP_PFSENSE_DISK_GB:-8}

log() { printf '[vm] %s\n' "$*"; }
die() { printf '[vm] ERROR: %s\n' "$*" >&2; exit 1; }
running() { [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; }
need_root() { [ "$(id -u)" = 0 ] || die "run as root (wsl -d Ubuntu-24.04 -u root)"; }
need_fabric() {
    ip link show "$WAN_TAP" >/dev/null 2>&1 && ip link show "$LAN_TAP" >/dev/null 2>&1 \
        || die "fabric is down - run setup-root.sh up first"
}

# The guest talks to one serial port. It is bound to a unix socket so install
# automation and a human can both attach; a background reader tees it to a file
# so a boot that nobody watched is still auditable afterwards.
start_console_logger() {
    command -v python3 >/dev/null || { log "python3 absent - no console.log"; return; }
    nohup python3 - "$SOLE" "$LOG" > /dev/null 2>&1 <<'PY' &
import os, socket, sys
sole, logfile = sys.argv[1], sys.argv[2]
fd = open(logfile, "ab", buffering=0)
while True:
    try:
        s = socket.socket(socket.AF_UNIX)
        s.connect(sole)
    except OSError:
        s.close()
        # QEMU creates the listening socket a moment after fork; retry, but do
        # not spin forever if the guest is gone.
        if not os.path.exists(logfile):
            fd.write(b"[console-logger] no console socket\n")
        import time
        time.sleep(1)
        if not os.path.exists(os.path.dirname(sole)):
            break
        continue
    try:
        while True:
            d = s.recv(4096)
            if not d:
                break
            fd.write(d)
    except OSError:
        pass
    finally:
        s.close()
PY
    echo $! > "$LOGPID"
    disown
}

# QEMU's default MACs are shared by countless VMs, and Netgate derives the device
# identity (and with it any pfSense Plus entitlement) from them. Each install gets
# its own random pair, kept next to the disk.
nic_mac() { # <index>
    local f="$RUNTIME/mac$1"
    [ -s "$f" ] || od -An -N3 -tx1 /dev/urandom | awk '{printf "52:54:00:%s:%s:%s\n",$1,$2,$3}' > "$f"
    cat "$f"
}

qemu_base() {
    printf '%s\n' \
        qemu-system-x86_64 \
        -name securepipe-pfsense \
        -m "$MEM" -smp "$SMP" \
        -accel kvm -cpu host \
        -drive "file=$DISK,if=virtio,format=qcow2" \
        -netdev "tap,id=net0,ifname=$WAN_TAP,script=no,downscript=no" \
        -device "e1000,netdev=net0,mac=$(nic_mac 0)" \
        -netdev "tap,id=net1,ifname=$LAN_TAP,script=no,downscript=no" \
        -device "e1000,netdev=net1,mac=$(nic_mac 1)" \
        -display none \
        -serial "unix:$SOLE,server=on,wait=off" \
        -vga std \
        -monitor "unix:$RUNTIME/monitor.sock,server=on,wait=off"
}

launch() { # <boot-arg...>
    local args=()
    while IFS= read -r a; do args+=("$a"); done < <(qemu_base)
    [ -f "$CD" ] && [ "${1:-}" = cd ] && args+=(-cdrom "$CD" -boot once=d)
    [ "${1:-}" = disk ] && args+=(-boot c)
    "${args[@]}" >/dev/null 2>&1 &
    echo $! > "$PIDF"
    disown
    sleep 3
    running || die "qemu exited immediately"
    start_console_logger
    log "guest pid $(cat "$PIDF") (${MEM}MiB, ${SMP} vCPU, accel kvm)"
}

cmd_prepare() {
    need_root
    install -d "$RUNTIME"
    [ -f "$BASE_IMG" ] || die "no $BASE_IMG - run get-image.sh first"
    [ -f "$DISK" ] || qemu-img convert -f raw -O qcow2 "$BASE_IMG" "$DISK"
    qemu-img resize "$DISK" "${DISK_GB}G" >/dev/null 2>&1 || true
    log "disk ready: $DISK"
}

cmd_install() {
    need_root; need_fabric
    running && die "a guest is already running (pid $(cat "$PIDF"))"
    if [ ! -f "$CD" ]; then
        die "no install media at $CD
  pfSense publishes no public disk image (see the header of get-image.sh), so
  download the Netgate Installer from https://shop.netgate.com/products/netgate-installer
  and run:  SP_PFSENSE_SRC=<file> SP_PFSENSE_SHA256=<published> get-image.sh"
    fi
    install -d "$RUNTIME"
    [ -f "$DISK" ] || qemu-img create -f qcow2 "$DISK" "${DISK_GB}G"
    log "booting the installer (console: $0 console, log: $LOG)"
    launch cd
}

cmd_up() {
    need_root; need_fabric
    running && { log "already running (pid $(cat "$PIDF"))"; return; }
    [ -f "$DISK" ] || die "no installed disk at $DISK - run $0 install first"
    launch disk
}

cmd_console() {
    [ -S "$SOLE" ] || die "no console socket - guest is not running"
    if command -v socat >/dev/null; then
        exec socat STDIO "UNIX-CONNECT:$SOLE"
    fi
    command -v python3 >/dev/null || die "apt install socat (or python3) to attach the console"
    exec python3 - "$SOLE" <<'PY'
import os, select, socket, sys
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
print("attached to the pfSense serial console; Ctrl-] to detach", file=sys.stderr)
while True:
    r, _, _ = select.select([s, 0], [], [])
    if s in r:
        d = s.recv(4096)
        if not d:
            break
        os.write(1, d)
    if 0 in r:
        d = os.read(0, 4096)
        if not d or d.endswith(b"\x1d"):
            break
        s.sendall(d)
PY
}

cmd_log() { [ -f "$LOG" ] && tail -n "${1:-40}" "$LOG" || echo "no console.log yet"; }

cmd_status() {
    if running; then
        printf 'guest: running pid %s\n' "$(cat "$PIDF")"
        ps -o etimes=,args= -p "$(cat "$PIDF")" 2>/dev/null | cut -c1-100
    else
        printf 'guest: stopped\n'
    fi
    # qemu-img cannot open the image while the running guest holds the lock, so
    # report the configured size instead of the empty query result.
    local size
    size=$(qemu-img info "$DISK" 2>/dev/null | awk '/virtual size/{print $3,$4}')
    printf 'disk : %s\n' "${size:-$DISK (${DISK_GB} GiB, locked by the running guest)}"
    printf 'kvm  : %s\n' "$(ls /dev/kvm 2>/dev/null || echo absent)"
    for t in "$WAN_TAP" "$LAN_TAP"; do
        printf '%-12s carrier=%s %s\n' "$t" \
            "$(cat /sys/class/net/$t/carrier 2>/dev/null || echo -)" \
            "$(bridge link show dev "$t" 2>/dev/null | grep -oE 'state [a-z]+' || echo '-')"
    done
    [ -f "$LOG" ] && printf 'console: %s bytes\n' "$(wc -c < "$LOG")"
}

cmd_down() {
    need_root
    if running; then
        kill "$(cat "$PIDF")" 2>/dev/null || true
        sleep 2
        kill -9 "$(cat "$PIDF")" 2>/dev/null || true
    fi
    [ -f "$LOGPID" ] && kill "$(cat "$LOGPID")" 2>/dev/null || true
    rm -f "$PIDF" "$LOGPID"
    log "guest stopped (disk kept at $DISK)"
}

case "${1:-}" in
    prepare) cmd_prepare ;;
    install) cmd_install ;;
    up) cmd_up ;;
    down) cmd_down ;;
    console) cmd_console ;;
    log) cmd_log "${2:-40}" ;;
    status) cmd_status ;;
    *) die "usage: $0 {prepare|install|up|down|console|status|log [n]}" ;;
esac
