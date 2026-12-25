#!/usr/bin/env bash
# remaster-image.sh - Remaster official eBlockerOS 4 base disk image (amd64 or arm64).
#
# Steps performed inside the mounted base image:
#   1. Download & SHA-256 verify the official eBlockerOS 4 base image (x86_64 or RPi 4/5 arm64).
#   2. Attempt official eBlockerOS 4.1.x apt upgrade (if eBlocker repo is reachable/authorized).
#   3. Run isolated Debian Bookworm security/package dist-upgrade (modeled on eblocker-bookworm-audit.sh):
#      - Uses isolated bookworm / bookworm-updates / bookworm-security sources without altering /etc/apt.
#      - Simulates first and aborts if any package removal (^Remv ) or eblocker-* replacement is proposed.
#   4. Install our freshly built .deb packages (eblocker-icapserver, eblocker-certificate-validator, eblocker-ui).
#   5. Install arch-matched eblocker-tls-forwarder binary to /opt/eblocker-icap/bin/eblocker-tls-forwarder
#      and enable eblocker-tls-forwarder.service.
#   6. Hold our 3 customized packages via apt-mark hold so upstream auto-updates cannot overwrite them.
#   7. Verify dpkg --audit is clean, clean caches/temp files, unmount, and compress to .img.xz.
#
# Usage:
#   sudo ./scripts/build-images/remaster-image.sh \
#     --arch <amd64|arm64> \
#     --artifacts-dir <dir> \
#     --output <output.img> \
#     [--base-image <local.img.xz>] \
#     [--no-compress]

set -euo pipefail

# Official eBlockerOS 4.1.2 production base images
DEFAULT_AMD64_URL="https://eblocker.org/official-downloads/eBlockerVM-4.1.2-amd64-prod.img.xz"
DEFAULT_AMD64_XZ_SHA256="4e896e88bbd080cedf7aa937f46a86a25174662aea475e2f5b5b2686ddada5b0"

DEFAULT_ARM64_URL="https://downloads.eblocker.org/official/eBlocker-4.1.2-raspberry-pi-prod.img.xz"
DEFAULT_ARM64_IMG_SHA256="d22861526126fc20ffc589b337e79ebe6e8edd5e3f6cb3e362506e3e2151715c"
RPI_IMAGER_MANIFEST="https://downloads.raspberrypi.org/os_list_imagingutility_v4.json"

ARCH=""
ARTIFACTS_DIR=""
OUTPUT_IMG=""
BASE_IMAGE=""
COMPRESS=true
SKIP_EBLOCKER_UPGRADE="${SKIP_EBLOCKER_UPGRADE:-false}"
SKIP_DEBIAN_UPGRADE="${SKIP_DEBIAN_UPGRADE:-false}"
WORK_DIR=""
LOOP_DEV=""
MOUNT_DIR=""

usage() {
  cat <<EOF
Usage: sudo $0 --arch <amd64|arm64> --artifacts-dir <dir> --output <output.img> [options]

Options:
  --arch <amd64|arm64>    Target architecture (amd64 for x86 BIOS, arm64 for RPi 4/5)
  --artifacts-dir <dir>   Directory produced by build-artifacts.sh (contains debs/ and bin/<arch>/)
  --output <path.img>     Output raw .img path (if --no-compress is not set, also produces <path.img>.xz)
  --base-image <path>     Optional local base .img or .img.xz (skips download)
  --no-compress           Skip creating the .img.xz compressed output
EOF
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --artifacts-dir) ARTIFACTS_DIR="$2"; shift 2 ;;
    --output) OUTPUT_IMG="$2"; shift 2 ;;
    --base-image) BASE_IMAGE="$2"; shift 2 ;;
    --no-compress) COMPRESS=false; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

[[ "$EUID" -eq 0 ]] || { echo "ERROR: Must run as root (sudo)." >&2; exit 1; }
[[ "$ARCH" == "amd64" || "$ARCH" == "arm64" ]] || { echo "ERROR: --arch must be amd64 or arm64." >&2; exit 1; }
[[ -d "$ARTIFACTS_DIR/debs" ]] || { echo "ERROR: Missing $ARTIFACTS_DIR/debs" >&2; exit 1; }
[[ -x "$ARTIFACTS_DIR/bin/$ARCH/eblocker-tls-forwarder" ]] || { echo "ERROR: Missing $ARTIFACTS_DIR/bin/$ARCH/eblocker-tls-forwarder" >&2; exit 1; }
[[ -n "$OUTPUT_IMG" ]] || usage

