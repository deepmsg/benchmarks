#!/usr/bin/env bash
##
## The 2026-12-01 60 s batch: UDP four arms, then DPDK two arms.
##
##   bash run-2026-12-01-60s.sh calibrate   # disk only, no cells
##   bash run-2026-12-01-60s.sh udp         # Part 1
##   bash run-2026-12-01-60s.sh dpdk        # Part 2 (binds eth1 on the members)
##   bash run-2026-12-01-60s.sh all         # gate, Part 1, Part 2, unbind
##
## Run on ctrl, from the batch root (the directory that holds matrix.sh,
## gate.sh, dpdk.sh and the env files). Every cell is 60 s measure + 30 s
## warmup, the official remote-harness defaults, and the archive is on the
## data disk at /data/p3a/archive -- never /dev/shm.
##
##   ROOT=/root/c6-cluster-bench-2026-11-27
##   C6_ENV=$ROOT/c6-rust.env          # Part 1; Rust paths + /data archive
##   DPDK_ENV=$ROOT/c6-dpdk.env        # Part 2; written by `dpdk.sh env`
##   LOGDIR=$ROOT/logs/2026-12-01-60s
##
## The CSVs are rerun-safe: (rate, arm, round) already in the CSV is skipped.
## The full per-cell artifacts stay in $ROOT/results/matrix/; only the CSVs
## and the selected evidence go to the repo's records/2026-12-01-60s/logs/.
##
## Prerequisites (see records/2026-12-01-60s/README.md):
##   - nodes up, 00-init-nodes-nospot.sh run, gate PASS (or accepted)
##   - the 500 GiB AutoPL data disk mounted at /data, provisioned 30k IOPS,
##     burst OFF, and `disk-calibrate.sh /data` green
##   - the six binaries staged in the paths the matrix arms name
##
## Part 2 binds the members' eth1 to vfio: the Java ref arm cannot run while
## bound. `unbind` is called on exit of the dpdk/all verbs.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
C6_ENV=${C6_ENV:-$ROOT/c6-rust.env}
DPDK_ENV=${DPDK_ENV:-$ROOT/c6-dpdk.env}
LOGDIR=${LOGDIR:-$ROOT/logs/2026-12-01-60s}
ROUNDS=${ROUNDS:-2}
ITERS=${ITERATIONS:-60}
WARMUP=${WARMUP:-30}
GATE_P50_US=${GATE_P50_US:-3000}
ALLOW_GATE_FAIL=${ALLOW_GATE_FAIL:-0}
DPDK_DEPLOY=${DPDK_DEPLOY:-0}
SIZES=${SIZES:-"32 288 1024"}
TARGET_MBPS=${TARGET_MBPS:-704}
SECONDS_=${SECONDS_:-60}

mkdir -p "$LOGDIR"

note() { printf '\n===== %s %s\n' "$(date '+%F %T')" "$*"; }

rates_for()
{
  case "$1" in
    32)   echo "501K 1000K 2000K 2800K 3000K" ;;
    288)  echo "250K 600K 700K 850K 900K" ;;
    1024) echo "50K 100K 150K 200K 250K" ;;
    *)    return 1 ;;
  esac
}

dpdk_rates_for()
{
  case "$1" in
    32)   echo "1000K 2000K 3000K 4000K 4500K" ;;
    288)  echo "600K 900K 1200K 1500K 2000K" ;;
    1024) echo "100K 200K 300K 400K 500K" ;;
    *)    return 1 ;;
  esac
}

# The 1024 B Java arm continues to 200K/250K only if its 150K cells are clean:
# both rounds booked whole, rc=0, no warning, p50 in the RTT class (<=500 us).
# If either round is a repair plateau or a back-pressure cell, the two wall
# tiers are run with the three issue-less arms.
java_clean_at_150k()
{
  local csv=$1
  awk -F, '
    $1 == "150K" && $2 == "ref" {
      n++
      if ($4 != 0 || $9 != 0 || $5 + 0 < 9000000 || $6 + 0 > 500) bad = 1
    }
    END { exit (n == 2 && !bad) ? 0 : 1 }
  ' "$csv"
}

md5_of() { [[ -f "$1" ]] && md5sum "$1" | awk '{print $1}' || echo missing; }

