#!/usr/bin/env bash
##
## DPDK preparation for the three-member cluster batch (run on ctrl).
##
##   bash dpdk.sh deploy    # packages + librte onto the members (idempotent)
##   bash dpdk.sh bind      # members' eth1 -> vfio-pci (the client stays kernel)
##   bash dpdk.sh unbind    # eth1 back to virtio-pci, data IP restored
##   bash dpdk.sh status    # what the four nodes see
##   bash dpdk.sh env       # write $ROOT/c6-dpdk.env (neighbours from hw.env)
##
## `bind` takes the members' data interface away from the kernel, so the Java
## reference arm cannot run on the same nodes while it is bound: the DPDK cells
## are cpp/rust only. `unbind` restores the kernel UDP topology.
##
## The gateway MAC comes from /opt/deepmsg-test/hw.env, which `00-init` wrote
## from the VPC encounter (all peers sit behind the same next hop). If hw.env
## is missing, run `bash /root/axc/00-init-nodes-nospot.sh 1 2 3 4` first.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
PKG=${PKG:-/root/c6-p0-pkgs}
BENCH_DEST=/opt/deepmsg-test/bench-1.54.2
BIN_DEST=/opt/deepmsg-test/bin-dpdk
RUST_DEST=/opt/deepmsg-test/rust-bin-dpdk
BASE_ENV=${BASE_ENV:-$ROOT/c6-rust.env}

# shellcheck disable=SC1090
source "$ROOT/c6.env"
KEY=$SSH_KEY_FILE
SSH_OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o BatchMode=yes)

sshx() { local host=$1; shift; ssh "${SSH_OPTS[@]}" "root@$host" "$@"; }
scpx() { local host=$1; shift; scp "${SSH_OPTS[@]}" "$@" "root@$host:"; }
members() { local n v; for ((n = 0; n < CLUSTER_SIZE; n++)); do v=SSH_CLUSTER_NODE${n}; echo "${!v}"; done; }
client() { echo "$SSH_CLIENT_NODE"; }
reachable() { sshx "$1" true >/dev/null 2>&1; }

require_all_up()
{
  local h missing=0
  for h in $(members) "$(client)"
  do
    if reachable "$h"; then echo "up   $h"; else echo "DOWN $h"; missing=1; fi
  done
  (( missing == 0 )) || { echo "dpdk: a node is not reachable (Spot? not started?)" >&2; return 1; }
}

