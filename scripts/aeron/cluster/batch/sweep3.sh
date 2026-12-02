#!/usr/bin/env bash
##
## Three-arm ceiling sweep for the C6 cluster batch (run on ctrl).
##
##   scp sweep3.sh root@<CTRL>:/root/c6-cluster-bench-2026-11-27/
##   bash /root/c6-cluster-bench-2026-11-27/sweep3.sh
##
## 11 rates (1000K .. 2000K, step 100K) x 3 arms (java reference, cpp, rust),
## 10 measurement iterations after 5 warmup, 32 B, burst 1.
##
## The order rotates with the rate index — ref,cpp,rust / cpp,rust,ref /
## rust,ref,cpp / … — so an arm-independent drift (a machine warming, a
## neighbour rebuilding) lands on all three arms instead of on whichever arm
## always runs last. This is a *sweep*, not a paired reading: one cell per
## arm per rate. A gap that survives the rotation is a candidate; confirming
## it needs a per-cell ABBA at that rate.
##
## ★ Every arm now starts each cell the same way: the Java path drops the page
## cache and trims in `remote-cluster-benchmarks`, and `contract.sh` does the
## same for the cpp/rust launchers.
##
## A cell that cannot hold the rate is a ceiling data point, not a batch
## failure: its rc, sample count and WARNINGs are recorded and the sweep moves
## on. The sample count is what separates "the arm failed" from "the client hit
## its own ceiling" (the harness prints the count it actually booked).
##
## Rerun-safe: a (rate, arm) already in the CSV is skipped.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
CSV=$ROOT/logs/sweep3.csv
# ★ Capture the caller's intent before sourcing the env: c6-rust.env exports
# the grid's own ITERATIONS=20, and a plain `ITERATIONS=${ITERATIONS:-10}`
# written *before* the source is silently overwritten by it (2026-11-27: the
# sweep ran 20 iterations, not 10).
ITERATIONS_OVERRIDE=${ITERATIONS:-}
WARMUP_OVERRIDE=${WARMUP:-}
# ★ Warm the grid at 25K, not at the cell's rate. Every prior reading on this
# grid did (the harness default), and 2026-11-27 showed why it matters: the
# first three 1M cells of the afternoon — the first heavy cells after a deploy —
# booked 7-16M of their samples at p50 2-3.5 s, and the same 1M cell four cells
# later booked all of them at 268 µs. The first cells are discarded below.
WARMUP_RATE=${WARMUP_RATE:-25K}

# One cell that is run and thrown away before the grid, for the same reason the
# 2026-11-25 capacity round discards the first arm after a boot.
DISCARD=${DISCARD:-1000K}
RATES=${RATES:-"1000K 1100K 1200K 1300K 1400K 1500K 1600K 1700K 1800K 1900K 2000K"}
ARMS=${ARMS:-"ref cpp rust"}

cd "$ROOT"
# shellcheck disable=SC1090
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

ITERATIONS=${ITERATIONS_OVERRIDE:-10}
WARMUP=${WARMUP_OVERRIDE:-5}

mkdir -p "$ROOT/logs" "$ROOT/results/sweep3"
LOG="$ROOT/logs/sweep3.out"
exec > >(tee -a "$LOG") 2>&1

note() { echo "--- $*"; }
stamp() { date +%H:%M:%S; }

cleanup()
{
  local ip
  for ip in $(nodes) "$SSH_CLIENT_NODE"
  do
    ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" '
      pkill -TERM -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -TERM -x aeronmd 2>/dev/null
      pkill -TERM -f "[i]o.aeron" 2>/dev/null
      sleep 2
      pkill -KILL -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
      pkill -KILL -x aeronmd 2>/dev/null
      pkill -KILL -f "[i]o.aeron" 2>/dev/null
      rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive
      true' || echo "cleanup ${ip} failed"
  done
}

arm_args()
{
  case "$1" in
    ref)  echo "--client-drivers java --server-drivers java --server-impl java --server-driver-mode external" ;;
    cpp)  echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    rust) echo "--client-drivers java --server-drivers embedded --server-impl rust --server-driver-mode embedded" ;;
    *)    echo "unknown arm $1" >&2; return 1 ;;
  esac
}

already_done() { [[ -f "$CSV" ]] && awk -F, -v r="$1" -v a="$2" '$1==r && $2==a {found=1} END {exit !found}' "$CSV"; }

