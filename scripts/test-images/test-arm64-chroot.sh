#!/usr/bin/env bash
# test-arm64-chroot.sh - Verify the remastered Raspberry Pi 4/5 arm64 eBlockerOS 4 disk image.
#
# Checks:
#   - Boot partition (FAT) contains kernel / config.txt
#   - Root partition (ext4) passes dpkg --audit
#   - apt-mark showhold holds eblocker-icapserver, eblocker-certificate-validator, eblocker-ui
#   - /opt/eblocker-icap/bin/eblocker-tls-forwarder is a valid aarch64 ELF binary and executes
#   - eblocker-tls-forwarder.service is installed & enabled
#   - Patched configs/classes from PRs #494-#522 are present in installed packages
#
# Usage:
#   sudo ./scripts/test-images/test-arm64-chroot.sh --image <rpi-arm64.img>

set -euo pipefail

IMAGE_PATH=""
LOOP_DEV=""
WORK_DIR=""
MOUNT_DIR=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image) IMAGE_PATH="$2"; shift 2 ;;
    *) echo "Usage: sudo $0 --image <rpi-arm64.img>" >&2; exit 1 ;;
  esac
done

[[ "$EUID" -eq 0 ]] || { echo "ERROR: Must run as root (sudo)." >&2; exit 1; }
[[ -f "$IMAGE_PATH" ]] || { echo "ERROR: Image not found: $IMAGE_PATH" >&2; exit 1; }

cleanup() {
  set +e
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    rm -f "$MOUNT_DIR/usr/bin/qemu-aarch64-static" 2>/dev/null || true
    for mp in boot/firmware boot; do
      mountpoint -q "$MOUNT_DIR/$mp" 2>/dev/null && umount -l "$MOUNT_DIR/$mp" 2>/dev/null || true
    done
    mountpoint -q "$MOUNT_DIR" 2>/dev/null && umount -l "$MOUNT_DIR" 2>/dev/null || true
  fi
  [[ -n "$LOOP_DEV" ]] && losetup -d "$LOOP_DEV" 2>/dev/null || true
  [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]] && rm -rf "$WORK_DIR"
}
trap cleanup EXIT

WORK_DIR="$(mktemp -d /tmp/eblocker-arm64-test.XXXXXX)"
MOUNT_DIR="$WORK_DIR/mnt"
mkdir -p "$MOUNT_DIR"

TEST_IMG="$IMAGE_PATH"
if [[ "$IMAGE_PATH" == *.xz ]]; then
  TEST_IMG="$WORK_DIR/rpi.img"
  xzcat "$IMAGE_PATH" > "$TEST_IMG"
fi

LOOP_DEV="$(losetup --show -P -f "$TEST_IMG")"
partprobe "$LOOP_DEV" 2>/dev/null || true
sleep 1

mount "${LOOP_DEV}p2" "$MOUNT_DIR"
BOOT_MP="$MOUNT_DIR/boot/firmware"
[[ -d "$BOOT_MP" ]] || BOOT_MP="$MOUNT_DIR/boot"
mount "${LOOP_DEV}p1" "$BOOT_MP"

echo "==> [1/5] Checking RPi boot partition ($BOOT_MP)..."
[[ -f "$BOOT_MP/config.txt" ]] || { echo "FAIL: config.txt missing in boot partition" >&2; exit 1; }
ls "$BOOT_MP"/kernel*.img >/dev/null 2>&1 || { echo "FAIL: kernel*.img missing in boot partition" >&2; exit 1; }
echo "[PASS] RPi boot partition has config.txt and kernel image(s)."

HOST_ARCH="$(dpkg --print-architecture)"
if [[ "$HOST_ARCH" != "arm64" ]]; then
  cp "$(command -v qemu-aarch64-static)" "$MOUNT_DIR/usr/bin/qemu-aarch64-static"
fi

echo "==> [2/5] Checking arm64 ELF binary & execution of eblocker-tls-forwarder..."
BIN_PATH="$MOUNT_DIR/opt/eblocker-icap/bin/eblocker-tls-forwarder"
[[ -x "$BIN_PATH" ]] || { echo "FAIL: $BIN_PATH missing or not executable" >&2; exit 1; }
file "$BIN_PATH" | grep -qi "ARM aarch64" || { echo "FAIL: $BIN_PATH is not ARM aarch64: $(file "$BIN_PATH")" >&2; exit 1; }
chroot "$MOUNT_DIR" /opt/eblocker-icap/bin/eblocker-tls-forwarder -h 2>&1 | grep -qi "listen"
echo "[PASS] eblocker-tls-forwarder is valid aarch64 ELF and executes cleanly."

echo "==> [3/5] Checking systemd unit enablement..."
[[ -f "$MOUNT_DIR/lib/systemd/system/eblocker-tls-forwarder.service" ]] || { echo "FAIL: systemd unit missing" >&2; exit 1; }
[[ -L "$MOUNT_DIR/etc/systemd/system/multi-user.target.wants/eblocker-tls-forwarder.service" ]] || { echo "FAIL: systemd unit not enabled" >&2; exit 1; }
echo "[PASS] eblocker-tls-forwarder.service installed and enabled."

echo "==> [4/5] Checking dpkg --audit and apt-mark holds inside arm64 chroot..."
AUDIT_OUT="$(chroot "$MOUNT_DIR" dpkg --audit)"
[[ -z "$AUDIT_OUT" ]] || { echo "FAIL: dpkg --audit not clean: $AUDIT_OUT" >&2; exit 1; }
HOLDS="$(chroot "$MOUNT_DIR" apt-mark showhold)"
for pkg in eblocker-icapserver eblocker-certificate-validator eblocker-ui; do
  echo "$HOLDS" | grep -qx "$pkg" || { echo "FAIL: $pkg is not held!" >&2; exit 1; }
done
echo "[PASS] dpkg --audit clean and all 3 modified packages held."

echo "==> [5/5] Checking patched files/classes in arm64 rootfs..."
grep -q "bypass=on" "$MOUNT_DIR/opt/eblocker-icap/conf/squid.static"
grep -q "ExitOnOutOfMemoryError" "$MOUNT_DIR/opt/eblocker-icap/bin/eblocker-icapserver.sh"
python3 - "$MOUNT_DIR" <<'PYEOF'
import os, sys, zipfile
root_dir = sys.argv[1]
required = [
    "FatalErrorHandler.class",
    "NetworkFilterIndex.class",
    "QueryParamFilterIndex.class",
    "DomainCosmeticIndex.class",
    "DomainRuleSetFilter.class",
    "UpstreamTlsForwarderProcessor.class",
]
found = set()
for r, _, files in os.walk(os.path.join(root_dir, "opt/eblocker-icap")):
    for fn in files:
        if fn.endswith(".jar"):
            with zipfile.ZipFile(os.path.join(r, fn)) as zf:
                for n in zf.namelist():
                    for req in required:
                        if n.endswith(req):
                            found.add(req)
missing = set(required) - found
if missing:
    print(f"FAIL: Missing classes in arm64 eblocker-icapserver JARs: {sorted(missing)}", file=sys.stderr)
    sys.exit(1)
print(f"[PASS] All key integrated classes verified in arm64 JARs ({len(found)}/{len(required)}).")
PYEOF

echo "=== ARM64 RPi 4/5 IMAGE VERIFICATION PASSED ==="
