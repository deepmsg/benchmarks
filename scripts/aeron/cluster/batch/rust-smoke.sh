#!/usr/bin/env bash
##
## Rust arm of the C6 cluster batch — deploy, handshake, run cells (on ctrl).
##
##   scp -i ... rust-smoke.sh c6-rust.env root@<CTRL>:/root/c6-cluster-bench-2026-11-27/
##   ssh -i ... root@<CTRL> 'bash /root/c6-cluster-bench-2026-11-27/rust-smoke.sh'
##
## Default is the plumbing smoke: three members, 25K:32, 10+5, one cell. The
## point is to learn whether a 1.54.2 Rust cluster starts, elects, gossips,
## archives and serves the official Java LoadTestRig at all. It is NOT a
## reading: one cell, one session, no paired control.
##
##   RATES="25K 101K 301K" CELL_ITERATIONS=60 CELL_WARMUP=30 bash rust-smoke.sh
##
## runs the same cells the C++/Java arms were measured on, still without a
## paired control.
##
## ★ Prerequisite: /root/c6-p0-pkgs must hold the CURRENT bench-1.54.2.tar.gz
## (it carries the start/stop cell-dir fix, bfc87cc) and rust-bin-1.54.2.tar.gz
## from stage-rust.sh. The 11:00 package from the first window is stale and
## would put the Rust member's counters outside the downloaded tree.
##
## ★ Not yet implemented: the Java arm drops caches and trims the filesystem
## before every cell (remote-cluster-benchmarks, `sync; drop_caches; fstrim`).
## The C++ and Rust launchers do not, so those arms start warm. Until that is
## decided, no rust-vs-java number from this script is a reading.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
PKG=${PKG:-/root/c6-p0-pkgs}
BENCH_DEST=/opt/deepmsg-test/bench-1.54.2
BIN_DEST=/opt/deepmsg-test/bin
RUST_BIN_DEST=/opt/deepmsg-test/bin-rust
ENV_FILE=$ROOT/c6-rust.env
START=$(date +%s)
FAILED=0

RATES=${RATES:-25K}
CELL_ITERATIONS=${CELL_ITERATIONS:-10}
CELL_WARMUP=${CELL_WARMUP:-5}

mkdir -p "$ROOT/logs" "$ROOT/results"
LOG="$ROOT/logs/rust-smoke.log"
exec > >(tee -a "$LOG") 2>&1

elapsed_min() { echo $(( ($(date +%s) - START) / 60 )); }
phase() { echo; echo "===== [$(date +%H:%M:%S), +$(elapsed_min)m] $* ====="; }
note() { echo "--- $*"; }

[[ -f "$ENV_FILE" ]] || { echo "rust-smoke: no $ENV_FILE"; exit 1; }
# shellcheck disable=SC1090
source "$ENV_FILE"
KEY=$SSH_KEY_FILE
SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes)

sshx() { local host=$1; shift; ssh "${SSH_OPTS[@]}" "root@${host}" "$@"; }
scpx() { local host=$1; shift; scp "${SSH_OPTS[@]}" "$@" "root@${host}:"; }
nodes() { local n v; for ((n = 0; n < CLUSTER_SIZE; n++)); do v=SSH_CLUSTER_NODE${n}; echo "${!v}"; done; }
all_hosts() { nodes; echo "$SSH_CLIENT_NODE"; }
reachable() { sshx "$1" true >/dev/null 2>&1; }

cleanup_remote()
{
  local host=$1
  # ★ Not `pkill -x deepmsg-cluster`: the Rust CM and container rename their
  # process (comm) to the agent role — `consensus-modul`, `clustered-servi` —
  # so an exact-name match leaves both running with their ports held. Match
  # the command line instead; the brackets keep the pattern off its own.
  sshx "$host" '
    pkill -TERM -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
    pkill -TERM -x "aeronmd" 2>/dev/null
    pkill -TERM -f "[i]o.aeron" 2>/dev/null
    sleep 2
    pkill -KILL -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
    pkill -KILL -x "aeronmd" 2>/dev/null
    pkill -KILL -f "[i]o.aeron" 2>/dev/null
    rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive
    echo "left=$(pgrep -c -f "[d]eepmsg|[i]o[.]aeron" || true)"
  ' || true
}

