#!/usr/bin/env bash
##
## A 30-minute cpp DPDK soak on the reference cluster.
##
##   RATE=600K SIZE=288 SECS=1800 bash soak-cpp-dpdk.sh
##
## One cell, no matrix: the official remote harness with ITERATIONS in seconds.
## The archive is on the data disk at /data/p3a/archive (never /dev/shm); at
## 288 B / 600K / 30 min it writes ~380 GB, which is why the rate is capped by
## the 500 GiB volume. The members' eth1 must be free (the DPDK matrix unbinds
## when it ends); this script binds, runs, samples, and unbinds.
##
## The sampler runs on the leader every 60 s: cluster-node RSS/threads/CPU,
## the archive size, and the data-disk sector count. The harness output and the
## per-cell tarballs land under OUT.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
C6_ENV=${C6_ENV:-$ROOT/c6-dpdk.env}
RATE=${RATE:-600K}
SIZE=${SIZE:-288}
SECS=${SECS:-1800}
WARMUP=${WARMUP:-30}
WARMUP_RATE=${WARMUP_RATE:-25K}
OUT=${OUT:-$ROOT/results/soak/$(date +%Y%m%d-%H%M%S)-${SIZE}b-${RATE}-${SECS}s}
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks

note() { printf '\n===== %s %s\n' "$(date '+%F %T')" "$*"; }
mkdir -p "$OUT"

# shellcheck disable=SC1090
source "$C6_ENV"
LEADER=${SSH_CLUSTER_NODE0:?}
CLIENT=${SSH_CLIENT_NODE:?}
nodes() { local n v; for ((n = 0; n < CLUSTER_SIZE; n++)); do v=SSH_CLUSTER_NODE${n}; echo "${!v}"; done; }

cleanup()
{
  local ip
  for ip in $(nodes) "$CLIENT"
  do
    ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" '
      pkill -TERM -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -TERM -x aeronmd 2>/dev/null; pkill -TERM -f "[i]o.aeron" 2>/dev/null; sleep 2
      pkill -KILL -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -KILL -x aeronmd 2>/dev/null; pkill -KILL -f "[i]o.aeron" 2>/dev/null
      rm -rf /dev/shm/aeron /dev/shm/p3a /data/p3a/cluster /data/p3a/archive
      true' || echo "cleanup ${ip} failed"
  done
}

sampler()
{
  ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${LEADER}" \
    "timeout $((SECS + 600)) bash -s" > "$OUT/sampler-n1.log" 2>&1 <<'SAMPLER'
while :
do
  ts=$(date '+%T')
  pid=$(pgrep -f '[d]eepmsg-cluster-node' | head -1)
  if [ -n "${pid:-}" ] && [ -r "/proc/${pid}/stat" ]
  then
    read -r rss < <(awk '/^VmRSS:/{print $2}' "/proc/${pid}/status")
    thr=$(ls "/proc/${pid}/task" | wc -l)
    cpu=$(awk '{print $14 + $15}' "/proc/${pid}/stat")
  else
    rss=-1; thr=-1; cpu=-1
  fi
  arc=$(du -sb /data/p3a/archive 2>/dev/null | awk '{print $1}')
  disk=$(awk '$3=="nvme1n1"{print $10}' /proc/diskstats 2>/dev/null)
  echo "${ts} rss_kb=${rss:-?} threads=${thr:-?} cpu_ticks=${cpu:-?} archive_bytes=${arc:-?} disk_sectors=${disk:-?}"
  sleep 60
done
SAMPLER
}

note "soak: ${SIZE} B, ${RATE}, ${SECS} s, archive on /data"
bash "$ROOT/dpdk.sh" bind || { echo "bind failed" >&2; exit 1; }
cleanup
sampler &
SAMPLER_PID=$!
sleep 2

BENCH_DOWNLOAD_DIR="$OUT/cell" RUNS=1 ITERATIONS="$SECS" WARMUP_ITERATIONS="$WARMUP" \
  MESSAGE_RATE="$RATE" WARMUP_MESSAGE_RATE="$WARMUP_RATE" MESSAGE_LENGTH="$SIZE" BURST_SIZE=1 \
  DEEPMSG_PIN=1 \
  timeout $((SECS + 600)) "$BENCH" \
    --client-drivers java --server-drivers embedded --server-impl cpp \
    --server-driver-mode embedded --file-sync-level 0 --mtu 1408 \
    > "$OUT/bench.log" 2>&1
rc=$?

kill "$SAMPLER_PID" 2>/dev/null || true
bash "$ROOT/dpdk.sh" unbind || true

