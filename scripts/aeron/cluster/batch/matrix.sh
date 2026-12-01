#!/usr/bin/env bash
##
## The knee matrix for the C6 cluster batch (run on ctrl).
##
##   bash matrix.sh
##
## Design (2026-11-27 review, Carbon Q1 + this session's additions):
##
##   matrix      : 5 rates x 4 arms x 3 rounds, 30 s cells, Latin rotation
##                 rates 1.0M / 1.2M / 1.45M / 1.75M / 2.0M -- the healthy
##                 baseline, where Java first departs from the others (1.2M),
##                 and the three knees
##                 arms   ref / cpp / cpp-nopin / rust
##                 `cpp-nopin` is the same binary with DEEPMSG_PIN=0: the cell
##                 says `pin=0`, so no thread, taskset or driver affinity is
##                 applied. It is the 2026-11-25 open question ("does pinning
##                 cost C++ UDP anything") asked inside one session.
##                 `cpp-r16` is the same binary with
##                 AERON_RECEIVER_IO_VECTOR_CAPACITY=16: the C receiver's
##                 `recvmmsg` vlen alone, against `cpp`'s shared 2
##                 (2026-11-29, Carbon EXP-1). Pair it with `cpp` in one
##                 batch, or the baseline is another boot's.
##                 `cpp-v1` is vlen=1: the per-datagram recvmsg path, which
##                 on 2026-11-29 turned cpp's 10.8 ms loss-repair plateau into
##                 Rust's 147 us and zero drops. Use it as the C arm now.
##   discard     : 2 cells, run before anything and recorded nowhere
##   confirm     : 1.75M and 2.0M x 3 arms at 60 s, one round
##                 60 s pushes 15-17 GiB per member past the dirty_ratio (12
##                 GiB) threshold, so the cell runs against writeback; the 30 s
##                 cells stop at the background threshold (6 GiB).
##
## Every cell records the leader's data-disk writes (`/proc/diskstats`), so a
## cell that drops at 60 s can be told apart: cluster, or the archive's copy.
##
## Rerun-safe: (rate, arm, round) already in the CSV is skipped.
##
## ■ Prerequisite: the launcher writes `pin` into cell.properties
##   (`remote-cluster-benchmarks`), and cpp/rust translate + launch honour it.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
CSV=${CSV:-$ROOT/logs/matrix.csv}
# Empty means "ask the leader"; 2026-11-26 machines kept /data on vdb, the
# 2026-11-28 machines have no data disk and /data is a directory on vda.
DATA_DISK=${DATA_DISK:-}

RATES=${RATES:-"1000K 1200K 1450K 1750K 2000K"}
ARMS=${ARMS:-"ref cpp cpp-nopin rust"}
ROUNDS=${ROUNDS:-3}
# ★ Capture the caller's intent before sourcing the env: c6-rust.env exports
# the grid's own ITERATIONS=20, and a plain `ITERATIONS=${ITERATIONS:-30}`
# written before the source is silently overwritten by it (2026-11-27: the
# first launch of this script ran 20 s cells while printing 30 in its own
# design line — the same bug the sweep script had).
ITERATIONS_OVERRIDE=${ITERATIONS:-}
WARMUP_OVERRIDE=${WARMUP:-}
# The payload. 32 B is the PPS/syscall probe; 288 B is the real-order size
# (and it puts the archive's ESSD PL1 write wall in play); 1392 B crosses the
# 1408 B mtu. Captured before the env source for the same reason as above.
MESSAGE_LENGTH_OVERRIDE=${MESSAGE_LENGTH:-}
WARMUP_RATE=${WARMUP_RATE:-25K}
DISCARD_CELLS=${DISCARD_CELLS:-2}
DISCARD_ARM=${DISCARD_ARM:-ref}
CONFIRM_RATES=${CONFIRM_RATES:-"1750K 2000K"}
CONFIRM_ARMS=${CONFIRM_ARMS:-"ref cpp rust"}
CONFIRM_ITERATIONS=${CONFIRM_ITERATIONS:-60}