cleanup() {
  set +e
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    rm -f "$MOUNT_DIR/usr/bin/qemu-aarch64-static" 2>/dev/null || true
    rm -rf "$MOUNT_DIR/tmp/eblocker-patch-stage" 2>/dev/null || true
    for mp in etc/resolv.conf run sys proc dev/pts dev boot/firmware boot; do
      if mountpoint -q "$MOUNT_DIR/$mp" 2>/dev/null; then
        umount -l "$MOUNT_DIR/$mp" 2>/dev/null || true
      fi
    done
    if mountpoint -q "$MOUNT_DIR" 2>/dev/null; then
      umount -l "$MOUNT_DIR" 2>/dev/null || true
    fi
  fi
  if [[ -n "$LOOP_DEV" ]]; then
    losetup -d "$LOOP_DEV" 2>/dev/null || true
  fi
  if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    rm -rf "$WORK_DIR"
  fi
}
trap cleanup EXIT

WORK_DIR="$(mktemp -d /tmp/eblocker-remaster.XXXXXX)"
MOUNT_DIR="$WORK_DIR/mnt"
mkdir -p "$MOUNT_DIR" "$(dirname "$OUTPUT_IMG")"

# 1. Obtain and verify base image
if [[ -z "$BASE_IMAGE" ]]; then
  BASE_IMAGE="$WORK_DIR/base-$ARCH.img.xz"
  if [[ "$ARCH" == "amd64" ]]; then
    echo "==> Downloading official eBlockerOS 4 amd64 base image..."
    curl -fL --retry 3 --retry-delay 5 -o "$BASE_IMAGE" "$DEFAULT_AMD64_URL"
    echo "$DEFAULT_AMD64_XZ_SHA256  $BASE_IMAGE" | sha256sum -c -
  else
    # Try resolving latest URL from Raspberry Pi Imager manifest, fallback to pinned default
    RESOLVED_URL=""
    if command -v jq >/dev/null 2>&1; then
      RESOLVED_URL="$(curl -fsSL "$RPI_IMAGER_MANIFEST" | jq -r '.. | objects | select((.name? // "" | test("eBlockerOS 4"; "i")) and (.url? != null)) | .url' | head -n 1 || true)"
    fi
    DL_URL="${RESOLVED_URL:-$DEFAULT_ARM64_URL}"
    echo "==> Downloading official eBlockerOS 4 arm64 RPi image from $DL_URL ..."
    curl -fL --retry 3 --retry-delay 5 -o "$BASE_IMAGE" "$DL_URL"
  fi
fi

echo "==> Extracting base image to $OUTPUT_IMG ..."
if [[ "$BASE_IMAGE" == *.xz ]]; then
  xzcat "$BASE_IMAGE" > "$OUTPUT_IMG"
elif [[ "$BASE_IMAGE" == *.gz ]]; then
  zcat "$BASE_IMAGE" > "$OUTPUT_IMG"
else
  cp --sparse=auto "$BASE_IMAGE" "$OUTPUT_IMG"
fi

if [[ "$ARCH" == "arm64" && "${DL_URL:-$DEFAULT_ARM64_URL}" == "$DEFAULT_ARM64_URL" ]]; then
  echo "==> Verifying extracted RPi .img SHA-256..."
  echo "$DEFAULT_ARM64_IMG_SHA256  $OUTPUT_IMG" | sha256sum -c -
fi

# 2. Attach loop device and detect root/boot partitions
LOOP_DEV="$(losetup --show -P -f "$OUTPUT_IMG")"
echo "==> Attached loop device: $LOOP_DEV"
partprobe "$LOOP_DEV" 2>/dev/null || true
sleep 1

ROOT_PART=""
BOOT_PART=""
if [[ "$ARCH" == "amd64" ]]; then
  # Official amd64 BIOS image has root on p1
  ROOT_PART="${LOOP_DEV}p1"
else
  # Official RPi arm64 image has FAT boot on p1 and ext4 root on p2
  BOOT_PART="${LOOP_DEV}p1"
  ROOT_PART="${LOOP_DEV}p2"
fi

echo "==> Mounting root partition $ROOT_PART"
mount "$ROOT_PART" "$MOUNT_DIR"

