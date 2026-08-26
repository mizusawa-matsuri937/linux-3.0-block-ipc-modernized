#!/usr/bin/env bash
set -euxo pipefail

required_tools=(gcc ld make perl awk sed grep gzip)
for tool in "${required_tools[@]}"; do
	command -v "$tool" >/dev/null
done

echo '=== QEMU proof toolchain ==='
gcc --version
ld --version | head -n 1
make --version | head -n 1

gcc_version="$(gcc -dumpversion)"
case "$gcc_version" in
	4.8*) ;;
	*)
		echo "error: expected GCC 4.8.x, got $gcc_version" >&2
		exit 2
		;;
esac

cd /work/linux-3.0
make ARCH=x86_64 mrproper
make ARCH=x86_64 defconfig
./scripts/config --enable IOSCHED_LOOK
./scripts/config --disable DEFAULT_LOOK
./scripts/config --enable DEFAULT_CFQ
./scripts/config --enable BLK_DEV_INITRD
./scripts/config --set-str INITRAMFS_SOURCE /work/initramfs.cpio.gz
./scripts/config --enable DEVTMPFS
./scripts/config --enable DEVTMPFS_MOUNT
./scripts/config --enable PROC_FS
./scripts/config --enable SYSFS
./scripts/config --enable TMPFS
./scripts/config --enable PCI
./scripts/config --enable SCSI
./scripts/config --enable BLK_DEV_SD
./scripts/config --enable ATA
./scripts/config --enable ATA_SFF
./scripts/config --enable ATA_BMDMA
./scripts/config --enable ATA_PIIX
make ARCH=x86_64 oldconfig </dev/null

grep -q '^CONFIG_X86_64=y$' .config
grep -q '^CONFIG_IOSCHED_LOOK=y$' .config
grep -q '^CONFIG_DEFAULT_CFQ=y$' .config
grep -q '^CONFIG_ATA_PIIX=y$' .config
grep -q '^CONFIG_BLK_DEV_SD=y$' .config
grep -q '^CONFIG_INITRAMFS_SOURCE="/work/initramfs.cpio.gz"$' .config

make ARCH=x86_64 -j2 V=1 vmlinux bzImage 2>&1 | tee /work/qemu-evidence/kernel-build.log

test -s vmlinux
test -s arch/x86/boot/bzImage
cp vmlinux /work/qemu-evidence/vmlinux
cp arch/x86/boot/bzImage /work/qemu-evidence/bzImage
cp .config /work/qemu-evidence/kernel-config

