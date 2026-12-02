#!/usr/bin/env bash
##
## One 1M cell, four ways — the 2026-11-27 "10 s passes, 30 s collapses" hunt.
##
##   bash verify30.sh
##
## Runs, in order, each ~30 s of measurement:
##
##   A  baseline       1M x 30 s, 32 B, everything as the batch runs it
##   B  no fstrim      same, DEEPMSG_FSTRIM=0 (per-cell TRIM off)
##   C  archive in RAM same, archive_dir on /dev/shm (storage out of the path)
##   D  4 B payload    same, 4 B (the 2026-11-25 load, for the like-for-like)
##
## While A runs, the leader and the client each run `probe.sh` for the length
## of the cell: per-second steal, busy, MHz, eth1 PPS, Dirty/Writeback, and the
## CM and service processes' CPU. The C++ 30 s cells of 2026-11-27 were
## "uniformly 26% slower with no thread ever stalled", which no max-cycle
## counter can show; these are the channels that can.
##
## Step 0 first: the mount and sync-level checks that cost nothing.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
cd "$ROOT" || exit 1
# shellcheck disable=SC1090
source "$ROOT/c6-rust.env"

mkdir -p "$ROOT/logs" "$ROOT/results/verify30"
LOG="$ROOT/logs/verify30.out"
exec > >(tee -a "$LOG") 2>&1

note() { echo "--- $*"; }
stamp() { date +%H:%M:%S; }
nodes() { local n v; for ((n = 0; n < CLUSTER_SIZE; n++)); do v=SSH_CLUSTER_NODE${n}; echo "${!v}"; done; }
LEADER=$(nodes | head -1); CLIENT=$SSH_CLIENT_NODE
sshx() { local h=$1; shift; ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${h}" "$@"; }

cleanup()
{
  local ip
  for ip in $(nodes) "$CLIENT"
  do
    sshx "$ip" '
      pkill -TERM -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -TERM -x aeronmd 2>/dev/null; pkill -TERM -f "[i]o.aeron" 2>/dev/null; sleep 2
      pkill -KILL -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -KILL -x aeronmd 2>/dev/null; pkill -KILL -f "[i]o.aeron" 2>/dev/null
      rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive /dev/shm/p3a-archive
      true' || echo "cleanup ${ip} failed"
  done
}

cell() { # name, iterations, payload, extra-env...
  local name=$1 iters=$2 payload=$3
  shift 3
  cleanup
  mkdir -p "$ROOT/results/verify30/$name"
  echo "===== $name iters=${iters} payload=${payload} $(stamp) ${*:-}"
  # the per-second probe, on the leader and on the client
  sshx "$LEADER" "bash /opt/deepmsg-test/bench-1.54.2/scripts/aeron/cluster/batch/probe.sh $((iters + 8)) /tmp/probe-${name}.csv" &
  local probe_pid=$!
  sshx "$CLIENT" "bash /opt/deepmsg-test/bench-1.54.2/scripts/aeron/cluster/batch/probe.sh $((iters + 8)) /tmp/probe-${name}.csv" &
  local probe2_pid=$!
  env "$@" \
    BENCH_DOWNLOAD_DIR="$ROOT/results/verify30/$name" RUNS=1 ITERATIONS="$iters" \
    WARMUP_ITERATIONS=5 MESSAGE_RATE=1000K WARMUP_MESSAGE_RATE=25K \
    MESSAGE_LENGTH="$payload" BURST_SIZE=1 \
    timeout 420 "$BENCH" --client-drivers java --server-drivers embedded \
      --server-impl cpp --server-driver-mode embedded --file-sync-level 0 --mtu 1408 \
      > "$ROOT/logs/verify30-$name.log" 2>&1
  local rc=$?
  wait "$probe_pid" 2>/dev/null; wait "$probe2_pid" 2>/dev/null
  sshx "$LEADER" "cat /tmp/probe-${name}.csv" > "$ROOT/logs/probe-leader-${name}.csv" 2>/dev/null || true
  sshx "$CLIENT" "cat /tmp/probe-${name}.csv" > "$ROOT/logs/probe-client-${name}.csv" 2>/dev/null || true
  local l=$ROOT/logs/verify30-$name.log
  printf '  rc=%s samples=%s p50=%s p99=%s warns=%s\n' "$rc" \
    "$(grep -aE 'Total count' "$l" | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' "$l")" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.990625000000 /{print $1; exit}' "$l")" \
    "$(grep -acE '\*\*\* WARNING|\.FAIL' "$l")"
  grep -aE "\*\*\* WARNING" "$l" | head -2 || true
}

# ---------------------------------------------------------------------------
echo "===== Step 0: static checks $(stamp)"
for ip in $(nodes)
do
  note "$ip"
  sshx "$ip" 'df -Th /data /data/p3a/archive 2>/dev/null | tail -2; mount | grep -E " /data " || echo "  /data NOT a mount"; lsblk -no NAME,SIZE,MOUNTPOINT 2>/dev/null | grep -E "vdb|/data"'
done

# ---------------------------------------------------------------------------
echo "===== Step 1: the cells $(stamp)"
# The control comes first: 1M x 10 s. 2026-11-27 ran it clean at 15:46 and at
# 65% at 17:12 on the same rig, so until this cell is read, "30 s fails" and
# "this session is slow" cannot be told apart.
cell e-control-10s 10 32
cell a-baseline 30 32
cell b-nofstrim 30 32 DEEPMSG_FSTRIM=0
cell c-shm      30 32 NODE0_ARCHIVE_DIR=/dev/shm/p3a-archive NODE1_ARCHIVE_DIR=/dev/shm/p3a-archive NODE2_ARCHIVE_DIR=/dev/shm/p3a-archive
cell d-4byte    30 4

cleanup
echo "===== done $(stamp)"
tar -czf "$ROOT/results-verify30.tgz" -C "$ROOT" results/verify30 logs
echo "package: $ROOT/results-verify30.tgz"
