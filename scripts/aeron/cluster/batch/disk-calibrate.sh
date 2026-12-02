#!/usr/bin/env bash
##
## Calibrate the benchmark data disk before a 60 s batch.
##
##   TARGET_MBPS=704 SECONDS_=60 bash disk-calibrate.sh /data
##
## Node-local: run it on each member through ssh (the batch driver does).
## It refuses to run on the root filesystem, writes only under
## <mount>/p3a/calibration/, removes its own file, and exits non-zero when the
## sustained write is below TARGET_MBPS.
##
## The sustained number is what matters for 60 s cells: the archive writes at
## ~352 B/msg for 288 B (704 MB/s at 2.0M msg/s), and the page cache only
## postpones writeback by the dirty limit (~12 GiB), it does not lower the rate.

set -uo pipefail

MNT=${1:-/data}
TARGET_MBPS=${TARGET_MBPS:-704}
SECONDS_=${SECONDS_:-60}
DIR="${MNT}/p3a/calibration"
FILE="${DIR}/cal.bin"

say() { printf '%s\n' "$*"; }
fail() { say "FAIL: $*" >&2; exit 1; }

say "host=$(hostname) date=$(date '+%F %T')"
say "mount: $(findmnt -n -o SOURCE,FSTYPE,SIZE,OPTIONS --target "$MNT" 2>/dev/null)"
say "df:    $(df -h "$MNT" 2>/dev/null | tail -1)"
src=$(findmnt -n -o SOURCE --target "$MNT" 2>/dev/null)
dev=$(lsblk -no PKNAME "$src" 2>/dev/null | head -1)
dev=${dev:-$(basename "$src" 2>/dev/null)}
dev=${dev%%\[*}
say "device: ${dev:-?}"
[[ -n "${dev}" ]] || fail "cannot resolve the device behind $MNT"
say "rotational: $(cat "/sys/block/${dev}/queue/rotational" 2>/dev/null || echo '?')"
say "scheduler:  $(cat "/sys/block/${dev}/queue/scheduler" 2>/dev/null || echo '?')"
say "read_ahead: $(cat "/sys/block/${dev}/queue/read_ahead_kb" 2>/dev/null || echo '?')"
say "lsblk:"
lsblk -o NAME,SIZE,TYPE,MOUNTPOINT,MODEL 2>/dev/null | sed 's/^/  /'

root_src=$(findmnt -n -o SOURCE --target / 2>/dev/null)
[[ "${src}" != "${root_src}" ]] || fail "$MNT is the root filesystem; the data disk is not mounted"

# The batch requires XFS on the data volume (the archive's large sequential
# writes; same recommendation as the reference's deployment notes).
fstype=$(findmnt -n -o FSTYPE --target "$MNT" 2>/dev/null)
say "fstype: ${fstype:-?}"
[[ "${fstype}" == "xfs" ]] || \
  fail "$MNT is not XFS (fstype=${fstype:-?}); create it with mkfs.xfs and mount it at $MNT"
if command -v xfs_info >/dev/null 2>&1
then
  xfs_info "$MNT" 2>/dev/null | sed 's/^/  /'
fi

mkdir -p "$DIR" || fail "cannot create $DIR"
trap 'rm -f "$FILE"' EXIT

say ""
say "--- short write: 8 GiB, O_DIRECT"
t0=$(date +%s.%N)
if ! dd if=/dev/zero of="$FILE" bs=1M count=8192 oflag=direct status=none 2>/dev/null
then
  fail "8 GiB direct write failed"
fi
t1=$(date +%s.%N)
awk -v a="$t0" -v b="$t1" 'BEGIN { printf "  8 GiB in %.1f s = %.0f MB/s\n", b-a, 8192/(b-a) }'

say ""
say "--- sustained write: ${SECONDS_} s at target ${TARGET_MBPS} MB/s"
if command -v fio >/dev/null 2>&1
then
  fio_out=$(fio --name=cal --filename="$FILE" --rw=write --bs=1M --size=64G \
    --time_based --runtime="${SECONDS_}" --direct=1 --ioengine=libaio --iodepth=16 \
    --output-format=normal 2>/dev/null)
  printf '%s\n' "$fio_out" | grep -E 'WRITE: bw=' | sed 's/^/  /'
  mbs=$(printf '%s\n' "$fio_out" | awk '
    /WRITE: bw=/ {
      for (i = 1; i <= NF; i++)
      {
        if ($i ~ /^bw=/)
        {
          v = $i; sub(/^bw=/, "", v)
          unit = v; gsub(/[0-9.]+/, "", unit)
          num = v; gsub(/[^0-9.]+/, "", num)
          if (unit ~ /^GiB/) num *= 1024
          else if (unit ~ /^KiB/) num /= 1024
          printf "%.0f", num
          exit
        }
      }
    }')
  [ -n "${mbs:-}" ] || fail "fio produced no write bandwidth"
  say "  fio sustained = ${mbs} MB/s"
else
  count=$(( TARGET_MBPS * SECONDS_ ))
  t0=$(date +%s.%N)
  if ! dd if=/dev/zero of="$FILE" bs=1M count="$count" oflag=direct status=none 2>/dev/null
  then
    fail "sustained direct write failed"
  fi
  t1=$(date +%s.%N)
  mbs=$(awk -v c="$count" -v a="$t0" -v b="$t1" 'BEGIN { printf "%.0f", c/(b-a) }')
  say "  dd: ${count} MiB in $(awk -v a="$t0" -v b="$t1" 'BEGIN {printf "%.1f", b-a}') s = ${mbs} MB/s"
fi

say ""
say "sustained = ${mbs} MB/s; target = ${TARGET_MBPS} MB/s"
if (( mbs < TARGET_MBPS ))
then
  fail "sustained write below target (${mbs} < ${TARGET_MBPS} MB/s)"
fi
say "OK"
