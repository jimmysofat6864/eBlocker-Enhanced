#!/usr/bin/env bash
# test-x86-qemu.sh - Boot a disposable copy of a built x86_64 eBlocker image (BIOS or UEFI)
# in QEMU and execute the 25-PR functional test suite (run-live-tests.py) inside the live OS.
#
# Usage:
#   sudo ./scripts/test-images/test-x86-qemu.sh \
#     --image <path.img> \
#     --boot <bios|uefi> \
#     [--mode <full|boot-only>] \
#     [--timeout 600]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE_PATH=""
BOOT_MODE="bios"
TEST_MODE="full"
TIMEOUT_SEC=600
MAX_SIZE_MIB=""
WORK_DIR=""
LOOP_DEV=""
MOUNT_DIR=""

usage() {
  echo "Usage: sudo $0 --image <path.img> --boot <bios|uefi> [--mode <full|boot-only>] [--max-size-mib N] [--timeout N]" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image) IMAGE_PATH="$2"; shift 2 ;;
    --boot) BOOT_MODE="$2"; shift 2 ;;
    --mode) TEST_MODE="$2"; shift 2 ;;
    --max-size-mib) MAX_SIZE_MIB="$2"; shift 2 ;;
    --timeout) TIMEOUT_SEC="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

[[ "$EUID" -eq 0 ]] || { echo "ERROR: Must run as root (sudo)." >&2; exit 1; }
[[ -f "$IMAGE_PATH" ]] || { echo "ERROR: Image not found: $IMAGE_PATH" >&2; exit 1; }
[[ "$BOOT_MODE" == "bios" || "$BOOT_MODE" == "uefi" ]] || { echo "ERROR: --boot must be bios or uefi" >&2; exit 1; }
[[ -f "$SCRIPT_DIR/run-live-tests.py" ]] || { echo "ERROR: Missing $SCRIPT_DIR/run-live-tests.py" >&2; exit 1; }

