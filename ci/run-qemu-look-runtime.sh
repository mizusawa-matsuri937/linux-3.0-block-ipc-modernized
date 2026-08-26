#!/usr/bin/env bash
set -euo pipefail

evidence_dir="${1:-qemu-evidence}"
kernel="$evidence_dir/bzImage"
disk="$evidence_dir/piix-ide-disk.raw"
raw_serial_log="$evidence_dir/qemu-serial.raw.log"
serial_log="$evidence_dir/qemu-serial.log"
command_log="$evidence_dir/qemu-command.txt"

test -s "$kernel"
truncate -s 32M "$disk"

qemu-system-x86_64 --version | tee "$evidence_dir/qemu-version.txt"
printf '%s\n' \
	'qemu-system-x86_64 -machine pc,accel=tcg -cpu qemu64 -m 512M -nographic -monitor none -serial stdio -no-reboot -kernel qemu-evidence/bzImage -append "console=ttyS0 rdinit=/init panic=-1" -drive file=qemu-evidence/piix-ide-disk.raw,format=raw,if=ide,index=0,media=disk' \
	>"$command_log"
cat "$command_log"

set +e
timeout 180 qemu-system-x86_64 \
	-machine pc,accel=tcg \
	-cpu qemu64 \
	-m 512M \
	-nographic \
	-monitor none \
	-serial stdio \
	-no-reboot \
	-kernel "$kernel" \
	-append 'console=ttyS0 rdinit=/init panic=-1' \
	-drive "file=$disk,format=raw,if=ide,index=0,media=disk" \
	2>&1 | tee "$raw_serial_log"
qemu_status="${PIPESTATUS[0]}"
set -e

printf 'QEMU_EXIT_STATUS=%s\n' "$qemu_status" | tee "$evidence_dir/qemu-exit-status.txt"
test "$qemu_status" -ne 124
test "$qemu_status" -eq 0
tr -d '\r' <"$raw_serial_log" >"$serial_log"
grep -Fq 'Linux version 3.0.0' "$serial_log"
grep -Eiq 'ata_piix|PIIX' "$serial_log"
grep -Fq 'BLOCK_DEVICE=/dev/sda' "$serial_log"
grep -Fq 'SCHEDULER_INITIAL=' "$serial_log"
grep -E '^SCHEDULER_INITIAL=.*\[cfq\]' "$serial_log"
grep -E '^SCHEDULER_AFTER_SWITCH=.*\[look\]' "$serial_log"
grep -Fxq 'LOOK_MAX_WAIT_MS=1000' "$serial_log"
grep -Fxq 'LOOK_FRONT_MERGES=1' "$serial_log"
grep -Fxq 'WRITE_BYTES=1048576' "$serial_log"
grep -Fxq 'READ_BYTES=1048576' "$serial_log"
grep -Fxq 'LOOK_QEMU_PASS' "$serial_log"
! grep -Fq 'LOOK_QEMU_FAIL' "$serial_log"
! grep -Eiq 'Kernel panic|Oops:' "$serial_log"
! grep -Fq 'EVIDENCE_ERROR:' "$serial_log"

write_sha="$(sed -n 's/^WRITE_SHA256=//p' "$serial_log" | tail -n 1)"
read_sha="$(sed -n 's/^READ_SHA256=//p' "$serial_log" | tail -n 1)"
test -n "$write_sha"
test "$write_sha" = "$read_sha"

echo 'HOST_VALIDATION=all required QEMU assertions passed'