if [[ -n "$BOOT_PART" && -b "$BOOT_PART" ]]; then
  if [[ -d "$MOUNT_DIR/boot/firmware" ]]; then
    mount "$BOOT_PART" "$MOUNT_DIR/boot/firmware"
  elif [[ -d "$MOUNT_DIR/boot" ]]; then
    mount "$BOOT_PART" "$MOUNT_DIR/boot"
  fi
fi

# Bind mounts for chroot
mount --bind /dev "$MOUNT_DIR/dev"
mount --bind /dev/pts "$MOUNT_DIR/dev/pts"
mount --bind /proc "$MOUNT_DIR/proc"
mount --bind /sys "$MOUNT_DIR/sys"
mount --bind /run "$MOUNT_DIR/run"

# Preserve resolv.conf safely for chroot networking
if [[ -L "$MOUNT_DIR/etc/resolv.conf" ]]; then
  ORIG_RESOLV_TARGET="$(readlink "$MOUNT_DIR/etc/resolv.conf")"
  rm -f "$MOUNT_DIR/etc/resolv.conf"
  cp /etc/resolv.conf "$MOUNT_DIR/etc/resolv.conf"
else
  mount --bind /etc/resolv.conf "$MOUNT_DIR/etc/resolv.conf"
fi

# If cross-architecture (x86_64 host remastering arm64 image), copy qemu-aarch64-static
HOST_ARCH="$(dpkg --print-architecture)"
if [[ "$ARCH" == "arm64" && "$HOST_ARCH" != "arm64" ]]; then
  if command -v qemu-aarch64-static >/dev/null 2>&1; then
    cp "$(command -v qemu-aarch64-static)" "$MOUNT_DIR/usr/bin/qemu-aarch64-static"
  else
    echo "ERROR: Cross-remastering arm64 on $HOST_ARCH requires qemu-user-static." >&2
    exit 1
  fi
fi

# Stage our built artifacts inside the chroot
STAGE_DIR="$MOUNT_DIR/tmp/eblocker-patch-stage"
mkdir -p "$STAGE_DIR/debs" "$STAGE_DIR/bin" "$STAGE_DIR/keys"
cp -f "$ARTIFACTS_DIR/debs/"*.deb "$STAGE_DIR/debs/"
cp -f "$ARTIFACTS_DIR/bin/$ARCH/eblocker-tls-forwarder" "$STAGE_DIR/bin/eblocker-tls-forwarder"

# Fetch public open-source build client cert/key from eblocker/eblocker-build for official 4.1.x apt.eblocker.org upgrade
if [[ "$SKIP_EBLOCKER_UPGRADE" != "true" ]]; then
  curl -fsSL -o "$STAGE_DIR/keys/license.cert" "https://raw.githubusercontent.com/eblocker/eblocker-build/main/eblocker-vm/files/license.cert" || true
  curl -fsSL -o "$STAGE_DIR/keys/license.key" "https://raw.githubusercontent.com/eblocker/eblocker-build/main/eblocker-vm/files/license.key" || true
fi

# 3. Run in-chroot upgrade, Debian Bookworm audit-safe dist-upgrade, patch install, and apt-mark hold
echo "==> Entering chroot ($ARCH) to upgrade base OS and install integrated patches..."
chroot "$MOUNT_DIR" /bin/bash -euxo pipefail <<CHROOT_EOF
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

# Prevent services from starting inside chroot during dpkg/apt operations
cat > /usr/sbin/policy-rc.d <<'POLICY'
#!/bin/sh
exit 101
POLICY
chmod +x /usr/sbin/policy-rc.d

cleanup_chroot() {
  rm -f /usr/sbin/policy-rc.d
  rm -rf /tmp/bookworm-upgrade-apt
}
trap cleanup_chroot EXIT

echo "--- [chroot] Current eBlocker package versions ---"
dpkg-query -W -f='\${binary:Package}\t\${Version}\n' 'eblocker-*' squid 2>/dev/null || true