cleanup() {
  set +e
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    for mp in etc/resolv.conf run sys proc dev; do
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

WORK_DIR="$(mktemp -d /tmp/eblocker-qemu-test.XXXXXX)"
MOUNT_DIR="$WORK_DIR/mnt"
TEST_IMG="$WORK_DIR/disposable.img"
SERIAL_LOG="$WORK_DIR/serial.log"
mkdir -p "$MOUNT_DIR"

echo "==> Preparing disposable copy of $IMAGE_PATH for $BOOT_MODE ($TEST_MODE) test..."
if [[ "$IMAGE_PATH" == *.xz ]]; then
  xzcat "$IMAGE_PATH" > "$TEST_IMG"
else
  cp --sparse=auto "$IMAGE_PATH" "$TEST_IMG"
fi

# Optional image size guard (e.g., 8GB shrunken UEFI <= 7450 MiB)
if [[ -n "$MAX_SIZE_MIB" ]]; then
  ACTUAL_BYTES="$(stat -c%s "$TEST_IMG")"
  ACTUAL_MIB=$(( (ACTUAL_BYTES + 1048575) / 1048576 ))
  echo "==> Image size check: ${ACTUAL_MIB} MiB (max allowed: ${MAX_SIZE_MIB} MiB)"
  if (( ACTUAL_MIB > MAX_SIZE_MIB )); then
    echo "ERROR: Image exceeds max allowed size (${ACTUAL_MIB} MiB > ${MAX_SIZE_MIB} MiB)" >&2
    exit 1
  fi
fi

# Inject temporary one-shot CI test service into disposable copy ONLY
LOOP_DEV="$(losetup --show -P -f "$TEST_IMG")"
partprobe "$LOOP_DEV" 2>/dev/null || true
sleep 1
mount "${LOOP_DEV}p1" "$MOUNT_DIR"

# Install python3 into the disposable test copy only (never into the released image)
if [[ ! -x "$MOUNT_DIR/usr/bin/python3" ]]; then
  echo "==> Installing python3 into disposable test copy..."
  mount --bind /dev "$MOUNT_DIR/dev"
  mount --bind /proc "$MOUNT_DIR/proc"
  mount --bind /sys "$MOUNT_DIR/sys"
  mount --bind /run "$MOUNT_DIR/run"
  ORIG_RESOLV=""
  if [[ -L "$MOUNT_DIR/etc/resolv.conf" ]]; then
    ORIG_RESOLV="$(readlink "$MOUNT_DIR/etc/resolv.conf")"
    rm -f "$MOUNT_DIR/etc/resolv.conf"
    cp /etc/resolv.conf "$MOUNT_DIR/etc/resolv.conf"
  else
    mount --bind /etc/resolv.conf "$MOUNT_DIR/etc/resolv.conf"
  fi

  chroot "$MOUNT_DIR" /bin/bash -euo pipefail <<'PY_CHROOT'
export DEBIAN_FRONTEND=noninteractive
mkdir -p /tmp/py-apt/lists/partial
echo "deb https://deb.debian.org/debian bookworm main" > /tmp/py-apt/sources.list
apt-get -o Dir::Etc::sourcelist=/tmp/py-apt/sources.list -o Dir::Etc::sourceparts=- -o Dir::State::lists=/tmp/py-apt/lists update -qq
apt-get -o Dir::Etc::sourcelist=/tmp/py-apt/sources.list -o Dir::Etc::sourceparts=- -o Dir::State::lists=/tmp/py-apt/lists install -y -qq --no-install-recommends python3
rm -rf /tmp/py-apt
PY_CHROOT

  if [[ -n "$ORIG_RESOLV" ]]; then
    rm -f "$MOUNT_DIR/etc/resolv.conf"
    ln -s "$ORIG_RESOLV" "$MOUNT_DIR/etc/resolv.conf"
  else
    umount -l "$MOUNT_DIR/etc/resolv.conf" 2>/dev/null || true
  fi
  for mp in run sys proc dev; do
    umount -l "$MOUNT_DIR/$mp" 2>/dev/null || true
  done
fi

mkdir -p "$MOUNT_DIR/opt/eblocker-ci-test"
cp -f "$SCRIPT_DIR/run-live-tests.py" "$MOUNT_DIR/opt/eblocker-ci-test/run-live-tests.py"
chmod 0755 "$MOUNT_DIR/opt/eblocker-ci-test/run-live-tests.py"

cat > "$MOUNT_DIR/opt/eblocker-ci-test/run-and-poweroff.sh" <<EOF
#!/usr/bin/env bash
set +e
LOG_FILE="/opt/eblocker-ci-test/test-output.log"
RC_FILE="/opt/eblocker-ci-test/exit-code"
{
  echo "=== EBLOCKER_CI_TEST_START boot=${BOOT_MODE} mode=${TEST_MODE} ==="
  python3 -u /opt/eblocker-ci-test/run-live-tests.py --boot "${BOOT_MODE}" --mode "${TEST_MODE}"
  RC=\$?
  echo "=== EBLOCKER_CI_TEST_EXIT_CODE=\${RC} ==="
  echo "\${RC}" > "\${RC_FILE}"
} > "\${LOG_FILE}" 2>&1
cat "\${LOG_FILE}" > /dev/ttyS0 2>/dev/null || true
sync
sleep 2
systemctl poweroff || poweroff -f
EOF
chmod 0755 "$MOUNT_DIR/opt/eblocker-ci-test/run-and-poweroff.sh"

cat > "$MOUNT_DIR/etc/systemd/system/eblocker-ci-test.service" <<'EOF'
[Unit]
Description=eBlocker Disposable CI Functional Test Runner
After=multi-user.target network-online.target icapserver.service squid.service eblocker-tls-forwarder.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/opt/eblocker-ci-test/run-and-poweroff.sh
StandardOutput=journal+console
StandardError=journal+console
TimeoutStartSec=480

[Install]
WantedBy=multi-user.target
EOF

mkdir -p "$MOUNT_DIR/etc/systemd/system/multi-user.target.wants"
ln -sf /etc/systemd/system/eblocker-ci-test.service "$MOUNT_DIR/etc/systemd/system/multi-user.target.wants/eblocker-ci-test.service"

# Enable serial console logging on GRUB for visibility in CI
if [[ -f "$MOUNT_DIR/boot/grub/grub.cfg" ]]; then
  sed -i -E 's/(linux[[:space:]].*root=[^[:space:]]+)/\1 console=ttyS0,115200n8 console=tty0/g' "$MOUNT_DIR/boot/grub/grub.cfg"
fi

sync
umount "$MOUNT_DIR"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

# Build QEMU command
QEMU_ARGS=(
  -m 2048
  -smp 2
  -drive "file=$TEST_IMG,format=raw,if=virtio"
  -netdev user,id=net0
  -device e1000,netdev=net0
  -nographic
  -serial "file:$SERIAL_LOG"
)

if [[ -e /dev/kvm && -r /dev/kvm && -w /dev/kvm ]]; then
  echo "==> KVM acceleration available; using -enable-kvm -cpu host"
  QEMU_ARGS+=(-enable-kvm -cpu host)
else
  echo "==> KVM not available; falling back to TCG software emulation"
  QEMU_ARGS+=(-accel tcg -cpu max)
fi

if [[ "$BOOT_MODE" == "uefi" ]]; then
  OVMF_CODE=""
  for candidate in \
    /usr/share/OVMF/OVMF_CODE_4M.fd \
    /usr/share/OVMF/OVMF_CODE.fd \
    /usr/share/ovmf/OVMF.fd; do
    if [[ -f "$candidate" ]]; then
      OVMF_CODE="$candidate"
      break
    fi
  done
  [[ -n "$OVMF_CODE" ]] || { echo "ERROR: OVMF UEFI firmware not found (install ovmf)." >&2; exit 1; }
  OVMF_VARS_SRC="${OVMF_CODE/CODE/VARS}"
  OVMF_VARS="$WORK_DIR/OVMF_VARS.fd"
  if [[ -f "$OVMF_VARS_SRC" ]]; then
    cp "$OVMF_VARS_SRC" "$OVMF_VARS"
    QEMU_ARGS+=(
      -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
      -drive "if=pflash,format=raw,file=$OVMF_VARS"
    )
  else
    QEMU_ARGS+=(-bios "$OVMF_CODE")
  fi
fi

echo "==> Booting QEMU ($BOOT_MODE, timeout=${TIMEOUT_SEC}s)..."
set +e
timeout --foreground "$TIMEOUT_SEC" qemu-system-x86_64 "${QEMU_ARGS[@]}"
QEMU_RC=$?
set -e

if [[ "$QEMU_RC" -eq 124 ]]; then
  echo "ERROR: QEMU test timed out after ${TIMEOUT_SEC}s" >&2
  [[ -f "$SERIAL_LOG" ]] && tail -n 80 "$SERIAL_LOG"
  exit 1
fi

# Read persisted test log & exit code directly from disposable image
LOOP_DEV="$(losetup --show -P -f "$TEST_IMG")"
partprobe "$LOOP_DEV" 2>/dev/null || true
sleep 1
mount -o ro "${LOOP_DEV}p1" "$MOUNT_DIR"

echo "==================== EBLOCKER LIVE TEST OUTPUT ===================="
if [[ -f "$MOUNT_DIR/opt/eblocker-ci-test/test-output.log" ]]; then
  cat "$MOUNT_DIR/opt/eblocker-ci-test/test-output.log"
else
  echo "(test-output.log not found on guest; falling back to serial log)"
  [[ -f "$SERIAL_LOG" ]] && cat "$SERIAL_LOG"
fi
echo "==================================================================="

TEST_RC=""
if [[ -f "$MOUNT_DIR/opt/eblocker-ci-test/exit-code" ]]; then
  TEST_RC="$(tr -d '[:space:]' < "$MOUNT_DIR/opt/eblocker-ci-test/exit-code")"
fi

umount "$MOUNT_DIR"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

if [[ -z "$TEST_RC" ]]; then
  echo "ERROR: Test runner did not write exit-code (VM may have failed to boot)." >&2
  exit 1
fi

echo "==> QEMU ($BOOT_MODE / $TEST_MODE) finished with test exit code: $TEST_RC"
exit "$TEST_RC"