run_matrix()
{
  local size=$1 arm_list=$2 rates=$3 env=$4 csv=$5 discard_arm=$6 discard_cells=${7:-1}
  C6_ENV="$env" MESSAGE_LENGTH="$size" \
    RATES="$rates" ARMS="$arm_list" ROUNDS="$ROUNDS" \
    ITERATIONS="$ITERS" WARMUP="$WARMUP" \
    DISCARD_CELLS="$discard_cells" DISCARD_ARM="$discard_arm" CONFIRM_RATES=" " \
    CSV="$csv" \
    AERON_NETWORK_PUBLICATION_MAX_MESSAGES_PER_SEND=4 \
    AERON_SENDER_IO_VECTOR_CAPACITY=4 \
    bash "$ROOT/matrix.sh"
}

part_udp()
{
  note "Part 1: UDP four arms, 60 s, archive on /data"
  preflight "$C6_ENV"
  local size csv
  local header="rate,arm,round,rc,samples,p50_us,p99_us,max_us,warnings,disk_mb_s,start"
  for size in $SIZES
  do
    case "$size" in
      32)
        # The Java arm's 32 B ceiling sits below 1000K on every boot measured
        # (2026-12-01: 1M is already a 2.6 ms repair plateau). Above 1M only the
        # three issue-less arms run; the CSV is separate so the missing arm is
        # visible in the file name.
        csv="$LOGDIR/32B-udp-4arm-60s.csv"
        [[ -f "$csv" ]] || echo "$header" > "$csv"
        run_matrix 32 "ref rust-main cpp-main cpp-patch" "501K 1000K" "$C6_ENV" "$csv" ref 1
        csv="$LOGDIR/32B-udp-3arm-high-60s.csv"
        [[ -f "$csv" ]] || echo "$header" > "$csv"
        run_matrix 32 "rust-main cpp-main cpp-patch" "2000K 2800K 3000K" "$C6_ENV" "$csv" cpp 0
        ;;
      288)
        # 850K/900K are the C++/Rust wall; the Java arm there is a known
        # back-pressure case. Keep the Java arm on the three rates where its
        # ceiling and plateau live.
        csv="$LOGDIR/288B-udp-4arm-60s.csv"
        [[ -f "$csv" ]] || echo "$header" > "$csv"
        run_matrix 288 "ref rust-main cpp-main cpp-patch" "250K 600K 700K" "$C6_ENV" "$csv" ref 1
        csv="$LOGDIR/288B-udp-3arm-high-60s.csv"
        [[ -f "$csv" ]] || echo "$header" > "$csv"
        run_matrix 288 "rust-main cpp-main cpp-patch" "850K 900K" "$C6_ENV" "$csv" cpp 0
        ;;
      1024)
        # 1 message = 1 datagram, so the Java arm's datagram-rate ceiling
        # (~150k pps) and the C++/Rust wall (~200-250k pps) are the sides of
        # this grid. The 150K cells decide whether Java runs the two wall tiers.
        csv="$LOGDIR/1024B-udp-4arm-60s.csv"
        [[ -f "$csv" ]] || echo "$header" > "$csv"
        run_matrix 1024 "ref rust-main cpp-main cpp-patch" "50K 100K 150K" "$C6_ENV" "$csv" ref 1
        if java_clean_at_150k "$csv"
        then
          run_matrix 1024 "ref rust-main cpp-main cpp-patch" "200K 250K" "$C6_ENV" "$csv" ref 0
        else
          csv="$LOGDIR/1024B-udp-3arm-high-60s.csv"
          [[ -f "$csv" ]] || echo "$header" > "$csv"
          run_matrix 1024 "rust-main cpp-main cpp-patch" "200K 250K" "$C6_ENV" "$csv" cpp 0
        fi
        ;;
      *)
        csv="$LOGDIR/${size}B-udp-4arm-60s.csv"
        [[ -f "$csv" ]] || echo "$header" > "$csv"
        run_matrix "$size" "ref rust-main cpp-main cpp-patch" "$(rates_for "$size")" "$C6_ENV" "$csv" ref 1
        ;;
    esac
  done
}

part_dpdk()
{
  note "Part 2: DPDK two arms, 60 s, archive on /data"
  if [[ "$DPDK_DEPLOY" == "1" ]]
  then
    # deploy stages the binaries, env writes c6-dpdk.env; the preflight needs
    # the env, and bind must come after both.
    bash "$ROOT/dpdk.sh" deploy && bash "$ROOT/dpdk.sh" env || return 1
  fi
  preflight "$DPDK_ENV"
  if [[ "$DPDK_DEPLOY" == "1" ]]
  then
    bash "$ROOT/dpdk.sh" bind || return 1
  fi
  local size csv rc=0
  for size in $SIZES
  do
    csv="$LOGDIR/${size}B-dpdk-2arm-60s.csv"
    [[ -f "$csv" ]] || echo "rate,arm,round,rc,samples,p50_us,p99_us,max_us,warnings,disk_mb_s,start" > "$csv"
    run_matrix "$size" "cpp rust" "$(dpdk_rates_for "$size")" "$DPDK_ENV" "$csv" cpp || rc=$?
  done
  bash "$ROOT/dpdk.sh" unbind || true
  return $rc
}