# Pull the analysis-ready text out of the per-cell tarballs and leave one
# summary and one tarball beside the batch root. The archive itself (hundreds
# of GB) stays on the member disks; these are the readings.
backup_and_summary()
{
  local tag evidence f n archive_bytes
  tag=$(basename "$OUT")
  evidence="$OUT/evidence"
  mkdir -p "$evidence"
  for f in "$OUT"/cell/aeron-cluster-*.tar.gz
  do
    [ -e "$f" ] || continue
    case "$f" in
      *-client.tar.gz) n=client ;;
      *-node-0.tar.gz) n=node-0 ;;
      *-node-1.tar.gz) n=node-1 ;;
      *-node-2.tar.gz) n=node-2 ;;
      *) continue ;;
    esac
    tar xzOf "$f" --wildcards "*/cluster-${n}-aeron-stat.txt" > "$evidence/${n}-aeron-stat.txt" 2>/dev/null || true
    tar xzOf "$f" --wildcards "*/cluster-${n}-loss-stat.txt" > "$evidence/${n}-loss-stat.txt" 2>/dev/null || true
    tar xzOf "$f" --wildcards "*/benchmarks-*.log" > "$evidence/${n}-bench.log" 2>/dev/null || true
    # The cpp arm's launcher uses the four-verb cell layout: node-<id>/
    # counters.txt, node.log, container.log, cell.properties. The Java arm's
    # layout has the cluster-node-<id>-aeron-stat.txt above. Extract both so a
    # missing file is a missing file, not a silently empty reading.
    if [[ "$n" == node-* ]]
    then
      local idx=${n#node-}
      tar xzOf "$f" --wildcards "*/node-${idx}/counters.txt" > "$evidence/${n}-counters.txt" 2>/dev/null || true
      tar xzOf "$f" --wildcards "*/node-${idx}/node.log" > "$evidence/${n}-node.log" 2>/dev/null || true
      tar xzOf "$f" --wildcards "*/node-${idx}/container.log" > "$evidence/${n}-container.log" 2>/dev/null || true
      tar xzOf "$f" --wildcards "*/node-${idx}/cell.properties" > "$evidence/${n}-cell.properties" 2>/dev/null || true
    fi
  done
  archive_bytes=$(ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${LEADER}" \
    'du -sb /data/p3a/archive 2>/dev/null | awk "{print \$1}"')
  {
    echo "soak ${tag}: ${SIZE} B, ${RATE}, ${SECS} s, archive on /data"
    echo "rc=${rc} samples=${samples:-?} p50=${p50:-?} p99=${p99:-?} max=${mx:-?} warns=${warns}"
    echo "leader_archive_bytes=${archive_bytes:-?}"
    echo "--- leader counters"
    grep -E "Bytes sent|Bytes received|NAKs sent|Retransmits sent|Retransmitted bytes|archive-recorder total write bytes|archive-recorder max write|Receiver max cycle|Cluster container max cycle|Cluster Errors|Cluster election count|Cluster node role|Cluster Container Errors|Cluster commit-pos" \
      "$evidence/node-0-counters.txt" "$evidence/node-0-aeron-stat.txt" 2>/dev/null || true
    echo "--- client counters"
    grep -E "Bytes sent|NAKs received|Retransmits sent|Retransmitted bytes|Sender flow control" \
      "$evidence/client-aeron-stat.txt" 2>/dev/null || true
    echo "--- sampler tail"
    tail -3 "$OUT/sampler-n1.log" 2>/dev/null || true
  } > "$OUT/SUMMARY.txt"
  tar czf "$ROOT/${tag}.tgz" -C "$(dirname "$OUT")" "$(basename "$OUT")"
  mkdir -p /root/soak-backup
  cp -f "$ROOT/${tag}.tgz" /root/soak-backup/
  echo "backup: $ROOT/${tag}.tgz"
  md5sum "$ROOT/${tag}.tgz"
}

samples=$(grep -aE "Total count" "$OUT/bench.log" | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')
p50=$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' "$OUT/bench.log")
p99=$(awk '/^Histogram \[/{n=1} n && / 0\.990625000000 /{print $1; exit}' "$OUT/bench.log")
mx=$(grep -aE "#\[Max" "$OUT/bench.log" | tail -1 | sed -E 's/.*Max *= *([0-9.]+).*/\1/')
warns=$(grep -acE "\*\*\* WARNING|\.FAIL" "$OUT/bench.log")

backup_and_summary

note "soak done rc=${rc} samples=${samples:-?} p50=${p50:-?} p99=${p99:-?} max=${mx:-?} warns=${warns}"
note "output: ${OUT}"
exit "$rc"