# Step A: Attempt official eBlocker 4.1.x update via existing eBlocker APT sources
if [ "$SKIP_EBLOCKER_UPGRADE" != "true" ]; then
  echo "--- [chroot] Attempting upstream eBlockerOS 4.1.x update ---"
  KEYS_BACKUP_DIR="/tmp/eblocker-keys-orig"
  mkdir -p "\$KEYS_BACKUP_DIR" /opt/eblocker-icap/keys
  [ -f /opt/eblocker-icap/keys/license.cert ] && cp -a /opt/eblocker-icap/keys/license.cert "\$KEYS_BACKUP_DIR/" || true
  [ -f /opt/eblocker-icap/keys/license.key ] && cp -a /opt/eblocker-icap/keys/license.key "\$KEYS_BACKUP_DIR/" || true

  if [ -s /tmp/eblocker-patch-stage/keys/license.cert ] && [ -s /tmp/eblocker-patch-stage/keys/license.key ]; then
    install -m 0644 /tmp/eblocker-patch-stage/keys/license.cert /opt/eblocker-icap/keys/license.cert
    install -m 0644 /tmp/eblocker-patch-stage/keys/license.key /opt/eblocker-icap/keys/license.key
  fi

  if apt-get update -o Acquire::Retries=2 -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20; then
    apt-get -y --only-upgrade -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" \
      install eblocker-baseconfig eblocker-icapserver eblocker-certificate-validator eblocker-ui \
      eblocker-lists eblocker-coredns eblocker-network-tools eblocker-squid eblocker-squid-common || true
  else
    echo "WARN: Upstream apt.eblocker.org update skipped (repo unreachable or requires live license cert)."
  fi

  # Restore original factory key state
  rm -f /opt/eblocker-icap/keys/license.cert /opt/eblocker-icap/keys/license.key
  [ -f "\$KEYS_BACKUP_DIR/license.cert" ] && cp -a "\$KEYS_BACKUP_DIR/license.cert" /opt/eblocker-icap/keys/ || true
  [ -f "\$KEYS_BACKUP_DIR/license.key" ] && cp -a "\$KEYS_BACKUP_DIR/license.key" /opt/eblocker-icap/keys/ || true
  rm -rf "\$KEYS_BACKUP_DIR"
fi

# Step B: Safe isolated Debian Bookworm security/package upgrade (modeled on eblocker-bookworm-audit.sh)
if [ "$SKIP_DEBIAN_UPGRADE" != "true" ]; then
  echo "--- [chroot] Running safe isolated Debian Bookworm dist-upgrade ---"
  # Prevent grub-pc postinst from failing on an unset block device inside chroot
  if dpkg-query -W -f='\${Status}' grub-pc 2>/dev/null | grep -q "install ok installed"; then
    echo "grub-pc grub-pc/install_devices_empty boolean true" | debconf-set-selections
    echo "grub-pc grub-pc/install_devices multiselect" | debconf-set-selections
  fi

  mkdir -p /tmp/bookworm-upgrade-apt/lists/partial
  cat > /tmp/bookworm-upgrade-apt/sources.list <<'SOURCES'
deb https://deb.debian.org/debian bookworm main non-free-firmware
deb https://deb.debian.org/debian bookworm-updates main non-free-firmware
deb https://security.debian.org/debian-security bookworm-security main non-free-firmware
SOURCES

  APT_OPTS=(
    -o "Dir::Etc::sourcelist=/tmp/bookworm-upgrade-apt/sources.list"
    -o "Dir::Etc::sourceparts=-"
    -o "Dir::State::lists=/tmp/bookworm-upgrade-apt/lists"
    -o "Dpkg::Options::=--force-confdef"
    -o "Dpkg::Options::=--force-confold"
  )

  apt-get "\${APT_OPTS[@]}" update
  SIM_LOG="/tmp/bookworm-upgrade-apt/simulation.txt"
  apt-get "\${APT_OPTS[@]}" -s dist-upgrade > "\$SIM_LOG"

  if grep -q '^Remv ' "\$SIM_LOG"; then
    echo "ERROR: Debian Bookworm dist-upgrade proposed package removals; aborting for safety:" >&2
    grep '^Remv ' "\$SIM_LOG" >&2
    exit 1
  fi
  if grep -Eq '^Inst eblocker-' "\$SIM_LOG"; then
    echo "ERROR: Debian Bookworm dist-upgrade proposed replacing eblocker-* packages; aborting:" >&2
    grep -E '^Inst eblocker-' "\$SIM_LOG" >&2
    exit 1
  fi

  apt-get "\${APT_OPTS[@]}" -y dist-upgrade

  # Refresh BIOS GRUB bootloader on the loop image if grub-pc is installed
  if [ "$ARCH" = "amd64" ] && command -v grub-install >/dev/null 2>&1; then
    grub-install --target=i386-pc --recheck "$LOOP_DEV" || true
    update-grub || true
  fi