preflight()
{
  local env=${1:-$C6_ENV}
  note "preflight: /data is a separate disk on every member, archive is not on /dev/shm"
  if grep -q '/dev/shm/p3a' "$env"
  then
    echo "$env names /dev/shm/p3a; this batch requires the data disk" >&2
    exit 1
  fi
  (
    # shellcheck disable=SC1090
    source "$env"
    local n var ip src root fstype
    for ((n = 0; n < CLUSTER_SIZE; n++))
    do
      var="SSH_CLUSTER_NODE${n}"
      ip=${!var}
      src=$(ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" \
        'findmnt -n -o SOURCE --target /data 2>/dev/null')
      root=$(ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" \
        'findmnt -n -o SOURCE --target / 2>/dev/null')
      fstype=$(ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" \
        'findmnt -n -o FSTYPE --target /data 2>/dev/null')
      if [[ -z "${src}" || "${src}" == "${root}" ]]
      then
        echo "member${n} ${ip}: /data is not a separate mount (src=${src:-none} root=${root:-?})" >&2
        exit 1
      fi
      if [[ "${fstype}" != "xfs" ]]
      then
        echo "member${n} ${ip}: /data is ${fstype:-unknown}, not XFS" >&2
        exit 1
      fi
      echo "  member${n} ${ip}: /data <- ${src} (xfs)"
    done
  ) || { echo "preflight failed" >&2; exit 1; }
}

calibrate()
{
  note "disk calibration on the members"
  local rc=0
  (
    # shellcheck disable=SC1090
    source "$C6_ENV"
    local n var ip
    for ((n = 0; n < CLUSTER_SIZE; n++))
    do
      var="SSH_CLUSTER_NODE${n}"
      ip=${!var}
      echo "##### member${n} ${ip}"
      ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${ip}" \
        "TARGET_MBPS=${TARGET_MBPS:-704} SECONDS_=${SECONDS_:-60} bash -s -- /data" \
        < "$ROOT/disk-calibrate.sh" || rc=1
    done
    exit "$rc"
  ) > "$LOGDIR/disk-calibration.txt" 2>&1
  rc=$?
  cat "$LOGDIR/disk-calibration.txt"
  return $rc
}

banner()
{
  note "batch 2026-12-01"
  printf '  root      %s\n' "$ROOT"
  printf '  sizes     %s\n' "$SIZES"
  printf '  rounds    %s\n' "$ROUNDS"
  printf '  cell      %ss + %ss warmup\n' "$ITERS" "$WARMUP"
  printf '  c6 env    %s (md5 %s)\n' "$C6_ENV" "$(md5_of "$C6_ENV")"
  printf '  dpdk env  %s (md5 %s)\n' "$DPDK_ENV" "$(md5_of "$DPDK_ENV")"
  printf '  matrix    %s (md5 %s)\n' "$ROOT/matrix.sh" "$(md5_of "$ROOT/matrix.sh")"
  printf '  archive   %s\n' "$(grep -h 'ARCHIVE_DIR' "$C6_ENV" 2>/dev/null | head -1)"
}

case "${1:-}" in
  calibrate) calibrate ;;
  udp)  banner; part_udp ;;
  dpdk) banner; part_dpdk ;;
  all)
    banner
    preflight "$C6_ENV"
    note "gate"
    if ! C6_ENV="$C6_ENV" GATE_P50_US="$GATE_P50_US" bash "$ROOT/gate.sh"
    then
      if [[ "$ALLOW_GATE_FAIL" != "1" ]]
      then
        echo "gate failed; set ALLOW_GATE_FAIL=1 to run anyway" >&2
        exit 1
      fi
      echo "gate failed but ALLOW_GATE_FAIL=1" >&2
    fi
    calibrate || { echo "disk calibration failed; not starting the batch" >&2; exit 1; }
    part_udp
    part_dpdk
    ;;
  *)
    echo "usage: $0 calibrate|udp|dpdk|all" >&2
    exit 2
    ;;
esac
