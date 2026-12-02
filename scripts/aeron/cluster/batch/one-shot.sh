#!/usr/bin/env bash
##
## One-hour C6 window (Spot) — 2026-11-27.
##
## Run on ctrl after the packages are uploaded:
##
##   bash /root/c6-cluster-bench-2026-11-27/one-shot.sh
##
## It does, in order, and skips what the clock no longer allows:
##   0 connectivity, 1 init, 2 deploy, 3 preflight + handshake, 4 cleanup,
##   5 Java reference smoke, 6 Java A/A (pre-seam vs seam), 7 C++ single-member
##   smoke, 8 collect.
##
## What this window can prove: the seam does not change the Java path, the
## C++ 1.54.2 arm starts and serves the official client on one member. What it
## cannot prove: Rust (the local binaries are 1.53.2), the three-member C++
## arm, or P4c's four-process split. Do not relabel a smoke as a reading.
##
## Every phase writes its own log under $ROOT/logs and its results under
## $ROOT/results; phase 8 tars both. Spot can take a node at any time, so the
## script checks reachability before each phase and collects what exists.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
PKG=${PKG:-/root/c6-p0-pkgs}
BENCH_DEST=/opt/deepmsg-test/bench-1.54.2
BIN_DEST=/opt/deepmsg-test/bin
ENV_FILE=$ROOT/c6.env
SINGLE_FILE=$ROOT/c6-single.env
BUDGET_MIN=${BUDGET_MIN:-55}
START=$(date +%s)
FAILED=0

mkdir -p "$ROOT/logs" "$ROOT/results"
LOG="$ROOT/logs/one-shot.log"
exec > >(tee -a "$LOG") 2>&1

elapsed_min() { echo $(( ($(date +%s) - START) / 60 )); }
budget_left() { echo $(( BUDGET_MIN - $(elapsed_min) )); }
have() { (( $(budget_left) > ${1:-0} )); }
phase() { echo; echo "===== [$(date +%H:%M:%S), +$(elapsed_min)m, left $(budget_left)m] $* ====="; }
note() { echo "--- $*"; }

[[ -f "$ENV_FILE" ]] || { echo "one-shot: no $ENV_FILE"; exit 1; }
[[ -f "$SINGLE_FILE" ]] || { echo "one-shot: no $SINGLE_FILE"; exit 1; }
# shellcheck disable=SC1090
source "$ENV_FILE"
KEY=$SSH_KEY_FILE
SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes)

sshx() { local host=$1; shift; ssh "${SSH_OPTS[@]}" "root@${host}" "$@"; }
scpx() { local host=$1; shift; scp "${SSH_OPTS[@]}" "$@" "root@${host}:"; }
nodes() { local n v; for ((n = 0; n < CLUSTER_SIZE; n++)); do v=SSH_CLUSTER_NODE${n}; echo "${!v}"; done; }
all_hosts() { nodes; echo "$SSH_CLIENT_NODE"; }

reachable()
{
  local host=$1
  sshx "$host" true >/dev/null 2>&1
}

cleanup_remote()
{
  local host=$1
  sshx "$host" '
    pkill -TERM -x "deepmsg-cluster" 2>/dev/null
    pkill -TERM -x "deepmsg-driver" 2>/dev/null
    pkill -TERM -x "deepmsg-archive" 2>/dev/null
    pkill -TERM -x "aeronmd" 2>/dev/null
    pkill -TERM -f "[i]o.aeron" 2>/dev/null
    sleep 2
    pkill -KILL -x "deepmsg-cluster" 2>/dev/null
    pkill -KILL -x "deepmsg-driver" 2>/dev/null
    pkill -KILL -x "deepmsg-archive" 2>/dev/null
    pkill -KILL -f "[i]o.aeron" 2>/dev/null
    rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive
    echo "left=$(pgrep -c -f "[d]eepmsg|[i]o[.]aeron" || true)"
  ' || true
}

cleanup_all()
{
  local h
  for h in $(all_hosts)
  do
    reachable "$h" && cleanup_remote "$h" || echo "cleanup: $h unreachable"
  done
}

HARNESS=$BENCH_DEST/scripts/aeron/remote-cluster-benchmarks
OLD_HARNESS=$BENCH_DEST/scripts/aeron/remote-cluster-benchmarks.pre-a-prime

# run_cell <name> <script> [harness args...]
# Uses the grid overrides in ITER/WARMUP (env) and leaves BENCH_DOWNLOAD_DIR
# inside this batch's tree.
run_cell()
{
  local name=$1 script=$2
  shift 2
  local log=$ROOT/logs/${name}.log
  local dl=$ROOT/results/${name}
  mkdir -p "$dl"
  note "run ${name}: ${script##*/} $*"
  (
    export BENCH_DOWNLOAD_DIR="$dl"
    export RUNS=1
    export ITERATIONS="${CELL_ITERATIONS:-10}"
    export WARMUP_ITERATIONS="${CELL_WARMUP:-5}"
    export MESSAGE_RATE=25K
    export MESSAGE_LENGTH=32
    export BURST_SIZE=1
    "$script" "$@"
  ) >"$log" 2>&1
  local rc=$?
  echo "rc=$rc log=$log"
  grep -aE '\*\*\* WARNING|\.FAIL' "$log" | head -5 || true
  if (( rc != 0 ))
  then
    FAILED=1
  fi
  return $rc
}

