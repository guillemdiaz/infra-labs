#!/usr/bin/env bash
set -euo pipefail

# Usage:
#   sudo ./run-container.sh [container-name] [command...]
# Example:
#   sudo ./run-container.sh alpine-box /bin/sh

SCRIPT_PATH="$(readlink -f "$0")"

if [[ "${1:-}" != "--child" ]]; then
    # ------
    # Step 1 -> prepare the rootfs files (runs on host only)
    # ------
    if [[ "$EUID" -ne 0 ]]; then
        echo "Error: run with sudo" >&2
        exit 1
    fi

    if ! command -v crane >/dev/null 2>&1; then
        echo "Error: crane is not installed." >&2
        exit 1
    fi

    CONTAINER_NAME="${1:-container-1}"
    if [[ $# -gt 0 ]]; then shift; fi
    if [[ $# -gt 0 ]]; then
        CMD=("$@")
    else
        CMD=("/bin/sh")
    fi

    CONTAINER_DIR="/opt/${CONTAINER_NAME}"
    ROOTFS_DIR="${CONTAINER_DIR}/rootfs"

    # Download and unpack the Alpine rootfs only if not already present
    if [[ ! -d "${ROOTFS_DIR}/bin" ]]; then
        mkdir -p "$ROOTFS_DIR"
        crane export alpine:3 | tar -xC "$ROOTFS_DIR"
    fi

    # Create /etc/hosts, /etc/hostname and /etc/resolv.conf outside rootfs for now
    cat <<EOF > "${CONTAINER_DIR}/hosts"
127.0.0.1       localhost ${CONTAINER_NAME}
::1             localhost ip6-localhost ip6-loopback
EOF

    cat <<EOF > "${CONTAINER_DIR}/hostname"
${CONTAINER_NAME}
EOF

    cp /etc/resolv.conf "${CONTAINER_DIR}/resolv.conf"

    # ------
    # Step 2 -> create all required namespaces and re-run as PID 1
    # ------
    exec unshare --mount --pid --fork --cgroup --uts --net \
        "$SCRIPT_PATH" --child "$CONTAINER_NAME" "${CMD[@]}"
fi

shift # remove "--child"
CONTAINER_NAME="$1"
shift

# ------
# Step 3 -> isolate new mount namespace
# ------
CONTAINER_DIR="/opt/${CONTAINER_NAME}"
ROOTFS_DIR="${CONTAINER_DIR}/rootfs"

# No mount events are propagated back to the host's mount namespace
mount --make-rslave /
# The root filesystem itself is a mount point
mount --rbind "$ROOTFS_DIR" "$ROOTFS_DIR"
# The propagation type of the root filesystem isn't shared
mount --make-private "$ROOTFS_DIR"

# ------
# Step 4 -> mount /proc pseudo filesystem
# ------
mkdir -p "${ROOTFS_DIR}/proc"
mount -t proc proc "${ROOTFS_DIR}/proc"

# ------
# Step 5 -> mount /dev pseudo filesystem as a regular tmpfs
# ------
mkdir -p "${ROOTFS_DIR}/dev"
mount -t tmpfs \
    -o nosuid,strictatime,mode=0755,size=65536k tmpfs \
    "${ROOTFS_DIR}/dev"

# Standard character devices
mknod -m 666 "${ROOTFS_DIR}/dev/null"    c 1 3
mknod -m 666 "${ROOTFS_DIR}/dev/zero"    c 1 5
mknod -m 666 "${ROOTFS_DIR}/dev/full"    c 1 7
mknod -m 666 "${ROOTFS_DIR}/dev/random"  c 1 8
mknod -m 666 "${ROOTFS_DIR}/dev/urandom" c 1 9
mknod -m 666 "${ROOTFS_DIR}/dev/tty"     c 5 0

chown root:root "${ROOTFS_DIR}/dev/"{null,zero,full,random,urandom,tty}

# Typical symlinks
ln -sf /proc/self/fd   "${ROOTFS_DIR}/dev/fd"
ln -sf /proc/self/fd/0 "${ROOTFS_DIR}/dev/stdin"
ln -sf /proc/self/fd/1 "${ROOTFS_DIR}/dev/stdout"
ln -sf /proc/self/fd/2 "${ROOTFS_DIR}/dev/stderr"
ln -sf /proc/kcore     "${ROOTFS_DIR}/dev/core"

# Create subordinate filesystems (/dev/pts, /dev/mqueue, /dev/shm)
mkdir -p "${ROOTFS_DIR}/dev/pts"
mount -t devpts \
    -o newinstance,ptmxmode=0666,mode=0620 devpts \
    "${ROOTFS_DIR}/dev/pts"
ln -sf /dev/pts/ptmx "${ROOTFS_DIR}/dev/ptmx"

mkdir -p "${ROOTFS_DIR}/dev/mqueue"
mount -t mqueue \
    -o nosuid,nodev,noexec mqueue \
    "${ROOTFS_DIR}/dev/mqueue"

mkdir -p "${ROOTFS_DIR}/dev/shm"
mount -t tmpfs \
    -o nosuid,nodev,noexec,mode=1777,size=67108864 tmpfs \
    "${ROOTFS_DIR}/dev/shm"

# ------
# Step 6 -> mount read-only /sys and cgroup2 pseudo filesystems
# ------
mkdir -p "${ROOTFS_DIR}/sys"
mount -t sysfs \
    -o ro,nosuid,nodev,noexec sysfs \
    "${ROOTFS_DIR}/sys"

mkdir -p "${ROOTFS_DIR}/sys/fs/cgroup"
mount -t cgroup2 \
    -o ro,nosuid,nodev,noexec cgroup2 \
    "${ROOTFS_DIR}/sys/fs/cgroup"

# ------
# Step 7 -> bind hostname, hosts, and resolv.conf files
# ------
for p in hostname hosts resolv.conf; do
    touch "${ROOTFS_DIR}/etc/${p}"
    mount --bind "${CONTAINER_DIR}/${p}" "${ROOTFS_DIR}/etc/${p}"
done

# ------
# Step 8 -> pivot into the new rootfs
# ------
cd "$ROOTFS_DIR"
mkdir -p .oldroot
pivot_root . .oldroot

# ------
# Step 9 & 10 -> cleanup, harden, and exec target application as PID 1
# ------
exec /bin/sh -c '
    set -eu
    cd /
    mount --make-rslave /
    umount -l /.oldroot
    rmdir /.oldroot
    hostname "$(cat /etc/hostname)"

    # Make sensitive /proc paths read-only
    for d in bus fs irq sys sysrq-trigger; do
        if [ -e "/proc/$d" ]; then
            mount --bind "/proc/$d" "/proc/$d"
            mount -o remount,bind,ro "/proc/$d"
        fi
    done

    # Mask sensitive paths in /proc and /sys
    for p in \
        /proc/asound \
        /proc/interrupts \
        /proc/kcore \
        /proc/keys \
        /proc/latency_stats \
        /proc/timer_list \
        /proc/timer_stats \
        /proc/sched_debug \
        /proc/acpi \
        /proc/scsi \
        /sys/firmware
    do
        if [ -d "$p" ]; then
            mount -t tmpfs -o ro tmpfs "$p"
        elif [ -f "$p" ]; then
            mount --bind /dev/null "$p"
        fi
    done

    exec "$@"
' _ "$@"
