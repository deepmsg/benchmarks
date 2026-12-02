#!/usr/bin/env bash
set -uo pipefail
ROOT=/root/c6-cluster-bench-2026-11-27
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
cd "$ROOT"
source "$ROOT/c6-rust.env"

# The hosts come from the batch environment (SSH_CLUSTER_NODE0..N and
# SSH_CLIENT_NODE), never from this file: the environment is the one place that
# carries addresses, and it stays out of git (environments/*.env).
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
      pkill -TERM -x aeronmd 2>/dev/null; pkill -TERM -f "[i]o.aeron" 2>/dev/null
      sleep 2
      pkill -KILL -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -KILL -x aeronmd 2>/dev/null; pkill -KILL -f "[i]o.aeron" 2>/dev/null
      rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive; true' || true
  done
}
cell() {
  local name=$1 warm=$2 iters=$3
  cleanup
  mkdir -p "$ROOT/results/diag/$name"
  echo "===== $name warmup=$warm iters=$iters $(date +%H:%M:%S)"
  BENCH_DOWNLOAD_DIR="$ROOT/results/diag/$name" RUNS=1 ITERATIONS="$iters" WARMUP_ITERATIONS=5 \
    MESSAGE_RATE=1000K WARMUP_MESSAGE_RATE="$warm" MESSAGE_LENGTH=32 BURST_SIZE=1 \
    timeout 600 "$BENCH" --client-drivers java --server-drivers java --server-impl java \
      --server-driver-mode external --file-sync-level 0 --mtu 1408 \
      > "$ROOT/logs/diag-$name.log" 2>&1
  local rc=$? log=$ROOT/logs/diag-$name.log
  printf '  rc=%s samples=%s p50=%s p99=%s warns=%s\n' "$rc" \
    "$(grep -aE 'Total count' $log | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' $log)" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.990625000000 /{print $1; exit}' $log)" \
    "$(grep -acE '\*\*\* WARNING|\.FAIL' $log)"
}
cell warm25k-it10 25K 10
cell warm1m-it10  1M  10
cell warm25k-it20 25K 20
cleanup
echo "===== done $(date +%H:%M:%S)"
