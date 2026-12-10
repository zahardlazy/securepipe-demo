#!/usr/bin/env bash
# onprem/multihost/join-linux.sh - prepare a Linux PC as SecurePipe machine 2.
#
# Do not run this file by hand: on machine 1 run `bash onprem/multihost/invite.sh`
# (or press "Tạo lời mời" on the Nodes page). It prints one line for a terminal on
# the new PC; that line downloads this file at a pinned commit, checks its SHA-256
# and runs it with sudo.
#
#   sudo bash join-linux.sh '<machine 1 ssh-ed25519 public key>' <one-time code>
#
# Idempotent. Steps: checks -> openssh-server + openssl -> sshd running, root login by
# key allowed -> machine 1's key for root -> ufw/firewalld: 22/tcp, 51820/udp ->
# /root/.securepipe-hello = HMAC(code, SSH host key fingerprint). Machine 1 then finds
# this PC on the LAN and joins it (WireGuard, VLAN 200, k3s agent) by itself.
# Supported: amd64, Debian/Ubuntu (apt) or Fedora/RHEL/Rocky/Alma (dnf).
set -euo pipefail
KEY=${1:-} CODE=${2:-}
say() { printf '\033[36m[machine 2]\033[0m %s\n' "$*"; }
die() { printf '\033[31m[machine 2] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run it with sudo (the invite line already does)"
[ "$(uname -s)" = Linux ] || die "this script is for Linux; Windows uses the PowerShell line"
[ "$(uname -m)" = x86_64 ] || die "machine 2 must be amd64 (this one is $(uname -m))"
grep -qi microsoft /proc/version 2>/dev/null && die "this is WSL: paste the Windows line into an Administrator PowerShell instead"
[[ $KEY =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]] || die "first argument must be machine 1's ssh-ed25519 public key"
[[ $CODE =~ ^[0-9a-f]{32}$ ]] || die "second argument must be the 32 hex characters of the invite code"

# --- packages --------------------------------------------------------------------
want=()
command -v sshd >/dev/null || [ -x /usr/sbin/sshd ] || want+=(openssh-server)
command -v openssl >/dev/null || want+=(openssl)
if [ ${#want[@]} -gt 0 ]; then
    say "installing ${want[*]}"
    if command -v apt-get >/dev/null; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${want[@]}" >/dev/null
    elif command -v dnf >/dev/null; then
        dnf install -y -q "${want[@]}" >/dev/null
    else
        die "no apt-get or dnf; install ${want[*]} by hand and paste the line again"
    fi
fi

# --- sshd: root may log in with a key (never with a password) -------------------------
if [ "$(/usr/sbin/sshd -T 2>/dev/null | awk '$1 == "permitrootlogin" {print $2}')" = no ]; then
    mkdir -p /etc/ssh/sshd_config.d
    echo 'PermitRootLogin prohibit-password' > /etc/ssh/sshd_config.d/10-securepipe.conf
    say "sshd: root login allowed with a key only"
fi
if [ -d /run/systemd/system ]; then
    unit=ssh; systemctl list-unit-files ssh.service >/dev/null 2>&1 || unit=sshd
    systemctl enable -q "$unit" 2>/dev/null || true
    systemctl restart "$unit"
else
    ssh-keygen -A >/dev/null; mkdir -p /run/sshd
    pkill -x sshd 2>/dev/null || true; /usr/sbin/sshd
fi
say "SSH server running"

install -d -m 700 /root/.ssh
touch /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys
awk -v k="$(echo "$KEY" | cut -d' ' -f2)" '$2 == k {f=1} END {exit !f}' /root/.ssh/authorized_keys \
    || echo "$KEY" >> /root/.ssh/authorized_keys
say "machine 1's key added for root"

# --- firewall (only if one is active) --------------------------------------------------
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
    ufw allow 22/tcp >/dev/null; ufw allow 51820/udp >/dev/null
    say "ufw: 22/tcp and 51820/udp allowed"
elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd -q --permanent --add-port=22/tcp --add-port=51820/udp; firewall-cmd -q --reload
    say "firewalld: 22/tcp and 51820/udp allowed"
fi

# --- prove this PC to machine 1 --------------------------------------------------------
[ -s /etc/ssh/ssh_host_ed25519_key.pub ] || ssh-keygen -A >/dev/null
fp=$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
( umask 077; printf %s "$fp" | openssl dgst -sha256 -hmac "$CODE" | awk '{print $NF}' > /root/.securepipe-hello )
ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<NF; i++) if ($i == "src") print $(i+1)}')
echo
say "READY (${ip:-no default route}). Machine 1 finds this PC by itself and joins it: nothing else to do here."
echo