cd "$ROOT" || exit 1
# The grid runs all three arms and only c6-rust.env carries the Rust binary
# paths (DEEPMSG_RUST_*); every cell still passes --server-impl explicitly, so
# the env's SERVER_IMPL=rust does not decide the arm. C6_ENV overrides.
# shellcheck disable=SC1090
source "${C6_ENV:-$ROOT/c6-rust.env}"
ITERATIONS=${ITERATIONS_OVERRIDE:-30}
WARMUP=${WARMUP_OVERRIDE:-5}
MESSAGE_LENGTH=${MESSAGE_LENGTH_OVERRIDE:-32}

mkdir -p "$ROOT/logs" "$ROOT/results/matrix"
LOG="$ROOT/logs/matrix.out"
exec > >(tee -a "$LOG") 2>&1

note() { echo "--- $*"; }
stamp() { date +%H:%M:%S; }

nodes()
{
  local n v
  for ((n = 0; n < CLUSTER_SIZE; n++))
  do
    v=SSH_CLUSTER_NODE${n}
    echo "${!v}"
  done
}

LEADER=$(nodes | head -1)

if [[ -z "${DATA_DISK}" ]]
then
  # The device that carries /data, asked of the leader rather than assumed.
  DATA_DISK=$(ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${LEADER}" \
    'src=$(findmnt -n -o SOURCE --target /data 2>/dev/null); dev=$(lsblk -no PKNAME "$src" 2>/dev/null | head -1); if [ -z "$dev" ]; then dev=$(basename "$src" 2>/dev/null); dev=${dev%%\[*}; fi; echo "${dev:-vda}"' \
    2>/dev/null)
  DATA_DISK=${DATA_DISK:-vda}
fi
note "data disk: ${DATA_DISK}"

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
      rm -rf /dev/shm/aeron /dev/shm/p3a /data/p3a/cluster /data/p3a/archive
      true' || echo "cleanup ${ip} failed"
  done
}

arm_args()
{
  case "$1" in
    ref)       echo "--client-drivers java --server-drivers java --server-impl java --server-driver-mode external" ;;
    cpp)       echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-nopin) echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-r16)   echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-v1)    echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-v1-fast) echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-v1-base) echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-main)  echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    cpp-patch) echo "--client-drivers java --server-drivers embedded --server-impl cpp --server-driver-mode embedded" ;;
    rust)      echo "--client-drivers java --server-drivers embedded --server-impl rust --server-driver-mode embedded" ;;
    rust-old)  echo "--client-drivers java --server-drivers embedded --server-impl rust --server-driver-mode embedded" ;;
    rust-set)  echo "--client-drivers java --server-drivers embedded --server-impl rust --server-driver-mode embedded" ;;
    rust-main) echo "--client-drivers java --server-drivers embedded --server-impl rust --server-driver-mode embedded" ;;
    *)         return 1 ;;
  esac
}

# The cell's `pin` comes from this variable on the harness side.
arm_pin() { [[ "$1" == "cpp-nopin" ]] && echo 0 || echo 1; }

# Which `deepmsg-cluster-node` binary the cell runs. The syscall-path
# experiment arms (2026-11-29) swap only this binary -- the driver is embedded
# in it; every other arm keeps the deployed one.
arm_cluster_node()
{
  case "$1" in
    cpp-v1-fast) echo /opt/deepmsg-test/bin/deepmsg-cluster-node-fast ;;
    cpp-v1-base) echo /opt/deepmsg-test/bin/deepmsg-cluster-node-base ;;
    cpp-main)    echo /opt/deepmsg-test/bin/deepmsg-cluster-node-main ;;
    cpp-patch)   echo /opt/deepmsg-test/bin/deepmsg-cluster-node-patch ;;
    *)           echo "${DEEPMSG_CPP_CLUSTER_NODE}" ;;
  esac
}

# Which Rust binaries the cell runs. `rust-main` is the build that carries the
# 2026-11-30 ingress/image fixes; `rust-set` is the PR #190 send-batch build;
# `rust-old` is the pre-#189 stock build kept for the A/B. Every other arm is
# the env's default. The directory holds driver, archive, node, container and
# cnc-dump under their usual names.
arm_rust_bin_dir()
{
  case "$1" in
    rust-old)  echo /opt/deepmsg-test/rust-bin-dpdk.bak-2026-11-30-diag ;;
    rust-set)  echo /opt/deepmsg-test/bin-rust-set ;;
    rust-main) echo /opt/deepmsg-test/rust-bin-main191 ;;
    *)         dirname "${DEEPMSG_RUST_DRIVER:-/opt/deepmsg-test/rust-bin-dpdk/deepmsg-driver}" ;;
  esac
}

