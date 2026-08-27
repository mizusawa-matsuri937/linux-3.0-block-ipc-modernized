#!/bin/sh

export PATH=/bin
BB=/bin/busybox

fail()
{
	echo "RTR_FAIL=$1"
	echo "RTR_GUEST_EXIT_CODE=1"
	$BB sync
	$BB poweroff -f
	while :; do $BB sleep 60; done
}

finish_ok()
{
	echo "RTR_PASS=real_trace_replay"
	echo "RTR_GUEST_EXIT_CODE=0"
	$BB sync
	$BB poweroff -f
	while :; do $BB sleep 60; done
}

wait_batch()
{
	failed=0
	for pid in $pids; do
		if wait "$pid"; then :; else failed=1; fi
	done
	[ "$failed" -eq 0 ] || return 1
	pids=""
	batch_count=0
}

$BB mount -t proc proc /proc || fail mount_proc
$BB mount -t sysfs sysfs /sys || fail mount_sysfs
$BB mount -t devtmpfs devtmpfs /dev || $BB mdev -s
$BB mkdir -p /tmp /sys/kernel/debug

echo "RTR_BEGIN=1"
echo "RTR_KERNEL_RELEASE=$($BB uname -r)"
echo "RTR_ARCH=$($BB uname -m)"
echo "RTR_CMDLINE=$($BB cat /proc/cmdline)"

i=0
while [ ! -b /dev/sda ] || [ ! -r /sys/block/sda/queue/scheduler ]; do
	i=$((i + 1))
	[ "$i" -le 30 ] || fail sda_not_ready
	$BB sleep 1
done

echo "RTR_BLOCK_SECTORS=$($BB cat /sys/block/sda/size)"
echo "RTR_SCHEDULERS_BEFORE=$($BB cat /sys/block/sda/queue/scheduler)"
$BB printf 'look\n' > /sys/block/sda/queue/scheduler || fail select_look
active="$($BB cat /sys/block/sda/queue/scheduler)"
echo "RTR_SCHEDULERS_AFTER=$active"
case "$active" in *'[look]'*) : ;; *) fail look_not_active ;; esac
echo "RTR_LOOK_MAX_WAIT_MS=$($BB cat /sys/block/sda/queue/iosched/max_wait_ms)"
echo "RTR_LOOK_FRONT_MERGES=$($BB cat /sys/block/sda/queue/iosched/front_merges)"

expected_sha=ef95d0d34666e45798caf67af1ed77d7292af1a0d26e3e1bcc8ab33b6ba6f98e
actual_sha="$($BB sha256sum /trace_slice.tsv | $BB awk '{print $1}')"
echo "RTR_TRACE_SLICE_SHA256=$actual_sha"
[ "$actual_sha" = "$expected_sha" ] || fail trace_hash_mismatch

$BB mount -t debugfs debugfs /sys/kernel/debug || fail mount_debugfs
T=/sys/kernel/debug/tracing
[ -e "$T/events/block/block_rq_insert/enable" ] || fail insert_event_missing
[ -e "$T/events/block/block_rq_issue/enable" ] || fail issue_event_missing
$BB printf '0\n' > "$T/tracing_on" || fail trace_stop_before
$BB printf '\n' > "$T/trace" || fail trace_clear
$BB printf '1\n' > "$T/events/block/block_rq_insert/enable" || fail enable_insert
$BB printf '1\n' > "$T/events/block/block_rq_issue/enable" || fail enable_issue
$BB printf '1\n' > "$T/tracing_on" || fail trace_start

echo "RTR_REPLAY_BEGIN=1"
start="$($BB cut -d' ' -f1 /proc/uptime)"
pids=""
batch_count=0
submitted=0
batch_barriers=0
while read ordinal delay_us offset_bytes size_bytes lba trace_ts; do
	[ -n "$ordinal" ] || continue
	[ "$delay_us" -eq 0 ] || $BB usleep "$delay_us" || fail usleep_failed
	$BB dd if=/dev/sda of=/dev/null bs="$size_bytes" skip="$offset_bytes" count=1 iflag=direct,skip_bytes 2>"/tmp/dd-$ordinal.log" &
	pids="$pids $!"
	batch_count=$((batch_count + 1))
	submitted=$((submitted + 1))
	if [ "$batch_count" -eq 16 ]; then
		wait_batch || fail dd_batch_failed
		batch_barriers=$((batch_barriers + 1))
	fi
done < /trace_slice.tsv
[ "$batch_count" -eq 0 ] || wait_batch || fail dd_final_batch_failed
end="$($BB cut -d' ' -f1 /proc/uptime)"
$BB printf '0\n' > "$T/tracing_on" || fail trace_stop_after

bad_logs=0
for log in /tmp/dd-*.log; do
	$BB grep -Fq '1+0 records in' "$log" || bad_logs=$((bad_logs + 1))
	$BB grep -Fq '1+0 records out' "$log" || bad_logs=$((bad_logs + 1))
done
insert_count="$($BB grep -c 'block_rq_insert' "$T/trace")"
issue_count="$($BB grep -c 'block_rq_issue' "$T/trace")"
echo "RTR_REPLAY_END=1"
echo "RTR_SOURCE=UMass_WebSearch1_ASU0_first256"
echo "RTR_SOURCE_TRACE_ROWS=1055448"
echo "RTR_REQUESTS_SUBMITTED=$submitted"
echo "RTR_BATCH_SIZE=16"
echo "RTR_BATCH_BARRIERS=$batch_barriers"
echo "RTR_BAD_DD_RECORD_LOGS=$bad_logs"
echo "RTR_GUEST_UPTIME_START=$start"
echo "RTR_GUEST_UPTIME_END=$end"
echo "RTR_BLOCK_RQ_INSERT_COUNT=$insert_count"
echo "RTR_BLOCK_RQ_ISSUE_COUNT=$issue_count"
echo "RTR_BLOCK_TRACE_BEGIN=1"
$BB cat "$T/trace"
echo "RTR_BLOCK_TRACE_END=1"

[ "$submitted" -eq 256 ] || fail wrong_submit_count
[ "$bad_logs" -eq 0 ] || fail dd_records_invalid
[ "$insert_count" -gt 0 ] || fail no_insert_events
[ "$issue_count" -gt 0 ] || fail no_issue_events
finish_ok
