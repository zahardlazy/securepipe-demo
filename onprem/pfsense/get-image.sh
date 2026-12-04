#!/usr/bin/env bash
# onprem/pfsense/get-image.sh - obtain and verify the pfSense installation media.
#
# WHY THIS SCRIPT EXISTS THE WAY IT DOES (verified 2026-12-02):
#   pfSense no longer publishes disk images for public download. Netgate's own
#   docs (install/download-installer-image.html) state images come from
#   https://shop.netgate.com/products/netgate-installer with a Netgate Store
#   account, and the Netgate Installer "does not contain installation packages
#   for pfSense software, it fetches them over the Internet" - so the VM needs
#   working egress during install, which is what sp-br-wan + NAT provides.
#   Probed today: files.pfsense.org serves nothing (every path 404, TLS cert
#   expired 2026-08-27), pkg.pfsense.org / pkg.pfsense.io do not resolve,
#   downloads.pfsense.org and the usual CE mirrors are gone, and archive.org has
#   no CE 26.x item. Third-party re-uploads of a firewall image are not used:
#   an unverifiable ISO under a VM that will hold the lab's secrets is a
#   supply-chain risk, not a shortcut.
#
# So the image is supplied by a human once, and this script only verifies and
# converts it. It refuses to silently substitute another firewall OS.
set -euo pipefail

RUNTIME=${SP_PFSENSE_RUNTIME:-/var/lib/securepipe-pfsense}
SRC=${SP_PFSENSE_SRC:-}                       # path or https:// URL of the installer
EXPECT_SHA=${SP_PFSENSE_SHA256:-}             # published checksum, never optional
# Netgate publishes this for netgate-installer-v1.2-RELEASE-amd64.iso.gz.
DOC_SHA_amd64_iso=184514fe7df0d339362c1e33fa051c464577a450528759b343ade894c7c57955

log() { printf '[get-image] %s\n' "$*"; }
die() { printf '[get-image] ERROR: %s\n' "$*" >&2; exit 1; }

[ -n "$SRC" ] || die "SP_PFSENSE_SRC is required: local path or https URL of the Netgate Installer image.
  Download it from https://shop.netgate.com/products/netgate-installer (free Netgate
  Store account, amd64 ISO or memstick image), then re-run:
    SP_PFSENSE_SRC=~/Downloads/netgate-installer-v1.2-RELEASE-amd64.iso.gz \\
    SP_PFSENSE_SHA256=$DOC_SHA_amd64_iso  onprem/pfsense/get-image.sh"
[ -n "$EXPECT_SHA" ] || die "SP_PFSENSE_SHA256 is required - an unverified firewall image will not be booted"
case "$EXPECT_SHA" in
    *[!0-9a-fA-F]*|"") die "SP_PFSENSE_SHA256 must be hex" ;;
esac
[ "${#EXPECT_SHA}" = 64 ] || die "SP_PFSENSE_SHA256 must be 64 hex chars (sha256), got ${#EXPECT_SHA}"
if printf %s "$SRC" | grep -qiE 'opnsense|frrouting|vyos|iptables'; then
    die "this script is for pfSense media only; $SRC names a different product"
fi

install -d "$RUNTIME/images"
DEST="$RUNTIME/images/$(basename "$SRC")"

if printf %s "$SRC" | grep -qE '^https?://'; then
    log "downloading $SRC"
    curl -fL --retry 3 --retry-delay 2 -o "$DEST.part" "$SRC"
    mv "$DEST.part" "$DEST"
else
    [ -f "$SRC" ] || die "no such file: $SRC"
    if [ ! -f "$DEST" ] || [ "$SRC" -nt "$DEST" ]; then cp -f "$SRC" "$DEST"; fi
fi

actual=$(sha256sum "$DEST" | cut -d' ' -f1)
log "sha256 $actual"
[ "$actual" = "$(printf %s "$EXPECT_SHA" | tr 'A-F' 'a-f')" ] \
    || die "checksum mismatch - expected $EXPECT_SHA. Refusing to use this image."
log "checksum verified against the published value"

# Normalise to the raw form QEMU boots from, keeping the verified original.
case "$DEST" in
    *.gz)  gunzip -kf "$DEST"; PLAIN="${DEST%.gz}" ;;
    *.bz2) bzcat "$DEST" > "${DEST%.bz2}"; PLAIN="${DEST%.bz2}" ;;
    *)     PLAIN="$DEST" ;;
esac
if printf %s "$DEST" | grep -qiE '\.iso(\.gz)?$'; then
    DISK="$RUNTIME/pfsense-cd.iso"
    [ "$DEST" = "$PLAIN" ] || cp -f "$PLAIN" "$DISK" || true
    [ -f "$DISK" ] || cp -f "$DEST" "$DISK"
    log "install media ready at $DISK (CD-ROM boot)"
    printf '%s\n' "$DISK"
else
    DISK="$RUNTIME/pfsense-base.img"
    [ "$DEST" = "$PLAIN" ] || cp -f "$PLAIN" "$DISK" || true
    [ -f "$DISK" ] || cp -f "$DEST" "$DISK"
    qemu-img convert -f raw -O qcow2 "$DISK" "$RUNTIME/pfsense-base.qcow2"
    log "install media ready at $DISK (disk image, qcow2 copy created)"
    printf '%s\n' "$DISK"
fi
printf 'sha256=%s\n' "$actual" > "$RUNTIME/image-verified"
log "recorded verification marker in $RUNTIME/image-verified"
