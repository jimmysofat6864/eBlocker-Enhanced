#!/usr/bin/env bash
# convert-uefi.sh - Convert a remastered x86_64 BIOS eBlocker .img into GPT/UEFI bootable image(s).
# Adapted from e94904/eBlocker-Legacy-Boot-to-UEFI-Converter (converter-script-os-4).
#
# Usage:
#   sudo ./scripts/build-images/convert-uefi.sh \
#     --input <patched-bios.img> \
#     --output <output-uefi.img> \
#     --mode <standard|shrunken> \
#     [--no-compress]

set -euo pipefail

INPUT_IMG=""
OUTPUT_IMG=""
MODE="standard"
COMPRESS=true
LOOP_DEV=""
MOUNT_DIR=""

usage() {
  echo "Usage: sudo $0 --input <bios.img> --output <uefi.img> --mode <standard|shrunken> [--no-compress]" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --input) INPUT_IMG="$2"; shift 2 ;;
    --output) OUTPUT_IMG="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    --no-compress) COMPRESS=false; shift ;;
    -h|--help) usage ;;
    *) echo "Unknown argument: $1" >&2; usage ;;
  esac
done

[[ "$EUID" -eq 0 ]] || { echo "ERROR: Must run as root (sudo)." >&2; exit 1; }
[[ -f "$INPUT_IMG" ]] || { echo "ERROR: Input image not found: $INPUT_IMG" >&2; exit 1; }
[[ -n "$OUTPUT_IMG" ]] || usage
[[ "$MODE" == "standard" || "$MODE" == "shrunken" ]] || { echo "ERROR: --mode must be standard or shrunken" >&2; exit 1; }

cleanup() {
  set +e
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    for mp in etc/resolv.conf run sys proc dev/pts dev boot/efi; do
      if mountpoint -q "$MOUNT_DIR/$mp" 2>/dev/null; then
        umount -l "$MOUNT_DIR/$mp" 2>/dev/null || true
      fi
    done
    if mountpoint -q "$MOUNT_DIR" 2>/dev/null; then
      umount -l "$MOUNT_DIR" 2>/dev/null || true
    fi
    rmdir "$MOUNT_DIR" 2>/dev/null || true
  fi
  if [[ -n "$LOOP_DEV" ]]; then
    losetup -d "$LOOP_DEV" 2>/dev/null || true
  fi
}
trap cleanup EXIT

mkdir -p "$(dirname "$OUTPUT_IMG")"
MOUNT_DIR="$(mktemp -d /tmp/eblocker-uefi-mnt.XXXXXX)"

echo "==> Copying input BIOS image to $OUTPUT_IMG ($MODE mode)..."
if [[ "$INPUT_IMG" == *.xz ]]; then
  xzcat "$INPUT_IMG" > "$OUTPUT_IMG"
else
  cp --sparse=auto "$INPUT_IMG" "$OUTPUT_IMG"
fi

if [[ "$MODE" == "shrunken" ]]; then
  echo "==> Shrinking ext4 root filesystem to 6800M for strict 8GB SSD/mSATA compatibility..."
  LOOP_DEV="$(losetup --show -P -f "$OUTPUT_IMG")"
  partprobe "$LOOP_DEV" 2>/dev/null || true
  sleep 1
  e2fsck -f -y "${LOOP_DEV}p1" || true
  resize2fs "${LOOP_DEV}p1" 6800M
  losetup -d "$LOOP_DEV"
  LOOP_DEV=""

  echo "==> Converting MBR -> GPT and creating 6800M root + 200M EFI partitions..."
  truncate -s +10M "$OUTPUT_IMG"
  sgdisk -g "$OUTPUT_IMG"
  sgdisk -d 1 "$OUTPUT_IMG"
  # 6800M = 13926400 sectors (start 2048 -> end 13928447)
  sgdisk -n 1:2048:13928447 -t 1:8300 "$OUTPUT_IMG"
  # 200M EFI = 409600 sectors (13928448 -> 14338047)
  sgdisk -n 2:13928448:14338047 -t 2:ef00 "$OUTPUT_IMG"

  echo "==> Truncating image to 7200M (fits 7.45 GiB drives) and relocating GPT backup header..."
  truncate -s 7200M "$OUTPUT_IMG"
  sgdisk -e "$OUTPUT_IMG"