cleanup_all()
{
  local h
  for h in $(all_hosts); do
    reachable "$h" && cleanup_remote "$h" || echo "cleanup: $h unreachable"
  done
}

HARNESS=$BENCH_DEST/scripts/aeron/remote-cluster-benchmarks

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

run_cell()
{
  local name=$1 rate=$2
  local log=$ROOT/logs/rust-$name.log
  local dl=$ROOT/results/rust-$name
  mkdir -p "$dl"
  note "run rust-$name rate=${rate} iters=${CELL_ITERATIONS}+${CELL_WARMUP}"
  (
    export BENCH_DOWNLOAD_DIR="$dl"
    export RUNS=1
    export ITERATIONS="$CELL_ITERATIONS"
    export WARMUP_ITERATIONS="$CELL_WARMUP"
    export WARMUP_MESSAGE_RATE="$rate"
    export MESSAGE_RATE="$rate"
    export MESSAGE_LENGTH=32
    export BURST_SIZE=1
    timeout 1200 "$HARNESS" \
      --client-drivers java --server-drivers embedded \
      --server-impl rust --server-driver-mode embedded \
      --file-sync-level 0 --mtu 1408
  ) >"$log" 2>&1
  local rc=$?
  echo "rc=$rc log=$log"
  grep -aE '\*\*\* WARNING|\.FAIL' "$log" | head -5 || true
  (( rc != 0 )) && FAILED=1
  parse_p50 "$log"
  # The client's own accounting is the first thing to read: a cell that
  # "passed" while offering fewer messages than it reports is not a pass.
  grep -aE "sent|received|Rejected|backpressure" "$log" | tail -4 || true
}

# ---------------------------------------------------------------------------
phase "0. connectivity"

for h in $(all_hosts)
do
  if reachable "$h"; then
    printf '  %-12s %s\n' "$h" "$(sshx "$h" 'hostname; nproc | tr "\n" " "')"
  else
    echo "  $h UNREACHABLE" >&2; FAILED=1
  fi
done
(( FAILED == 0 )) || { echo "rust-smoke: a host is unreachable; nothing to run" >&2; exit 1; }

# ---------------------------------------------------------------------------
phase "1. init (non-persistent; boot.md §1)"

if [[ -x /root/axc/00-init-nodes-nospot.sh ]]
then
  bash /root/axc/00-init-nodes-nospot.sh 1 2 3 4 || { echo "init failed" >&2; FAILED=1; }
else
  echo "rust-smoke: /root/axc/00-init-nodes-nospot.sh is missing" >&2; FAILED=1
fi
for h in $(all_hosts)
do
  sshx "$h" 'echo -n "rmem="; sysctl -n net.core.rmem_max; ip -4 -br addr show eth1 | head -1' || true
done

# ---------------------------------------------------------------------------
phase "2. deploy (bench + cpp bins + rust bins)"

[[ -f "$PKG/bench-1.54.2.tar.gz" && -f "$PKG/bin-1.54.2.tar.gz" \
   && -f "$PKG/rust-bin-1.54.2.tar.gz" ]] || {
  echo "rust-smoke: packages missing under $PKG (stage-rust.sh builds rust-bin)" >&2; exit 1; }