# ---- deploy ---------------------------------------------------------------
deploy_one()
{
  local host=$1 local_bench=${2:-0}
  scpx "$host" "$PKG/bench-dpdk.tar.gz" "$PKG/bin-dpdk.tar.gz" "$PKG/rust-bin-dpdk.tar.gz" || return 1
  sshx "$host" "
    set -e
    export DEBIAN_FRONTEND=noninteractive
    command -v dpdk-devbind.py >/dev/null 2>&1 || apt-get update -qq
    command -v dpdk-devbind.py >/dev/null 2>&1 || apt-get install -y -qq dpdk
    mkdir -p $BENCH_DEST $BIN_DEST $RUST_DEST
    tar -xzf ~/bench-dpdk.tar.gz -C $BENCH_DEST
    tar -xzf ~/bin-dpdk.tar.gz -C $BIN_DEST
    tar -xzf ~/rust-bin-dpdk.tar.gz -C $RUST_DEST
    chmod +x $BENCH_DEST/scripts/aeron/* $BIN_DEST/* $RUST_DEST/* 2>/dev/null || true
    chmod +x $BENCH_DEST/scripts/aeron/cluster/*/*.sh 2>/dev/null || true
    rm -f ~/bench-dpdk.tar.gz ~/bin-dpdk.tar.gz ~/rust-bin-dpdk.tar.gz
    missing=\$(ldd $BIN_DEST/deepmsg-cluster-node | awk '/not found/ {print \$1}')
    [ -z \"\$missing\" ] || { echo \"missing libs: \$missing\"; exit 1; }
    missing=\$(ldd $RUST_DEST/deepmsg-driver | awk '/not found/ {print \$1}')
    [ -z \"\$missing\" ] || { echo \"missing libs: \$missing\"; exit 1; }
    nm -a $BIN_DEST/deepmsg-cluster-node | grep -q rte_eal_init
    nm -a $RUST_DEST/deepmsg-driver | grep -q rte_eal_init
    echo \"deployed \$host\"
  "
}

do_deploy()
{
  require_all_up || return 1
  # ctrl's own harness copy is the one the controller runs.
  mkdir -p "$BENCH_DEST"
  tar -xzf "$PKG/bench-dpdk.tar.gz" -C "$BENCH_DEST"
  chmod +x "$BENCH_DEST"/scripts/aeron/* 2>/dev/null || true
  chmod +x "$BENCH_DEST"/scripts/aeron/cluster/*/*.sh 2>/dev/null || true
  local h
  for h in $(members)
  do
    deploy_one "$h" || { echo "deploy failed on $h" >&2; return 1; }
  done
}

# ---- vfio -----------------------------------------------------------------
bind_one()
{
  sshx "$1" "
    set -e
    . /opt/deepmsg-test/hw.env
    modprobe vfio || true
    modprobe vfio-pci || true
    if [ -e /sys/module/vfio/parameters/enable_unsafe_noiommu_mode ]; then
      echo 1 > /sys/module/vfio/parameters/enable_unsafe_noiommu_mode
    fi
    ip link set \$DATA_IFACE down
    dpdk-devbind.py -b vfio-pci \$DPDK_PCI
    dpdk-devbind.py -s | grep \$DPDK_PCI
  "
}

do_bind()
{
  require_all_up || return 1
  local h
  for h in $(members)
  do
    echo "bind $h"
    bind_one "$h" || return 1
  done
  echo "members on vfio; client $(client) stays on kernel UDP"
}

unbind_one()
{
  sshx "$1" "
    set -e
    . /opt/deepmsg-test/hw.env
    if dpdk-devbind.py -s 2>/dev/null | grep -q \"\$DPDK_PCI.*vfio-pci\"; then
      dpdk-devbind.py -b virtio-pci \$DPDK_PCI || true
      sleep 2
    fi
    ip link set \$DATA_IFACE up
    ip addr replace \$DATA_CIDR dev \$DATA_IFACE
    dpdk-devbind.py -s | grep \$DPDK_PCI || true
    ip -4 -br addr show \$DATA_IFACE
  "
}

do_unbind()
{
  local h
  for h in $(members)
  do
    echo "unbind $h"
    unbind_one "$h" || echo "unbind failed on $h" >&2
  done
}

# ---- status ---------------------------------------------------------------
do_status()
{
  local h
  for h in $(members)
  do
    echo "== $h"
    sshx "$h" '
      . /opt/deepmsg-test/hw.env 2>/dev/null
      echo "pci=${DPDK_PCI:-?} mac=${DPDK_MAC:-?} gw=${VPC_GW_MAC:-?}"
      dpdk-devbind.py -s 2>/dev/null | grep "${DPDK_PCI:-0000:00:06.0}" || echo "not in dpdk-devbind"
      cat /proc/meminfo | awk "/^HugePages_Total/ {print}"
      test -x /opt/deepmsg-test/bin-dpdk/deepmsg-cluster-node && echo "bin-dpdk ok" || echo "bin-dpdk MISSING"
      test -x /opt/deepmsg-test/rust-bin-dpdk/deepmsg-driver && echo "rust-bin-dpdk ok" || echo "rust-bin-dpdk MISSING"
      test -f /opt/deepmsg-test/bench-1.54.2/scripts/aeron/cluster/common/dpdk.sh && echo "harness dpdk.sh ok" || echo "harness has no dpdk.sh"
    ' || true
  done
}

# ---- env ------------------------------------------------------------------
do_env()
{
  local gw mac pci neighbours client_ip ip n v
  gw=$(sshx "$(members | head -1)" '. /opt/deepmsg-test/hw.env; echo "$VPC_GW_MAC"')
  [[ -n "$gw" ]] || { echo "dpdk: no VPC_GW_MAC in hw.env (run 00-init)" >&2; return 1; }
  client_ip=$(sed -n 's/.*interface=\([0-9.]*\).*/\1/p' <<<"${CLIENT_INGRESS_CHANNEL:-}")
  [[ -n "$client_ip" ]] || { echo "dpdk: no client IP in CLIENT_INGRESS_CHANNEL" >&2; return 1; }
  neighbours=""
  for ((n = 0; n < CLUSTER_SIZE; n++))
  do
    v=CLUSTER_MEMBERS
    ip=$(tr '|' '\n' <<<"${!v}" | sed -n "s/^${n},\([0-9.]*\):.*/\1/p")
    neighbours+="${neighbours:+,}${ip}=${gw}"
  done
  neighbours+=",${client_ip}=${gw}"

  # The members' PCI addresses usually agree; keep a per-member override
  # available if a batch ever has two card positions.
  local pci_exports=""
  for ((n = 0; n < CLUSTER_SIZE; n++))
  do
    v=SSH_CLUSTER_NODE${n}
    pci=$(sshx "${!v}" '. /opt/deepmsg-test/hw.env; echo "$DPDK_PCI"')
    [[ -n "$pci" ]] || { echo "dpdk: no DPDK_PCI in hw.env on ${!v}" >&2; return 1; }
    pci_exports+="export DEEPMSG_DPDK_PCI_${n}=${pci}"$'\n'
  done

  cat >"$ROOT/c6-dpdk.env" <<EOF
# Generated by dpdk.sh env (2026-11-28). Sources the baseline env and switches
# the media for the three members; the client is unchanged kernel UDP.
# shellcheck disable=SC1090
source ${BASE_ENV}
export DEEPMSG_MEDIA=dpdk
${pci_exports}export DEEPMSG_DPDK_PREFIX=24
export DEEPMSG_DPDK_EPHEMERAL_PORTS=24600-24700
export DEEPMSG_DPDK_MEMPOOL_SIZE=65535
export DEEPMSG_DPDK_STATIC_NEIGHBOURS="${neighbours}"
export DEEPMSG_CPP_CLUSTER_NODE=${BIN_DEST}/deepmsg-cluster-node
export DEEPMSG_CPP_CLUSTER_CONTAINER=${BIN_DEST}/deepmsg-clustered-service-container
export DEEPMSG_RUST_DRIVER=${RUST_DEST}/deepmsg-driver
export DEEPMSG_RUST_ARCHIVE=${RUST_DEST}/deepmsg-archive
export DEEPMSG_RUST_CLUSTER_NODE=${RUST_DEST}/deepmsg-cluster-node
export DEEPMSG_RUST_CONTAINER=${RUST_DEST}/deepmsg-clustered-service-container
export DEEPMSG_CNC_DUMP=${RUST_DEST}/cnc-dump
EOF
  echo "$ROOT/c6-dpdk.env"
  grep -E 'DEEPMSG_DPDK_(PCI|STATIC)|DEEPMSG_MEDIA' "$ROOT/c6-dpdk.env"
}

case "${1:-}" in
  deploy) do_deploy ;;
  bind) do_bind ;;
  unbind) do_unbind ;;
  status) do_status ;;
  env) do_env ;;
  *) echo "usage: dpdk.sh deploy|bind|unbind|status|env" >&2; exit 1 ;;
esac
