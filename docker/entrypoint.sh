#!/bin/sh
set -eu

ROOTFS_ARCHIVE="/import/eblocker-rootfs.tar.zst"
ROOT="/eblocker-root"
MARKER="$ROOT/.initialized"

echo "[*] eBlockerOS 4 Enhanced Docker wrapper starting..."

# Ensure IPv6 is enabled on the container interfaces (best-effort)
sysctl -w net.ipv6.conf.all.disable_ipv6=0 2>/dev/null || true
sysctl -w net.ipv6.conf.default.disable_ipv6=0 2>/dev/null || true
sysctl -w net.ipv6.conf.eth0.disable_ipv6=0 2>/dev/null || true

mkdir -p "$ROOT"

if [ ! -f "$MARKER" ]; then
    if [ ! -f "$ROOTFS_ARCHIVE" ]; then
        echo "[!] Missing rootfs archive: $ROOTFS_ARCHIVE" >&2
        ls -la /import || true
        sleep 10
        exit 1
    fi

    echo "[*] First start: extracting eBlockerOS root filesystem into $ROOT ..."
    tar -I unzstd -xpf "$ROOTFS_ARCHIVE" -C "$ROOT"

    if [ ! -d "$ROOT/etc" ] || [ ! -x "$ROOT/lib/systemd/systemd" ]; then
        echo "[!] Extracted rootfs appears invalid (missing /etc or /lib/systemd/systemd)." >&2
        ls -la "$ROOT" || true
        sleep 10
        exit 1
    fi

    # Comment out physical disk mounts in /etc/fstab so systemd does not wait on block devices
    if [ -f "$ROOT/etc/fstab" ]; then
        echo "[*] Commenting out entries in /etc/fstab for container environment..."
        sed -i 's/^[[:space:]]*[^#]/# &/' "$ROOT/etc/fstab"
    fi

    # Disable PrivateUsers=yes on redis-server (incompatible with chroot/container user namespaces)
    echo "[*] Applying systemd override for redis-server..."
    mkdir -p "$ROOT/etc/systemd/system/redis-server.service.d"
    cat > "$ROOT/etc/systemd/system/redis-server.service.d/override.conf" << 'EOF'
[Service]
PrivateUsers=no
EOF

    touch "$MARKER"
    echo "[*] Initial rootfs setup complete."
else
    echo "[*] Existing persistent volume detected at $ROOT."
fi

# Ensure virtual filesystem mountpoints exist
mkdir -p "$ROOT/proc" "$ROOT/sys" "$ROOT/dev" "$ROOT/dev/pts" "$ROOT/run" "$ROOT/tmp"
chmod 1777 "$ROOT/tmp" || true

echo "[*] Bind-mounting /proc, /sys, /dev, /dev/pts into $ROOT ..."
for d in proc sys dev; do
    if [ -d "/$d" ] && ! mountpoint -q "$ROOT/$d" 2>/dev/null; then
        mount --bind "/$d" "$ROOT/$d" 2>/dev/null || true
    fi
done
if [ -d "/dev/pts" ] && ! mountpoint -q "$ROOT/dev/pts" 2>/dev/null; then
    mount --bind "/dev/pts" "$ROOT/dev/pts" 2>/dev/null || true
fi

if [ -x "$ROOT/lib/systemd/systemd" ]; then
    echo "[*] Starting /lib/systemd/systemd inside $ROOT ..."
    exec chroot "$ROOT" /lib/systemd/systemd
else
    echo "[!] /lib/systemd/systemd not found or not executable." >&2
    sleep 10
    exit 1
fi
