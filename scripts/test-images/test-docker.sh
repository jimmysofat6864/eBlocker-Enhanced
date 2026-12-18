#!/usr/bin/env bash
# test-docker.sh - Boot a disposable eBlockerOS 4 Docker container and run
# the full 25-PR live functional test suite (run-live-tests.py) inside it.
#
# Works natively on both amd64 and arm64 hosts. Never modifies the built image.
#
# Usage:
#   ./scripts/test-images/test-docker.sh --image <docker-tag> [--timeout 240]
set -euo pipefail

IMAGE=""
TIMEOUT=240

while [[ $# -gt 0 ]]; do
  case "$1" in
    --image)   IMAGE="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -z "$IMAGE" ]]; then
  echo "ERROR: --image is required." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CTR="eblocker-ci-test-$$"
VOL="eblocker-ci-vol-$$"

cleanup() {
  set +e
  docker rm -f "$CTR" >/dev/null 2>&1 || true
  docker volume rm -f "$VOL" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "=== [1/4] Starting disposable privileged container ($CTR) from $IMAGE ==="
docker volume create "$VOL" >/dev/null
docker run -d \
  --name "$CTR" \
  --hostname eblocker \
  --privileged \
  -v "${VOL}:/eblocker-root" \
  "$IMAGE" >/dev/null

echo "=== [2/4] Waiting for first-boot rootfs extraction and systemd startup (timeout ${TIMEOUT}s) ==="
DEADLINE=$(( $(date +%s) + TIMEOUT ))
BOOTED=0
while [[ $(date +%s) -lt $DEADLINE ]]; do
  if ! docker inspect -f '{{.State.Running}}' "$CTR" 2>/dev/null | grep -q true; then
    echo "ERROR: Container exited unexpectedly during startup!" >&2
    docker logs "$CTR" || true
    exit 1
  fi
  if docker exec "$CTR" test -f /eblocker-root/.initialized 2>/dev/null; then
    if docker exec "$CTR" chroot /eblocker-root systemctl list-units --no-pager >/dev/null 2>&1; then
      BOOTED=1
      break
    fi
  fi
  sleep 3
done

if [[ "$BOOTED" -ne 1 ]]; then
  echo "ERROR: Timed out waiting for systemd inside container!" >&2
  docker logs "$CTR" || true
  exit 1
fi
echo "Container initialized and systemd is responding."

echo "=== [3/4] Installing python3 into disposable container and copying test suite ==="
docker exec "$CTR" /bin/sh -eu -c '
  if [ ! -x /eblocker-root/usr/bin/python3 ]; then
    ORIG_RESOLV=""
    if [ -L /eblocker-root/etc/resolv.conf ]; then
      ORIG_RESOLV="$(readlink /eblocker-root/etc/resolv.conf)"
      rm -f /eblocker-root/etc/resolv.conf
      cp /etc/resolv.conf /eblocker-root/etc/resolv.conf
    elif [ -f /eblocker-root/etc/resolv.conf ]; then
      cp /eblocker-root/etc/resolv.conf /tmp/orig-resolv.conf
      cp /etc/resolv.conf /eblocker-root/etc/resolv.conf
    else
      cp /etc/resolv.conf /eblocker-root/etc/resolv.conf
    fi

    chroot /eblocker-root /bin/bash -euo pipefail -c "
      export DEBIAN_FRONTEND=noninteractive
      mkdir -p /tmp/py-apt/lists/partial
      echo \"deb https://deb.debian.org/debian bookworm main\" > /tmp/py-apt/sources.list
      for attempt in 1 2 3 4; do
        if apt-get -o Dir::Etc::sourcelist=/tmp/py-apt/sources.list -o Dir::Etc::sourceparts=- -o Dir::State::lists=/tmp/py-apt/lists update -qq; then
          break
        fi
        if [ \$attempt -eq 4 ]; then
          echo \"apt-get update failed after 4 attempts; retrying without -qq for diagnostics:\" >&2
          apt-get -o Dir::Etc::sourcelist=/tmp/py-apt/sources.list -o Dir::Etc::sourceparts=- -o Dir::State::lists=/tmp/py-apt/lists update
        fi
        sleep 5
      done
      apt-get -o Dir::Etc::sourcelist=/tmp/py-apt/sources.list -o Dir::Etc::sourceparts=- -o Dir::State::lists=/tmp/py-apt/lists install -y -qq --no-install-recommends python3 >/dev/null
      rm -rf /tmp/py-apt
    "

    if [ -n "$ORIG_RESOLV" ]; then
      rm -f /eblocker-root/etc/resolv.conf
      ln -s "$ORIG_RESOLV" /eblocker-root/etc/resolv.conf
    elif [ -f /tmp/orig-resolv.conf ]; then
      mv /tmp/orig-resolv.conf /eblocker-root/etc/resolv.conf
    fi
  fi
'

docker cp "${SCRIPT_DIR}/run-live-tests.py" "${CTR}:/eblocker-root/tmp/run-live-tests.py"
docker exec "$CTR" chmod +x /eblocker-root/tmp/run-live-tests.py

echo "=== [4/4] Running full 25-PR live test suite inside container ==="
set +e
docker exec "$CTR" chroot /eblocker-root python3 /tmp/run-live-tests.py --boot docker --mode full
TEST_RC=$?
set -e

if [[ "$TEST_RC" -ne 0 ]]; then
  echo "=== FAILURE DIAGNOSTICS ===" >&2
  echo "--- docker logs ---" >&2
  docker logs --tail 60 "$CTR" >&2 || true
  echo "--- systemctl --failed ---" >&2
  docker exec "$CTR" chroot /eblocker-root systemctl --failed --no-pager >&2 || true
  echo "--- icapserver / tls-forwarder / squid / redis status ---" >&2
  docker exec "$CTR" chroot /eblocker-root systemctl status icapserver eblocker-tls-forwarder squid redis-server eblocker-coredns --no-pager >&2 || true
  exit "$TEST_RC"
fi

echo "=== Docker live functional tests PASSED for $IMAGE ==="