[[ -f "$CSV" ]] || echo "rate,arm,rc,samples,p50_us,p99_us,max_us,warnings,start" > "$CSV"

order_for()
{
  # index 0: ref cpp rust; 1: cpp rust ref; 2: rust ref cpp
  local i=$1
  local -a base=(ref cpp rust)
  echo "${base[$((i % 3))]} ${base[$(((i + 1) % 3))]} ${base[$(((i + 2) % 3))]}"
}

echo "===== sweep3 start $(stamp) rates: ${RATES}"
echo "===== iterations ${ITERATIONS}+${WARMUP}, warmup rate ${WARMUP_RATE}, arms: ${ARMS}, csv: ${CSV}"

# The discard cell: same shape as a grid cell, recorded nowhere. Its job is to
# take the cold-start hit (page cache, JIT, first write-back) so that the grid
# begins on a settled machine.
if [[ -n "${DISCARD}" ]]
then
  note "discard cell ${DISCARD} ref (not recorded)"
  cleanup
  mkdir -p "$ROOT/results/sweep3/discard"
  BENCH_DOWNLOAD_DIR="$ROOT/results/sweep3/discard" RUNS=1 ITERATIONS="$ITERATIONS" \
    WARMUP_ITERATIONS="$WARMUP" MESSAGE_RATE="$DISCARD" WARMUP_MESSAGE_RATE="$WARMUP_RATE" \
    MESSAGE_LENGTH=32 BURST_SIZE=1 \
    timeout 900 "$BENCH" $(arm_args ref) --file-sync-level 0 --mtu 1408 \
    > "$ROOT/logs/sweep3-discard.log" 2>&1
  dlog=$ROOT/logs/sweep3-discard.log
  printf '  discard: samples=%s p50=%s warns=%s\n' \
    "$(grep -aE 'Total count' "$dlog" | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')" \
    "$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' "$dlog")" \
    "$(grep -acE '\*\*\* WARNING|\.FAIL' "$dlog")"
fi

i=0
for rate in $RATES
do
  for arm in $(order_for "$i")
  do
    if already_done "$rate" "$arm"
    then
      note "skip ${rate} ${arm} (in csv)"
      continue
    fi
    cleanup
    name="sweep3-${rate}-${arm}"
    dl="$ROOT/results/sweep3/${rate}-${arm}"
    mkdir -p "$dl"
    start=$(stamp)
    echo "===== ${rate} ${arm} ${start}"
    # shellcheck disable=SC2086
    BENCH_DOWNLOAD_DIR="$dl" RUNS=1 ITERATIONS="$ITERATIONS" WARMUP_ITERATIONS="$WARMUP" \
      MESSAGE_RATE="$rate" WARMUP_MESSAGE_RATE="$WARMUP_RATE" MESSAGE_LENGTH=32 BURST_SIZE=1 \
      timeout 900 "$BENCH" $(arm_args "$arm") --file-sync-level 0 --mtu 1408 \
      > "$ROOT/logs/${name}.log" 2>&1
    rc=$?
    log=$ROOT/logs/${name}.log
    samples=$(grep -aE "Total count" "$log" | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')
    p50=$(awk '/^Histogram \[/ {n=1} n && / 0\.500000000000 / {print $1; exit}' "$log")
    p99=$(awk '/^Histogram \[/ {n=1} n && / 0\.990625000000 / {print $1; exit}' "$log")
    max=$(grep -aE "#\[Max" "$log" | tail -1 | sed -E 's/.*Max *= *([0-9.]+).*/\1/')
    warns=$(grep -acE "\*\*\* WARNING|\.FAIL" "$log")
    echo "${rate},${arm},${rc},${samples:-0},${p50:-},${p99:-},${max:-},${warns},${start}" >> "$CSV"
    printf '  rc=%s samples=%s p50=%s p99=%s max=%s warnings=%s\n' \
      "$rc" "${samples:-?}" "${p50:-?}" "${p99:-?}" "${max:-?}" "$warns"
    if (( warns > 0 ))
    then
      grep -aE "\*\*\* WARNING|\.FAIL" "$log" | head -3
    fi
  done
  i=$((i + 1))
done

cleanup
echo "===== sweep3 done $(stamp)"
echo
echo "===== table ====="
column -s, -t < "$CSV" | sed 's/^/  /'
tar -czf "$ROOT/results-2026-11-27-sweep3.tgz" -C "$ROOT" results/sweep3 logs
echo "package: $ROOT/results-2026-11-27-sweep3.tgz"
