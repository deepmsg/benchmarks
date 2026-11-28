#!/usr/bin/env bash
##
## Session gate (run on ctrl, after init and deploy, before any reading).
##
##   bash gate.sh            # exit 0 = this boot is usable, 1 = stop here
##
## Two phases, ~90 s:
##
##   1. the network — data-plane RTT between the client and each member and
##      member-to-member, the data NIC's IRQs, and rmem_max, because `init`
##      is not persistent and a half-run init is the cheapest thing to miss;
##   2. the calibration cell — `1M x 10 s`, ref arm, 32 B. On 2026-11-27 this
##      cell booked 10M/10M at 262-421 us on three sessions and 6.5-7.5M at
##      1.6-2.2 s on a fourth; the machines are Spot and a session's capacity
##      belongs to its host, so nothing else is worth measuring until this
##      cell says which kind of session this is.
##
## The result is appended to $ROOT/logs/session-baseline.txt, one line per
## boot. Quote it at the top of any report written from this session.
##
## If the gate fails, the useful move is to stop the instances and start them
## again — a different host is the only thing that can fix a slow one.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
BENCH=/opt/deepmsg-test/bench-1.54.2/scripts/aeron/remote-cluster-benchmarks
GATE_P50_US=${GATE_P50_US:-500}
GATE_RATE=${GATE_RATE:-1000K}
GATE_ITERS=${GATE_ITERS:-10}
GATE_RTT_US=${GATE_RTT_US:-250}
DATA_IF=${DATA_IF:-eth1}

cd "$ROOT" || exit 1
# The Java reference arm's env. C6_ENV overrides (e.g. a Rust-arm env file).
# shellcheck disable=SC1090
source "${C6_ENV:-$ROOT/c6.env}"

mkdir -p "$ROOT/logs"
FAILED=0
note() { echo "--- $*"; }
nodes() { local n v; for ((n = 0; n < CLUSTER_SIZE; n++)); do v=SSH_CLUSTER_NODE${n}; echo "${!v}"; done; }
sshx() { local h=$1; shift; ssh -i "$SSH_KEY_FILE" -o BatchMode=yes "root@${h}" "$@"; }
LEADER=$(nodes | head -1); CLIENT=$SSH_CLIENT_NODE

echo "===== gate $(date '+%F %T')  uptime=$(sshx "$LEADER" 'cut -d. -f1 /proc/uptime')s"

# ---- 1. the network --------------------------------------------------------
avg_rtt()
{
  # avg RTT in us, or empty
  sshx "$1" "ping -I ${DATA_IF} -c 20 -i 0.2 -q $2 2>/dev/null | tail -1" |
    sed -nE 's#.*rtt min/avg/max/mdev = [0-9.]+/([0-9.]+)/.*#\1#p' |
    awk '{printf "%d", $1 * 1000}'
}

check_rtt()
{
  local from=$1 to=$2 label=$3 us
  us=$(avg_rtt "${from}" "${to}")
  if [[ -z "${us}" ]]
  then
    echo "  ${label}: NO ROUTE"; FAILED=1
  elif (( us > GATE_RTT_US ))
  then
    echo "  ${label}: ${us} us  > ${GATE_RTT_US}"; FAILED=1
  else
    echo "  ${label}: ${us} us"
  fi
}

note "data-plane RTT (${DATA_IF})"
# The members' data IPs come from CLUSTER_MEMBERS: id,ingress,consensus,...
get_member_ip() { echo "${CLUSTER_MEMBERS}" | tr '|' '\n' | awk -F, -v id="$1" '$1==id {split($2,a,":"); print a[1]}'; }
client_ip=$(sshx "$CLIENT" "ip -4 -br addr show ${DATA_IF} | awk '{print \$3}' | cut -d/ -f1" | head -1)
for ((n = 0; n < CLUSTER_SIZE; n++))
do
  check_rtt "$CLIENT" "$(get_member_ip "$n")" "n4 -> member$n"
done
[[ "${CLUSTER_SIZE}" -ge 2 ]] && check_rtt "$(nodes | sed -n 1p)" "$(get_member_ip 1)" "member0 -> member1"

note "data NIC IRQs on the leader (want 12-15)"
irq=$(sshx "$LEADER" "for i in \$(grep -i virtio /proc/interrupts | awk -F: '{print \$1}'); do cat /proc/irq/\$i/smp_affinity_list; done | sort -u | tr '\n' ' '" 2>/dev/null)
echo "  ${irq:-<none>}"

note "rmem_max"
for h in "$LEADER" "$CLIENT"
do
  printf '  %-12s %s\n' "$h" "$(sshx "$h" 'sysctl -n net.core.rmem_max')"
done

# ---- 2. the calibration cell ----------------------------------------------
note "calibration: ${GATE_RATE} x ${GATE_ITERS} s, ref arm, 32 B"
for ip in $(nodes) "$CLIENT"
do
  sshx "$ip" '
    pkill -TERM -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
    pkill -TERM -x aeronmd 2>/dev/null; pkill -TERM -f "[i]o.aeron" 2>/dev/null; sleep 2
    pkill -KILL -f "[d]eepmsg-(driver|archive|cluster-node|clustered-service-container)" 2>/dev/null
    pkill -KILL -x aeronmd 2>/dev/null; pkill -KILL -f "[i]o.aeron" 2>/dev/null
    rm -rf /dev/shm/aeron /data/p3a/cluster /data/p3a/archive; true' || true
done
mkdir -p "$ROOT/results/gate"
BENCH_DOWNLOAD_DIR="$ROOT/results/gate" RUNS=1 ITERATIONS="$GATE_ITERS" WARMUP_ITERATIONS=5 \
  MESSAGE_RATE="$GATE_RATE" WARMUP_MESSAGE_RATE=25K MESSAGE_LENGTH=32 BURST_SIZE=1 \
  timeout 420 "$BENCH" --client-drivers java --server-drivers java --server-impl java \
    --server-driver-mode external --file-sync-level 0 --mtu 1408 \
    > "$ROOT/logs/gate.log" 2>&1
rc=$?
samples=$(grep -aE "Total count" "$ROOT/logs/gate.log" | tail -1 | sed -E 's/.*= *([0-9]+).*/\1/')
p50=$(awk '/^Histogram \[/{n=1} n && / 0\.500000000000 /{print $1; exit}' "$ROOT/logs/gate.log")
target=$(( GATE_ITERS * 1000000 ))
printf '  rc=%s samples=%s/%s p50=%s us\n' "$rc" "${samples:-?}" "${target}" "${p50:-?}"
(( rc == 0 )) || FAILED=1
[[ "${samples:-0}" == "${target}" ]] || { echo "  booked short"; FAILED=1; }
awk -v p="${p50:-999999}" -v m="${GATE_P50_US}" 'BEGIN{exit !(p <= m)}' || {
  echo "  p50 > ${GATE_P50_US} us"; FAILED=1; }

# ---- the session line ------------------------------------------------------
line="$(date '+%F %T') uptime=$(sshx "$LEADER" 'cut -d. -f1 /proc/uptime')s samples=${samples:-0}/${target} p50_us=${p50:-?} rtt_n4_m0=$(avg_rtt "$CLIENT" "$(get_member_ip 0)") verdict=$([[ $FAILED == 0 ]] && echo PASS || echo FAIL)"
echo "${line}" >> "$ROOT/logs/session-baseline.txt"
echo
echo "===== session baseline: ${line}"

if (( FAILED != 0 ))
then
  echo "===== GATE FAILED — do not start a batch on this boot; restart the instances instead"
  exit 1
fi
echo "===== GATE PASSED"
