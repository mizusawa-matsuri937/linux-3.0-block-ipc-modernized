#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
	echo "usage: $0 OUTPUT.cpio.gz" >&2
	exit 2
fi

output="$1"
busybox_bin="$(command -v busybox)"
rootfs="$(mktemp -d)"
trap 'rm -rf "$rootfs"' EXIT

mkdir -p "$rootfs"/bin "$rootfs"/dev "$rootfs"/proc "$rootfs"/sys "$rootfs"/tmp
sudo mknod -m 0600 "$rootfs/dev/console" c 5 1
sudo mknod -m 0666 "$rootfs/dev/null" c 1 3
test -c "$rootfs/dev/console"
test -c "$rootfs/dev/null"
cp "$busybox_bin" "$rootfs/bin/busybox"
while IFS= read -r applet; do
	[ "$applet" = busybox ] || ln -s busybox "$rootfs/bin/$applet"
done < <("$busybox_bin" --list)

cat >"$rootfs/init" <<'GUEST_INIT'
#!/bin/sh

fail()
{
	echo "LOOK_QEMU_FAIL: $1"
	echo "EVIDENCE_ERROR: $1"
	/bin/busybox sync
	/bin/busybox poweroff -f
	while :; do /bin/busybox sleep 60; done
}

export PATH=/bin
/bin/busybox mount -t proc proc /proc || fail "mount proc"
/bin/busybox mount -t sysfs sysfs /sys || fail "mount sysfs"
/bin/busybox mount -t devtmpfs devtmpfs /dev || /bin/busybox mdev -s

echo "=== LOOK QEMU RUNTIME EVIDENCE BEGIN ==="
echo "KERNEL_UNAME=$(/bin/busybox uname -a)"
echo "KERNEL_VERSION=$(cat /proc/version)"

i=0
while [ ! -b /dev/sda ] || [ ! -r /sys/block/sda/queue/scheduler ]; do
	i=$((i + 1))
	[ "$i" -le 30 ] || fail "PIIX IDE disk /dev/sda did not appear"
	sleep 1
done

echo "BLOCK_DEVICE=/dev/sda"
echo "BLOCK_MODEL=$(cat /sys/block/sda/device/model)"
echo "BLOCK_DEVICE_PATH=$(readlink /sys/block/sda/device)"
initial_scheduler="$(cat /sys/block/sda/queue/scheduler)"
echo "SCHEDULER_INITIAL=$initial_scheduler"
case "$initial_scheduler" in
	*"[cfq]"*) ;;
	*) fail "CFQ is not the initial scheduler" ;;
esac

echo look > /sys/block/sda/queue/scheduler || fail "cannot switch to LOOK"
active_scheduler="$(cat /sys/block/sda/queue/scheduler)"
echo "SCHEDULER_AFTER_SWITCH=$active_scheduler"
case "$active_scheduler" in
	*"[look]"*) ;;
	*) fail "LOOK is not active" ;;
esac

max_wait_ms="$(cat /sys/block/sda/queue/iosched/max_wait_ms)"
front_merges="$(cat /sys/block/sda/queue/iosched/front_merges)"
echo "LOOK_MAX_WAIT_MS=$max_wait_ms"
echo "LOOK_FRONT_MERGES=$front_merges"
[ "$max_wait_ms" = 1000 ] || fail "unexpected max_wait_ms"
[ "$front_merges" = 1 ] || fail "unexpected front_merges"

/bin/busybox dd if=/dev/urandom of=/tmp/look-write.bin bs=1048576 count=1 || fail "create 1 MiB payload"
write_sha="$(/bin/busybox sha256sum /tmp/look-write.bin | /bin/busybox awk '{print $1}')"
/bin/busybox dd if=/tmp/look-write.bin of=/dev/sda bs=1048576 count=1 conv=fsync || fail "write 1 MiB to /dev/sda"
/bin/busybox dd if=/dev/sda of=/tmp/look-read.bin bs=1048576 count=1 || fail "read 1 MiB from /dev/sda"
/bin/busybox cmp /tmp/look-write.bin /tmp/look-read.bin || fail "1 MiB read-back mismatch"
read_sha="$(/bin/busybox sha256sum /tmp/look-read.bin | /bin/busybox awk '{print $1}')"
echo "WRITE_BYTES=1048576"
echo "READ_BYTES=1048576"
echo "WRITE_SHA256=$write_sha"
echo "READ_SHA256=$read_sha"
[ "$write_sha" = "$read_sha" ] || fail "SHA-256 read-back mismatch"

echo "LOOK_QEMU_PASS"
echo "=== LOOK QEMU RUNTIME EVIDENCE END ==="
/bin/busybox sync
/bin/busybox poweroff -f
while :; do /bin/busybox sleep 60; done
GUEST_INIT

chmod 0755 "$rootfs/init" "$rootfs/bin/busybox"
(cd "$rootfs" && find . -print0 | sort -z | cpio --null --create --format=newc --owner=0:0 2>/dev/null) | gzip -9 >"$output"

echo "=== static BusyBox initramfs ==="
busybox | head -n 2
file "$rootfs/bin/busybox"
stat "$rootfs/dev/console" "$rootfs/dev/null"
if ldd "$rootfs/bin/busybox" 2>&1 | grep -qv 'not a dynamic executable'; then
	echo "error: BusyBox must be statically linked" >&2
	exit 1
fi
sha256sum "$output"
