#!/usr/bin/env bash
# build-artifacts.sh - Build eBlocker .deb packages (Maven) and eblocker-tls-forwarder Go binaries (amd64 + arm64).
# Usage: ./scripts/build-images/build-artifacts.sh [output_dir]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR_RAW="${1:-$REPO_ROOT/dist/artifacts}"
mkdir -p "$OUT_DIR_RAW/debs" "$OUT_DIR_RAW/bin/amd64" "$OUT_DIR_RAW/bin/arm64"
OUT_DIR="$(cd "$OUT_DIR_RAW" && pwd)"
SKIP_TESTS="${SKIP_TESTS:-true}"

echo "==> [1/3] Building Maven .deb packages in $REPO_ROOT"
cd "$REPO_ROOT"
mvn -B clean package -DskipTests="$SKIP_TESTS" --file pom.xml

echo "==> [2/3] Collecting modified .deb packages"
REQUIRED_MODULES=(
  "eblocker-icapserver"
  "eblocker-certificate-validator"
  "eblocker-ui"
)

for mod in "${REQUIRED_MODULES[@]}"; do
  shopt -s nullglob
  debs=("$REPO_ROOT/$mod/target/"*.deb)
  shopt -u nullglob
  if [ "${#debs[@]}" -eq 0 ]; then
    echo "ERROR: No .deb produced for module $mod" >&2
    exit 1
  fi
  for deb in "${debs[@]}"; do
    echo "  + $(basename "$deb")"
    cp -f "$deb" "$OUT_DIR/debs/"
  done
done

echo "==> [3/3] Cross-compiling eblocker-tls-forwarder for linux/amd64 and linux/arm64"
cd "$REPO_ROOT/eblocker-tls-forwarder"
if [ "$SKIP_TESTS" != "true" ]; then
  go test -v ./...
fi

CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o "$OUT_DIR/bin/amd64/eblocker-tls-forwarder" .
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$OUT_DIR/bin/arm64/eblocker-tls-forwarder" .
chmod 0755 "$OUT_DIR/bin/amd64/eblocker-tls-forwarder" "$OUT_DIR/bin/arm64/eblocker-tls-forwarder"

echo "==> Generating artifact SHA256SUMS"
(
  cd "$OUT_DIR"
  find debs bin -type f | LC_ALL=C sort | xargs sha256sum > SHA256SUMS.txt
)

echo "==> Artifacts ready in $OUT_DIR:"
cat "$OUT_DIR/SHA256SUMS.txt"