# The C receiver's `recvmmsg` vlen is the receive call's shape, not a size:
#   cpp-r16  vlen=16, the batched path (tested 2026-11-29: no effect, the
#            per-call msghdr/iovec array copy grows with vlen);
#   cpp-v1   vlen=1, which makes the transport take the per-datagram `recvmsg`
#            path (aeron_udp_channel_transport.c:669) — the same shape as the
#            Rust driver's `recvfrom`. Two cells on 2026-11-29 went from
#            10.8 ms / 1.19M drops to 147.2 us / 0 drops.
# Empty means "the cell default" (the shared 2); `:-` treats it as unset, so
# every other arm keeps exactly the behaviour it had.
arm_receiver_io_vector()
{
  case "$1" in
    cpp-r16) echo 16 ;;
    cpp-v1)  echo 1 ;;
    cpp-v1-fast) echo 1 ;;
    cpp-v1-base) echo 1 ;;
    cpp-main)  echo 1 ;;
    cpp-patch) echo 1 ;;
    *)       echo "" ;;
  esac
}

disk_sectors()
{
  ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${LEADER}" \
    "awk '\$3==\"${DATA_DISK}\"{print \$10}' /proc/diskstats" 2>/dev/null | head -1
}

already_done()
{
  [[ -f "$CSV" ]] && awk -F, -v r="$1" -v a="$2" -v d="$3" \
    '$1==r && $2==a && $3==d {found=1} END {exit !found}' "$CSV"
}

# run_cell <rate> <arm> <round> <iterations> <record:0|1>
run_cell()
{
  local rate=$1 arm=$2 round=$3 iters=$4 record=$5
  local name="${rate}-${arm}-r${round}-i${iters}"
  local log=$ROOT/logs/matrix-${name}.log
  local dl=$ROOT/results/matrix/${name}
  cleanup
  mkdir -p "$dl"
  local sectors0 elapsed mb_s rc
  sectors0=$(disk_sectors)
  local start_epoch
  start_epoch=$(date +%s)
  echo "===== ${name} $(stamp)"
  # Where this arm's binaries live. The env carries the default Rust paths;
  # a named Rust arm overrides them from its own directory. The C++ arms only
  # swap the cluster node (the driver is embedded in it).
  local rust_dir="" cnc_dump="${DEEPMSG_CNC_DUMP:-/opt/deepmsg-test/bin/cnc-dump}"
  case "$arm" in
    rust|rust-old|rust-set|rust-main)
      rust_dir=$(arm_rust_bin_dir "$arm")
      cnc_dump="${rust_dir}/cnc-dump"
      ;;
  esac
  # shellcheck disable=SC2086
  BENCH_DOWNLOAD_DIR="$dl" RUNS=1 ITERATIONS="$iters" WARMUP_ITERATIONS="$WARMUP" \
    MESSAGE_RATE="$rate" WARMUP_MESSAGE_RATE="$WARMUP_RATE" MESSAGE_LENGTH="$MESSAGE_LENGTH" BURST_SIZE=1 \
    DEEPMSG_PIN="$(arm_pin "$arm")" \
    AERON_RECEIVER_IO_VECTOR_CAPACITY="$(arm_receiver_io_vector "$arm")" \
    DEEPMSG_CPP_CLUSTER_NODE="$(arm_cluster_node "$arm")" \
    DEEPMSG_RUST_DRIVER="${rust_dir:+${rust_dir}/deepmsg-driver}" \
    DEEPMSG_RUST_ARCHIVE="${rust_dir:+${rust_dir}/deepmsg-archive}" \
    DEEPMSG_RUST_CLUSTER_NODE="${rust_dir:+${rust_dir}/deepmsg-cluster-node}" \
    DEEPMSG_RUST_CONTAINER="${rust_dir:+${rust_dir}/deepmsg-clustered-service-container}" \
    DEEPMSG_CNC_DUMP="${cnc_dump}" \
    timeout 900 "$BENCH" $(arm_args "$arm") --file-sync-level 0 --mtu 1408 >"$log" 2>&1
  rc=$?
  elapsed=$(( $(date +%s) - start_epoch ))
  local sectors1
  sectors1=$(disk_sectors)
  if [[ -n "${sectors0}" && -n "${sectors1}" ]] && (( elapsed > 0 ))
  then
    mb_s=$(awk -v a="$sectors0" -v b="$sectors1" -v t="$elapsed" 'BEGIN {printf "%.0f", (b-a)*512/1e6/t}')
  else
    mb_s=""
  fi
  local samples p50 p99 mx warns
  samples=$(grep -aE "Total count" "$log" | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')
  p50=$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' "$log")
  p99=$(awk '/^Histogram \[/{n=1} n && / 0\.990625000000 /{print $1; exit}' "$log")
  mx=$(grep -aE "#\[Max" "$log" | tail -1 | sed -E 's/.*Max *= *([0-9.]+).*/\1/')
  warns=$(grep -acE "\*\*\* WARNING|\.FAIL" "$log")
  printf '  rc=%s samples=%s p50=%s p99=%s warns=%s disk=%sMB/s\n' \
    "$rc" "${samples:-?}" "${p50:-?}" "${p99:-?}" "$warns" "${mb_s:-?}"
  if (( record == 1 ))
  then
    echo "${rate},${arm},${round},${rc},${samples:-0},${p50:-},${p99:-},${mx:-},${warns},${mb_s:-},$(stamp)" >> "$CSV"
  fi
}

