#!/usr/bin/env bash
##
## The DPDK media's cell values, shared by the cpp and rust translations.
##
## `media=udp` (the default) is the unchanged path: nothing here is read, and
## the arms differ only in their server processes. `media=dpdk` asks each
## member's driver to take the data port from the kernel; the values are still
## the cell's (written by the harness from its environment), this file only
## decides how to spell them for the two binaries.
##
##   dpdk_values     one `deepmsg.dpdk.<key>=<value>` per line
##
## The member's own address is derived from its ingress endpoint in `members`
## (the six-field string the reference also uses, field 1). That host is what
## the port answers ARP for and what decides which channels the port owns
## (`deepmsg-cpp/src/core/media/dpdk/media.cpp`, `open_media`).
##
## ★ The neighbour list is every peer plus the client, all mapped to the VPC
##   next-hop MAC (see `analysis/cpp/ecs_dpdk_agent_nov23.md`): the members'
##   ports have no kernel to ARP through. The list usually contains the
##   member's own address; it is dropped here.

media_is_dpdk()
{
  [[ "$(cell_prop media udp)" == "dpdk" ]]
}

# A channel string as the C++ arm needs it. `media=udp` returns it untouched.
# `media=dpdk` drops the `interface=<addr>` clause: the kernel no longer holds
# the port's address, and the reference driver resolves `interface=` against
# the kernel's interface table *before* any media is consulted
# (`aeron_find_interface_by_address`, `aeron_netutil.c:724`), which fails with
# `(22) Invalid argument` and takes the whole subscription with it. The Rust
# driver resolves it against the media instead (`InterfaceSource`), so its
# translation keeps the clause.
channel_for_cpp_media()
{
  local channel=${1}
  if ! media_is_dpdk
  then
    printf '%s' "${channel}"
    return 0
  fi
  [[ "${channel}" == *"?"* ]] || { printf '%s' "${channel}"; return 0; }
  local base=${channel%%\?*}
  local params=${channel#*\?}
  local entry out="" first=1
  local IFS='|'
  for entry in ${params}
  do
    [[ -z "${entry}" ]] && continue
    [[ "${entry}" == interface=* ]] && continue
    if (( first == 1 ))
    then
      out+="${entry}"
      first=0
    else
      out+="|${entry}"
    fi
  done
  unset IFS
  if [[ -n "${out}" ]]
  then
    printf '%s?%s' "${base}" "${out}"
  else
    printf '%s' "${base}"
  fi
}

# The member's host part of the ingress endpoint (`members` field 1).
dpdk_member_host()
{
  local members member_id entries entry
  members=$(require_prop members)
  member_id=$(require_prop member_id)
  IFS='|' read -ra entries <<<"${members}"
  for entry in "${entries[@]}"
  do
    local -a fields
    IFS=',' read -ra fields <<<"${entry}"
    if [[ "${fields[0]}" == "${member_id}" ]]
    then
      printf '%s' "${fields[1]%%:*}"
      return 0
    fi
  done
  return 1
}

dpdk_values()
{
  local host prefix pci eal_args ephemeral mempool neighbours gateway
  local entries entry peers=""
  host=$(dpdk_member_host) || \
    die "media=dpdk: no ingress endpoint for member $(cell_prop member_id) in '$(cell_prop members)'"
  prefix=$(cell_prop dpdk_prefix 24)
  pci=$(cell_prop dpdk_pci)
  [[ -n "${pci}" ]] || die "media=dpdk but the cell has no dpdk_pci"
  eal_args=$(cell_prop dpdk_eal_args)
  [[ -n "${eal_args}" ]] || eal_args="-a ${pci} --iova-mode=pa"
  ephemeral=$(cell_prop dpdk_ephemeral_ports 24600-24700)
  mempool=$(cell_prop dpdk_mempool_size 65535)
  neighbours=$(cell_prop dpdk_static_neighbours)
  gateway=$(cell_prop dpdk_gateway)

  printf 'deepmsg.dpdk.enabled=true\n'
  printf 'deepmsg.dpdk.port=%s\n' "${pci}"
  printf 'deepmsg.dpdk.eal.args=%s\n' "${eal_args}"
  printf 'deepmsg.dpdk.ipv4.address=%s/%s\n' "${host}" "${prefix}"
  printf 'deepmsg.dpdk.ephemeral.ports=%s\n' "${ephemeral}"
  printf 'deepmsg.dpdk.mempool.size=%s\n' "${mempool}"
  if [[ -n "${gateway}" ]]
  then
    printf 'deepmsg.dpdk.ipv4.gateway=%s\n' "${gateway}"
  fi
  if [[ -n "${neighbours}" ]]
  then
    IFS=',' read -ra entries <<<"${neighbours}"
    for entry in "${entries[@]}"
    do
      [[ -z "${entry}" ]] && continue
      [[ "${entry%%=*}" == "${host}" ]] && continue
      peers+="${peers:+,}${entry}"
    done
    if [[ -n "${peers}" ]]
    then
      printf 'deepmsg.dpdk.static.neighbours=%s\n' "${peers}"
    fi
  fi
}