fi

# Step C: Unhold if previously held, install our 3 patched .deb packages
echo "--- [chroot] Installing integrated eBlocker .deb packages ---"
apt-mark unhold eblocker-icapserver eblocker-certificate-validator eblocker-ui 2>/dev/null || true

dpkg --force-confdef --force-confold -i /tmp/eblocker-patch-stage/debs/*.deb || {
  echo "--- [chroot] Fixing any missing Debian dependencies ---"
  mkdir -p /tmp/bookworm-upgrade-apt/lists/partial
  cat > /tmp/bookworm-upgrade-apt/sources.list <<'SOURCES'
deb https://deb.debian.org/debian bookworm main non-free-firmware
deb https://deb.debian.org/debian bookworm-updates main non-free-firmware
deb https://security.debian.org/debian-security bookworm-security main non-free-firmware
SOURCES
  apt-get \
    -o "Dir::Etc::sourcelist=/tmp/bookworm-upgrade-apt/sources.list" \
    -o "Dir::Etc::sourceparts=-" \
    -o "Dir::State::lists=/tmp/bookworm-upgrade-apt/lists" \
    -o "Dpkg::Options::=--force-confdef" \
    -o "Dpkg::Options::=--force-confold" \
    -y -f install
}

# Step D: Install eblocker-tls-forwarder Go binary and enable its systemd unit
echo "--- [chroot] Installing eblocker-tls-forwarder ($ARCH) ---"
install -d -m 0755 /opt/eblocker-icap/bin
install -m 0755 -o root -g root /tmp/eblocker-patch-stage/bin/eblocker-tls-forwarder /opt/eblocker-icap/bin/eblocker-tls-forwarder
if [ -f /lib/systemd/system/eblocker-tls-forwarder.service ]; then
  systemctl enable eblocker-tls-forwarder.service || ln -sf /lib/systemd/system/eblocker-tls-forwarder.service /etc/systemd/system/multi-user.target.wants/eblocker-tls-forwarder.service
else
  echo "ERROR: /lib/systemd/system/eblocker-tls-forwarder.service missing after installing eblocker-icapserver .deb!" >&2
  exit 1
fi

# Step E: Freeze (apt-mark hold) our 3 customized packages
echo "--- [chroot] Holding customized eBlocker packages ---"
apt-mark hold eblocker-icapserver eblocker-certificate-validator eblocker-ui

echo "--- [chroot] Verifying dpkg --audit and holds ---"
AUDIT_OUT="\$(dpkg --audit)"
if [ -n "\$AUDIT_OUT" ]; then
  echo "ERROR: dpkg --audit is not clean:" >&2
  echo "\$AUDIT_OUT" >&2
  exit 1
fi
apt-mark showhold
dpkg-query -W -f='\${binary:Package}\t\${Version}\n' 'eblocker-*' squid 2>/dev/null || true

# Step F: Clean caches and temporary build artifacts
apt-get clean
rm -rf /var/cache/apt/archives/*.deb /var/cache/apt/archives/partial/* /tmp/eblocker-patch-stage
CHROOT_EOF

# Restore resolv.conf symlink if it was originally a symlink
if [[ -n "${ORIG_RESOLV_TARGET:-}" ]]; then
  rm -f "$MOUNT_DIR/etc/resolv.conf"
  ln -s "$ORIG_RESOLV_TARGET" "$MOUNT_DIR/etc/resolv.conf"
fi

# Unmount cleanly before compressing
sync
cleanup
trap - EXIT

echo "==> Remastered raw image ready: $OUTPUT_IMG ($(du -h "$OUTPUT_IMG" | cut -f1))"

if [[ "$COMPRESS" == "true" ]]; then
  echo "==> Compressing to ${OUTPUT_IMG}.xz ..."
  xz -T0 -3 -k -f "$OUTPUT_IMG"
  sha256sum "${OUTPUT_IMG}.xz" > "${OUTPUT_IMG}.xz.sha256"
  echo "==> Compressed image ready: ${OUTPUT_IMG}.xz ($(du -h "${OUTPUT_IMG}.xz" | cut -f1))"
fi
