#!/usr/bin/env bash
# build-docker-image.sh - Package a remastered eBlockerOS 4 disk image's rootfs
# into a multi-arch-compatible Docker image (amd64 or arm64).
#
# Usage:
#   sudo ./scripts/build-images/build-docker-image.sh \
#     --image dist/x86-work/eBlockerOS-v4.0.3.1-enhanced-unofficial-amd64-bios.img \
#     --arch amd64 \
#     --tag ghcr.io/jimmysofat6864/eblocker-enhanced:v4.0.3.1-enhanced-unofficial-amd64 \
#     --version v4.0.3.1-enhanced-unofficial
set -euo pipefail

IMG=""
ARCH=""
TAG=""
VERSION="dev"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image)   IMG="$2"; shift 2 ;;
    --arch)    ARCH="$2"; shift 2 ;;
    --tag)     TAG="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$IMG" || -z "$ARCH" || -z "$TAG" ]]; then
  echo "ERROR: --image, --arch (amd64|arm64), and --tag are required." >&2
  exit 1
fi
if [[ ! -f "$IMG" ]]; then
  echo "ERROR: Image file not found: $IMG" >&2
  exit 1
fi
if [[ "$ARCH" != "amd64" && "$ARCH" != "arm64" ]]; then
  echo "ERROR: --arch must be amd64 or arm64 (got: $ARCH)" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
DOCKER_DIR="${REPO_ROOT}/docker"

WORK_DIR="$(mktemp -d /tmp/eblocker-docker-build.XXXXXX)"
MNT="${WORK_DIR}/mnt"
CTX="${WORK_DIR}/ctx"
LOOP_DEV=""

cleanup() {
  set +e
  if mountpoint -q "$MNT" 2>/dev/null; then
    umount "$MNT" 2>/dev/null || umount -l "$MNT" 2>/dev/null || true
  fi
  if [[ -n "$LOOP_DEV" ]]; then
    losetup -d "$LOOP_DEV" 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$MNT" "$CTX"

echo "=== [1/4] Attaching remastered disk image read-only: $IMG ==="
LOOP_DEV="$(losetup -fP --show --read-only "$IMG")"
udevadm settle 2>/dev/null || sleep 1

# Locate the ext4 root partition (works for both x86 BIOS p1 and RPi arm64 p2)
ROOT_PART=""
for p in "${LOOP_DEV}"p*; do
  [[ -b "$p" ]] || continue
  fstype="$(blkid -s TYPE -o value "$p" 2>/dev/null || true)"
  if [[ "$fstype" == "ext4" ]]; then
    ROOT_PART="$p"
  fi
done

if [[ -z "$ROOT_PART" ]]; then
  echo "ERROR: Could not find an ext4 root partition on $LOOP_DEV" >&2
  lsblk -f "$LOOP_DEV" || true
  exit 1
fi

echo "Found ext4 root partition: $ROOT_PART"
mount -o ro "$ROOT_PART" "$MNT"

if [[ ! -x "${MNT}/lib/systemd/systemd" ]]; then
  echo "ERROR: ${MNT}/lib/systemd/systemd not found — wrong root partition?" >&2
  exit 1
fi

echo "=== [2/4] Packing clean eBlockerOS rootfs into eblocker-rootfs.tar.zst ==="
tar --numeric-owner -cf - -C "$MNT" \
  --exclude='./proc/*' \
  --exclude='./sys/*' \
  --exclude='./dev/*' \
  --exclude='./run/*' \
  --exclude='./tmp/*' \
  . | zstd -T0 -9 -o "${CTX}/eblocker-rootfs.tar.zst"

ls -lh "${CTX}/eblocker-rootfs.tar.zst"

umount "$MNT"
losetup -d "$LOOP_DEV"
LOOP_DEV=""

echo "=== [3/4] Preparing Docker build context ==="
cp "${DOCKER_DIR}/Dockerfile" "${CTX}/Dockerfile"
cp "${DOCKER_DIR}/entrypoint.sh" "${CTX}/entrypoint.sh"

echo "=== [4/4] Building Docker image ${TAG} (linux/${ARCH}) ==="
docker build \
  --platform "linux/${ARCH}" \
  --build-arg "VERSION=${VERSION}" \
  -t "${TAG}" \
  "${CTX}"

docker images "${TAG}"
echo "=== Docker image build complete: ${TAG} ==="