parse_p50()
{
  local log=$1
  [[ -f "$log" ]] || return 0
  awk '
    /^Histogram \[/ { name=$0; sub(/^Histogram \[/, "", name); sub(/\]:$/, "", name) }
    / 0\.500000000000 / { printf "  %-70s p50 %s\n", name, $1 }
    / 0\.990625000000 / { printf "  %-70s p99 %s\n", name, $1 }
  ' "$log" | tail -8
}

# ---------------------------------------------------------------------------
phase "0. connectivity"

for h in $(all_hosts)
do
  if reachable "$h"
  then
    printf '  %-12s %s\n' "$h" "$(sshx "$h" 'hostname; nproc | tr "\n" " "' 2>/dev/null)"
  else
    echo "  $h UNREACHABLE" >&2
    FAILED=1
  fi
done
if (( FAILED != 0 ))
then
  echo "one-shot: a host is unreachable; nothing to run" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
phase "1. init (non-persistent; boot.md §1)"

if [[ -x /root/axc/00-init-nodes-nospot.sh ]]
then
  bash /root/axc/00-init-nodes-nospot.sh 1 2 3 4 || { echo "init failed" >&2; FAILED=1; }
else
  echo "one-shot: /root/axc/00-init-nodes-nospot.sh is missing; run the boot.md init by hand" >&2
  FAILED=1
fi

for h in $(all_hosts)
do
  note "$h"
  sshx "$h" '
    echo -n "rmem="; sysctl -n net.core.rmem_max
    echo -n "wmem="; sysctl -n net.core.wmem_max
    echo -n "backlog="; sysctl -n net.core.netdev_max_backlog
    echo -n "hugepages="; sysctl -n vm.nr_hugepages
    ip -4 -br addr show eth1
    ip route show default
    ethtool -i eth1 | grep bus-info
    df -h /dev/shm | tail -1
  ' || true
done
note "n1 -> n4 data plane"
client_ip=${SSH_CLIENT_IP:-$(sshx "$SSH_CLIENT_NODE" "ip -4 -br addr show eth1 | awk '{print $3}' | cut -d/ -f1")}
sshx "$(nodes | head -1)" "ping -I eth1 -c 3 -W 1 -q ${client_ip} | tail -1" || true

# ---------------------------------------------------------------------------
phase "2. deploy (packages already on ctrl)"

[[ -f "$PKG/bench-1.54.2.tar.gz" && -f "$PKG/bin-1.54.2.tar.gz" ]] || {
  echo "one-shot: packages missing under $PKG" >&2; exit 1; }

mkdir -p "$BENCH_DEST" "$BIN_DEST"
tar -xzf "$PKG/bench-1.54.2.tar.gz" -C "$BENCH_DEST"
tar -xzf "$PKG/bin-1.54.2.tar.gz" -C "$BIN_DEST"
chmod +x "$BENCH_DEST"/scripts/aeron/* "$BIN_DEST"/* 2>/dev/null || true
chmod +x "$BENCH_DEST"/scripts/aeron/cluster/*/*.sh 2>/dev/null || true

for h in $(all_hosts)
do
  note "deploy -> $h"
  scpx "$h" "$PKG/bench-1.54.2.tar.gz" "$PKG/bin-1.54.2.tar.gz" "$ENV_FILE" "$SINGLE_FILE" || {
    echo "scp to $h failed" >&2; FAILED=1; continue; }
  sshx "$h" "
    mkdir -p $BENCH_DEST $BIN_DEST
    tar -xzf ~/bench-1.54.2.tar.gz -C $BENCH_DEST
    tar -xzf ~/bin-1.54.2.tar.gz -C $BIN_DEST
    chmod +x $BENCH_DEST/scripts/aeron/* $BIN_DEST/* 2>/dev/null
    chmod +x $BENCH_DEST/scripts/aeron/cluster/*/*.sh 2>/dev/null
    if ldd $BIN_DEST/deepmsg-cluster-node 2>/dev/null | grep -q 'not found'
    then
      echo 'MISSING SHARED LIBRARIES'
      ldd $BIN_DEST/deepmsg-cluster-node | grep 'not found'
      exit 1
    fi
    test -x $BIN_DEST/deepmsg-cluster-node
    test -x $BIN_DEST/deepmsg-clustered-service-container
    test -x $BIN_DEST/cnc-dump
    echo 'deployed'
  " || { echo "deploy on $h failed" >&2; FAILED=1; }
done

note "jar sha on ctrl and client"
sha256sum "$BENCH_DEST/benchmarks-all/build/libs/benchmarks.jar"
sshx "$SSH_CLIENT_NODE" "sha256sum $BENCH_DEST/benchmarks-all/build/libs/benchmarks.jar" || true

# ---------------------------------------------------------------------------
phase "3. preflight + version handshake"

# shellcheck disable=SC1090
source "$ENV_FILE"
"$BENCH_DEST/scripts/aeron/cluster/common/preflight-env.sh" "$ENV_FILE" || FAILED=1

SERVER_IMPL=java "$BENCH_DEST/scripts/aeron/cluster/common/version-handshake.sh" "$ENV_FILE" || FAILED=1

# The C++ binaries live on the nodes, not on ctrl.
first_node=$(nodes | head -1)
sshx "$first_node" "source /root/c6.env; SERVER_IMPL=cpp $BENCH_DEST/scripts/aeron/cluster/common/version-handshake.sh" || FAILED=1

if (( FAILED != 0 ))
then
  echo "one-shot: preflight/handshake failed; fix that before any cell" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
phase "4. cleanup before the first cell"
cleanup_all

# ---------------------------------------------------------------------------
phase "5. Java reference smoke (seam, --server-impl java)"

if have 20
then
  CELL_ITERATIONS=10 CELL_WARMUP=5 \
    run_cell java-smoke "$HARNESS" \
      --client-drivers java --server-drivers java \
      --server-impl java --server-driver-mode external \
      --file-sync-level 0 --mtu 1408 || true
  parse_p50 "$ROOT/logs/java-smoke.log"
else
  note "skipped: not enough clock"
fi
cleanup_all

# ---------------------------------------------------------------------------
phase "6. Java A/A: pre-seam script vs seam, same cell"

if have 18
then
  CELL_ITERATIONS=20 CELL_WARMUP=10
  export CELL_ITERATIONS CELL_WARMUP
  run_cell aa-old "$OLD_HARNESS" --client-drivers java --server-drivers java \
    --file-sync-level 0 --mtu 1408 || true
  cleanup_all
  run_cell aa-new-1 "$HARNESS" --client-drivers java --server-drivers java \
    --server-impl java --server-driver-mode external \
    --file-sync-level 0 --mtu 1408 || true
  cleanup_all
  if have 6
  then
    run_cell aa-new-2 "$HARNESS" --client-drivers java --server-drivers java \
      --server-impl java --server-driver-mode external \
      --file-sync-level 0 --mtu 1408 || true
    cleanup_all
  fi
  unset CELL_ITERATIONS CELL_WARMUP
  note "A/A p50/p99"
  parse_p50 "$ROOT/logs/aa-old.log"
  parse_p50 "$ROOT/logs/aa-new-1.log"
  parse_p50 "$ROOT/logs/aa-new-2.log"
else
  note "skipped: not enough clock"
fi

# ---------------------------------------------------------------------------
phase "7. C++ single-member smoke (P1, embedded driver)"

if have 12
then
  (
    # Single-member overrides: CLUSTER_SIZE, members, endpoints.
    # shellcheck disable=SC1090
    source "$SINGLE_FILE"
    CELL_ITERATIONS=10 CELL_WARMUP=5
    export CELL_ITERATIONS CELL_WARMUP
    run_cell cpp-single "$HARNESS" \
      --client-drivers java --server-drivers embedded \
      --server-impl cpp --server-driver-mode embedded \
      --file-sync-level 0 --mtu 1408
    rc=$?
    parse_p50 "$ROOT/logs/cpp-single.log"
    exit $rc
  ) || FAILED=1
  cleanup_all
else
  note "skipped: not enough clock"
fi

# ---------------------------------------------------------------------------
phase "8. collect"

# Node-side /tmp logs are outside the result tree; keep what exists.
for h in $(all_hosts)
do
  dest=$ROOT/logs/node-$h
  mkdir -p "$dest"
  scpx "$h" '/tmp/benchmarks-cluster-*.log' "$dest/" >/dev/null 2>&1 || true
done

cleanup_all

tar -czf "$ROOT/results-2026-11-27.tgz" -C "$ROOT" results logs

echo
echo "===== summary ====="
echo "elapsed: $(elapsed_min)m / budget ${BUDGET_MIN}m, FAILED=${FAILED}"
for name in java-smoke aa-old aa-new-1 aa-new-2 cpp-single
do
  [[ -f "$ROOT/logs/${name}.log" ]] || continue
  echo "-- ${name}"
  grep -aE 'Running measurement|rc=' "$ROOT/logs/${name}.log" | head -2 || true
  parse_p50 "$ROOT/logs/${name}.log"
done
ls -lh "$ROOT/results-2026-11-27.tgz"
echo
echo "download with:"
echo "  scp -i /home/gavin/data/trader/cluster-1.pem root@CTRL_PUBLIC_IP:$ROOT/results-2026-11-27.tgz ."
