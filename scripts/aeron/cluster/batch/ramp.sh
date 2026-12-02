#!/usr/bin/env bash
set -uo pipefail
ROOT=/root/c6-cluster-bench-2026-11-27
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
cd "$ROOT"; source "${C6_ENV:-$ROOT/c6.env}"
nodes()
{
  local n v
  for ((n = 0; n < CLUSTER_SIZE; n++))
  do
    v=SSH_CLUSTER_NODE${n}
    echo "${!v}"
  done
}
cleanup() {
  local ip
  for ip in $(nodes) "$SSH_CLIENT_NODE"; do
    ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" '
      pkill -TERM -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -TERM -x aeronmd 2>/dev/null; pkill -TERM -f "[i]o.aeron" 2>/dev/null; sleep 2
      pkill -KILL -x aeronmd 2>/dev/null; pkill -KILL -f "[i]o.aeron" 2>/dev/null
      rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive; true' || true
  done
}
for rate in 25K 501K 701K 851K 1000K; do
  cleanup
  n="ramp-$rate"; mkdir -p "$ROOT/results/ramp/$n"
  echo "===== $n $(date +%H:%M:%S)"
  BENCH_DOWNLOAD_DIR="$ROOT/results/ramp/$n" RUNS=1 ITERATIONS=10 WARMUP_ITERATIONS=5 \
    MESSAGE_RATE="$rate" WARMUP_MESSAGE_RATE=25K MESSAGE_LENGTH=32 BURST_SIZE=1 \
    timeout 420 "$BENCH" --client-drivers java --server-drivers java --server-impl java \
      --server-driver-mode external --file-sync-level 0 --mtu 1408 > "$ROOT/logs/$n.log" 2>&1
  rc=$?; log=$ROOT/logs/$n.log
  printf '  rc=%s samples=%s p50=%s p99=%s warns=%s\n' "$rc" \
    "$(grep -aE 'Total count' $log | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' $log)" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.990625000000 /{print $1; exit}' $log)" \
    "$(grep -acE '\*\*\* WARNING|\.FAIL' $log)"
done
cleanup; echo "===== done $(date +%H:%M:%S)"