else
  echo "==> Appending 200M for EFI System Partition and converting MBR -> GPT..."
  truncate -s +200M "$OUTPUT_IMG"
  sgdisk -g "$OUTPUT_IMG"
  sgdisk -n 2:0:0 -t 2:ef00 "$OUTPUT_IMG"
fi

LOOP_DEV="$(losetup --show -P -f "$OUTPUT_IMG")"
partprobe "$LOOP_DEV" 2>/dev/null || true
sleep 1

echo "==> Formatting EFI System Partition (${LOOP_DEV}p2) as FAT32..."
mkfs.vfat -F 32 "${LOOP_DEV}p2"

echo "==> Mounting root and EFI partitions..."
mount "${LOOP_DEV}p1" "$MOUNT_DIR"
mkdir -p "$MOUNT_DIR/boot/efi"
mount "${LOOP_DEV}p2" "$MOUNT_DIR/boot/efi"

mount --bind /dev "$MOUNT_DIR/dev"
mount --bind /dev/pts "$MOUNT_DIR/dev/pts"
mount --bind /proc "$MOUNT_DIR/proc"
mount --bind /sys "$MOUNT_DIR/sys"
mount --bind /run "$MOUNT_DIR/run"

if [[ -L "$MOUNT_DIR/etc/resolv.conf" ]]; then
  ORIG_RESOLV_TARGET="$(readlink "$MOUNT_DIR/etc/resolv.conf")"
  rm -f "$MOUNT_DIR/etc/resolv.conf"
  cp /etc/resolv.conf "$MOUNT_DIR/etc/resolv.conf"
else
  mount --bind /etc/resolv.conf "$MOUNT_DIR/etc/resolv.conf"
fi

EFI_PARTUUID="$(blkid -s PARTUUID -o value "${LOOP_DEV}p2")"

echo "==> Installing grub-efi-amd64 in chroot (PARTUUID=$EFI_PARTUUID)..."
chroot "$MOUNT_DIR" /bin/bash -euxo pipefail <<CHROOT_EOF
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

mkdir -p /tmp/uefi-apt/lists/partial
cat > /tmp/uefi-apt/sources.list <<'SOURCES'
deb https://deb.debian.org/debian bookworm main non-free-firmware
deb https://deb.debian.org/debian bookworm-updates main non-free-firmware
deb https://security.debian.org/debian-security bookworm-security main non-free-firmware
SOURCES

APT_OPTS=(
  -o "Dir::Etc::sourcelist=/tmp/uefi-apt/sources.list"
  -o "Dir::Etc::sourceparts=-"
  -o "Dir::State::lists=/tmp/uefi-apt/lists"
  -o "Dpkg::Options::=--force-confdef"
  -o "Dpkg::Options::=--force-confold"
)

apt-get "\${APT_OPTS[@]}" update
apt-get "\${APT_OPTS[@]}" install -y grub-efi-amd64
rm -rf /tmp/uefi-apt

# Add EFI partition to /etc/fstab (idempotent)
sed -i '/[[:space:]]\/boot\/efi[[:space:]]/d' /etc/fstab
echo "PARTUUID=${EFI_PARTUUID} /boot/efi vfat defaults 0 1" >> /etc/fstab

# Install UEFI GRUB bootloader (+ --removable for BOOTX64.EFI fallback)
grub-install --target=x86_64-efi --efi-directory=/boot/efi --boot-directory=/boot --no-nvram || true
grub-install --target=x86_64-efi --efi-directory=/boot/efi --boot-directory=/boot --removable --no-nvram
update-grub

apt-get clean
CHROOT_EOF

if [[ -n "${ORIG_RESOLV_TARGET:-}" ]]; then
  rm -f "$MOUNT_DIR/etc/resolv.conf"
  ln -s "$ORIG_RESOLV_TARGET" "$MOUNT_DIR/etc/resolv.conf"
fi

sync
cleanup
trap - EXIT

echo "==> UEFI ($MODE) raw image ready: $OUTPUT_IMG ($(du -h "$OUTPUT_IMG" | cut -f1))"

if [[ "$COMPRESS" == "true" ]]; then
  echo "==> Compressing to ${OUTPUT_IMG}.xz ..."
  xz -T0 -3 -k -f "$OUTPUT_IMG"
  sha256sum "${OUTPUT_IMG}.xz" > "${OUTPUT_IMG}.xz.sha256"
  echo "==> Compressed UEFI ($MODE) image ready: ${OUTPUT_IMG}.xz ($(du -h "${OUTPUT_IMG}.xz" | cut -f1))"
fi
