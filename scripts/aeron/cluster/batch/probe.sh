#!/usr/bin/env bash
##
## One-second heartbeat of the leader while one cell runs (run on the leader).
##
##   probe.sh <seconds> <out.csv>
##
## The 2026-11-27 afternoon failure is "uniformly slower, no thread stalled":
## a C++ cell held 0.74M msg/s for 30 s with every agent's max cycle under
## 4 ms. Max-cycle counters cannot see that shape, so this samples what can:
##
##   cpu_steal  the guest's %steal on the business cores (host took the CPU)
##   cpu_busy   (user+system)/(total) on the same cores (we are the CPU)
##   mhz        scaling_cur_freq mean, when the kernel exposes it
##   tx_pps     eth1 packets out (the NIC shaping candidate)
##   dirty/wb   Linux writeback watermarks in kB
##   cm_cpu     utime+stime of the consensus module process, delta per second
##   svc_cpu    same for the service container process
##
## No perf(1) dependency: everything is /proc.

set -uo pipefail

SECONDS_TO_RUN=${1:?usage: probe.sh <seconds> <out.csv>}
OUT=${2:?usage: probe.sh <seconds> <out.csv>}
DATA_IF=${DATA_IF:-eth1}
CORES=${CORES:-"1 2 6 7"}

cm_pid()  { pgrep -f "[d]eepmsg-cluster-node"        | head -1; }
svc_pid() { pgrep -f "[d]eepmsg-clustered-service"   | head -1; }

cpu_line() { awk -v want=" ${CORES} " '
  $1 ~ /^cpu[0-9]+$/ {
    id = substr($1, 4)
    if (index(want, " " id " ")) {
      user+=$2; nice+=$3; sys+=$4; idle+=$5; iowait+=$6; irq+=$7; soft=$8; steal+=$9
    }
  }
  END {
    total = user+nice+sys+idle+iowait+irq+soft+steal
    busy = user+sys+irq+soft
    printf "%d %d %d", busy, steal, total
  }' /proc/stat; }

net_tx() { awk -v i="${DATA_IF}:" '$1==i {print $10}' /proc/net/dev; }

mem() { awk '/^(Dirty|Writeback):/ {gsub(":","",$1); printf "%s ", $2}' /proc/meminfo; }

mhz() {
  local s=0 n=0 v
  for v in /sys/devices/system/cpu/cpu*/cpufreq/scaling_cur_freq
  do
    [[ -r "${v}" ]] || continue
    s=$(( s + $(cat "${v}") )); n=$(( n + 1 ))
  done
  (( n > 0 )) && echo $(( s / n / 1000 )) || echo 0
}

proc_ticks() {
  local pid=${1}
  [[ -n "${pid}" ]] || { echo 0; return; }
  awk '{print $14 + $15}' /proc/"${pid}"/task/*/stat 2>/dev/null | awk '{s+=$1} END {print s+0}'
}

prev_cm=0; prev_svc=0; prev_tx=0; prev_busy=0; prev_steal=0; prev_total=0
echo "ts,cm_cpu_pct,svc_cpu_pct,steal_pct,busy_pct,mhz,tx_pps,dirty_kb,writeback_kb" > "${OUT}"

for ((i = 0; i < SECONDS_TO_RUN; i++))
do
  sleep 1
  read -r busy steal total < <(cpu_line)
  tx=$(net_tx)
  cm=$(proc_ticks "$(cm_pid)")
  svc=$(proc_ticks "$(svc_pid)")
  dtotal=$(( total - prev_total )); (( dtotal > 0 )) || dtotal=1
  dsteal=$(( steal - prev_steal ))
  dbusy=$(( busy - prev_busy ))
  read -r dirty wb < <(mem)
  printf '%s,%d,%d,%.1f,%.1f,%d,%d,%s,%s\n' \
    "$(date +%H:%M:%S)" \
    $(( cm - prev_cm ))  \
    $(( svc - prev_svc )) \
    "$(awk -v a="${dsteal}" -v b="${dtotal}" 'BEGIN{print a*100/b}')" \
    "$(awk -v a="${dbusy}" -v b="${dtotal}" 'BEGIN{print a*100/b}')" \
    "$(mhz)" \
    $(( tx - prev_tx )) \
    "${dirty:-0}" "${wb:-0}" >> "${OUT}"
  prev_cm=$cm; prev_svc=$svc; prev_tx=$tx; prev_busy=$busy; prev_steal=$steal; prev_total=$total
done