order_for()
{
  # Latin rotation: shift the arm list by (round + rate index).
  local shift=$(( ($1 + $2) % ${#arm_list[@]} ))
  local i
  for ((i = 0; i < ${#arm_list[@]}; i++))
  do
    printf '%s ' "${arm_list[$(((i + shift) % ${#arm_list[@]}))]}"
  done
}

read -r -a arm_list <<< "$ARMS"
N=${#arm_list[@]}

echo "===== matrix start $(stamp)"
echo "===== rates: ${RATES}"
echo "===== arms: ${ARMS} (${N}), rounds: ${ROUNDS}, cells: ${ITERATIONS}s + ${WARMUP} warmup at ${WARMUP_RATE}, payload ${MESSAGE_LENGTH}B"
echo "===== then ${CONFIRM_RATES} x ${CONFIRM_ARMS} at ${CONFIRM_ITERATIONS}s"
echo "===== csv: ${CSV}"
[[ -f "$CSV" ]] || echo "rate,arm,round,rc,samples,p50_us,p99_us,max_us,warnings,disk_mb_s,start" > "$CSV"

# ---- discard: fixed, not conditional --------------------------------------
first_rate=${RATES%% *}
for ((d = 1; d <= DISCARD_CELLS; d++))
do
  note "discard ${d}/${DISCARD_CELLS} at ${first_rate} (not recorded)"
  run_cell "$first_rate" "$DISCARD_ARM" 0 "$ITERATIONS" 0
done

# ---- the matrix -----------------------------------------------------------
i=0
for rate in $RATES
do
  for ((round = 1; round <= ROUNDS; round++))
  do
    for arm in $(order_for "$round" "$i")
    do
      if already_done "$rate" "$arm" "$round"
      then
        note "skip ${rate} ${arm} r${round} (in csv)"
        continue
      fi
      run_cell "$rate" "$arm" "$round" "$ITERATIONS" 1
    done
  done
  i=$((i + 1))
done

# ---- the 60 s confirmation ------------------------------------------------
note "confirmation pass: ${CONFIRM_ITERATIONS}s cells"
for rate in $CONFIRM_RATES
do
  for arm in $CONFIRM_ARMS
  do
    if already_done "$rate" "$arm" "60"
    then
      note "skip ${rate} ${arm} confirm (in csv)"
      continue
    fi
    run_cell "$rate" "$arm" 60 "$CONFIRM_ITERATIONS" 1
  done
done

cleanup
echo "===== matrix done $(stamp)"
echo
echo "===== table ====="
column -s, -t < "$CSV" 2>/dev/null | sed 's/^/  /' || cat "$CSV"
tar -czf "$ROOT/results-2026-11-27-matrix.tgz" -C "$ROOT" results/matrix logs
echo "package: $ROOT/results-2026-11-27-matrix.tgz"