# The refusals that cost a window last time: a stale harness package without
# the cell-dir fix, and a stale 1.53.2 driver.
mkdir -p /tmp/pkgcheck && rm -rf /tmp/pkgcheck/* && tar -xzf "$PKG/bench-1.54.2.tar.gz" -C /tmp/pkgcheck \
  ./scripts/aeron/remote-cluster-benchmarks 2>/dev/null || true
if ! grep -qF '[[ "${output_dir}" == /* ]]' /tmp/pkgcheck/scripts/aeron/remote-cluster-benchmarks 2>/dev/null
then
  echo "rust-smoke: bench package predates the cell-dir fix (bfc87cc); restage with stage-local.sh" >&2
  exit 1
fi
mkdir -p /tmp/rustcheck && rm -rf /tmp/rustcheck/* && tar -xzf "$PKG/rust-bin-1.54.2.tar.gz" -C /tmp/rustcheck
# `grep -q` would SIGPIPE `strings`; under `set -o pipefail` that reads as a
# failure and the wrong branch wins.
if (( $(strings /tmp/rustcheck/deepmsg-driver | grep -c -- "version=1.54.2 ") == 0 ))
then
  echo "rust-smoke: rust package does not carry 1.54.2; restage with stage-rust.sh" >&2
  exit 1
fi

for h in $(all_hosts)
do
  note "deploy -> $h"
  scpx "$h" "$PKG/bench-1.54.2.tar.gz" "$PKG/bin-1.54.2.tar.gz" \
    "$PKG/rust-bin-1.54.2.tar.gz" "$ENV_FILE" || { FAILED=1; continue; }
  sshx "$h" "
    mkdir -p $BENCH_DEST $BIN_DEST $RUST_BIN_DEST
    tar -xzf ~/bench-1.54.2.tar.gz -C $BENCH_DEST
    tar -xzf ~/bin-1.54.2.tar.gz -C $BIN_DEST
    tar -xzf ~/rust-bin-1.54.2.tar.gz -C $RUST_BIN_DEST
    chmod +x $BENCH_DEST/scripts/aeron/* $BENCH_DEST/scripts/aeron/cluster/*/*.sh \
      $BIN_DEST/* $RUST_BIN_DEST/* 2>/dev/null
    for b in deepmsg-driver deepmsg-archive deepmsg-cluster-node deepmsg-clustered-service-container; do
      test -x $RUST_BIN_DEST/\$b || { echo \"missing \$b\"; exit 1; }
    done
    if ldd $RUST_BIN_DEST/deepmsg-driver 2>/dev/null | grep -q 'not found'; then
      echo 'MISSING SHARED LIBRARIES'; ldd $RUST_BIN_DEST/deepmsg-driver | grep 'not found'; exit 1
    fi
    echo "env $(sha256sum ~/c6-rust.env | cut -c1-16)"
    echo 'deployed'
  " || { echo "deploy on $h failed" >&2; FAILED=1; }
done
(( FAILED == 0 )) || { echo "rust-smoke: deploy failed" >&2; exit 1; }

# ---------------------------------------------------------------------------
phase "3. preflight + handshake"

$BENCH_DEST/scripts/aeron/cluster/common/preflight-env.sh "$ENV_FILE" || FAILED=1
# The handshake runs where the binaries are: the rust files do not exist on
# ctrl, so a ctrl-side `SERVER_IMPL=rust` handshake would fail on `require_file`
# and mean nothing. The node's copy of the env was scp'd to /root/c6-rust.env.
first_node=$(nodes | head -1)
sshx "$first_node" "$BENCH_DEST/scripts/aeron/cluster/common/version-handshake.sh /root/c6-rust.env" || FAILED=1
(( FAILED == 0 )) || { echo "rust-smoke: preflight/handshake failed; fix before any cell" >&2; exit 1; }

# ---------------------------------------------------------------------------
phase "4. cleanup"
cleanup_all

# ---------------------------------------------------------------------------
phase "5. Rust cells (three members, embedded four-process split)"

for rate in $RATES
do
  run_cell "$rate" "$rate"
  cleanup_all
done

# ---------------------------------------------------------------------------
phase "6. collect"

for h in $(all_hosts)
do
  dest=$ROOT/logs/node-$h
  mkdir -p "$dest"
  scpx "$h" '/tmp/benchmarks-cluster-*.log' "$dest/" >/dev/null 2>&1 || true
  # Fallback: counters written by the launcher, in case the result download
  # did not carry the cell dir back again.
  sshx "$h" "tar -czf - -C $BENCH_DEST/scripts/results . 2>/dev/null" \
    > "$dest/scripts-results.tgz" 2>/dev/null || true
  sshx "$h" "for f in /data/p3a/cluster/*.dat; do :; done; ls -l /data/p3a/cluster 2>/dev/null | head -3" || true
done

cleanup_all

TGZ=$ROOT/results-2026-11-27-rust.tgz
tar -czf "$TGZ" -C "$ROOT" results logs

echo
echo "===== summary ====="
echo "elapsed: $(elapsed_min)m, FAILED=${FAILED}, package=$TGZ"
for rate in $RATES
do
  [[ -f "$ROOT/logs/rust-$rate.log" ]] || continue
  echo "-- rust-$rate"
  grep -aE 'Running measurement|rc=|samples' "$ROOT/logs/rust-$rate.log" | head -3 || true
done
exit "$FAILED"
