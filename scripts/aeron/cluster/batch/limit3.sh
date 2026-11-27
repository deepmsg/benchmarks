#!/usr/bin/env bash
##
## Higher ceiling probe for the C6 cluster batch (run on ctrl after boot).
##
##   scp -i ... limit3.sh root@<CTRL>:/root/c6-cluster-bench-2026-11-27/
##   bash /root/c6-cluster-bench-2026-11-27/limit3.sh
##
## 1M passed for both arms on 2026-11-27; this walks 1.5M / 2M / 3M with a
## short 10+5 window. Every cell is a single run: a FAIL is a ceiling
## candidate, a PASS only moves the ceiling up. Do not read arm ratios from
## this file -- it is a pass/fail probe.
##
## The client is the same official Java LoadTestRig in every arm. It can be
## the first thing to hit its own ceiling; the log's WARNING and the exact
## sample count are what tell the two apart.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
cd "$ROOT"
# shellcheck disable=SC1090
source "$ROOT/c6.env"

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
    ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" \
      "pkill -TERM -x deepmsg-cluster 2>/dev/null; pkill -TERM -x deepmsg-driver 2>/dev/null; pkill -TERM -x deepmsg-archive 2>/dev/null; pkill -TERM -x aeronmd 2>/dev/null; pkill -TERM -f \"[i]o.aeron\" 2>/dev/null; sleep 1; rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive; true" \
      || echo "cleanup ${ip} failed"
  done
}

run_cell() {
  local name=$1 rate=$2 lang=$3
  cleanup
  mkdir -p "$ROOT/results/limit3/$name"
  echo "===== $name rate=$rate lang=$lang $(date +%H:%M:%S) ====="
  if [[ "$lang" == java ]]; then
    BENCH_DOWNLOAD_DIR="$ROOT/results/limit3/$name" RUNS=1 ITERATIONS=10 WARMUP_ITERATIONS=5 \
      MESSAGE_RATE="$rate" MESSAGE_LENGTH=32 BURST_SIZE=1 \
      timeout 300 "$BENCH" --client-drivers java --server-drivers java \
        --server-impl java --server-driver-mode external \
        --file-sync-level 0 --mtu 1408 > "$ROOT/logs/limit3-$name.log" 2>&1
  else
    BENCH_DOWNLOAD_DIR="$ROOT/results/limit3/$name" RUNS=1 ITERATIONS=10 WARMUP_ITERATIONS=5 \
      MESSAGE_RATE="$rate" MESSAGE_LENGTH=32 BURST_SIZE=1 \
      timeout 300 "$BENCH" --client-drivers java --server-drivers embedded \
        --server-impl cpp --server-driver-mode embedded \
        --file-sync-level 0 --mtu 1408 > "$ROOT/logs/limit3-$name.log" 2>&1
  fi
  local rc=$?
  echo "$name rc=$rc"
  grep -aE "WARNING|\.FAIL" "$ROOT/logs/limit3-$name.log" | head -8
  grep -aE "0\.500000000000|0\.990625000000|1\.000000000000" "$ROOT/logs/limit3-$name.log" | tail -3
  grep -aE "sent|received|Rejected|rejected|not keep|backpressure" "$ROOT/logs/limit3-$name.log" | tail -5
}

echo "===== link speed $(date +%H:%M:%S) ====="
for ip in $(nodes | head -1) "$SSH_CLIENT_NODE"; do
  echo -n "$ip: "
  ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" \
    "ethtool eth1 | grep -E 'Speed|Duplex|Link detected'" 2>&1 | tr '\n' ' '
  echo
done

for rate in 1500K 2M 3M; do
  run_cell "java-$rate" "$rate" java
  run_cell "cpp-$rate" "$rate" cpp
done

cleanup
echo "===== done $(date +%H:%M:%S) ====="
