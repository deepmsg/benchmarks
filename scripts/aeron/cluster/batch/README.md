# The C6 cluster batch scripts

Host-side wrappers around `scripts/aeron/remote-cluster-benchmarks` and the
launchers in `scripts/aeron/cluster/`. They are what the 2026-11-27 records in
`records/` were produced with.

| script | runs where | what it does |
|---|---|---|
| `stage-local.sh` | the build host | packs `bench-1.54.2.tar.gz` (harness + jar) and `bin-1.54.2.tar.gz` (C++ binaries + cnc-dump) into `/tmp/c6-p0-pkgs`, with a fingerprint |
| `stage-rust.sh` | the build host | packs `rust-bin-1.54.2.tar.gz`; refuses a driver whose embedded version is not 1.54.2 |
| `one-shot.sh` | ctrl | one window: connectivity, init, deploy, preflight/handshake, Java A/A, one C++ cell, collect |
| `rust-smoke.sh` | ctrl | the Rust arm end to end: init, deploy (both packages, with refusals for a stale harness or a 1.53.2 driver), preflight/handshake, N cells, collect |
| `sweep3.sh` | ctrl | the three-arm sweep: rates × arms in a rotating order, resumable through its CSV, one discard cell first |
| `limit3.sh` | ctrl | a quick pass/fail probe above the last known ceiling (1500K / 2M / 3M) |
| `ramp.sh` | ctrl | a short ramp (25K … 1M) to locate a ceiling before a sweep |
| `diag1m.sh` | ctrl | the 2026-11-27 A/B that separated "1M is broken" from "the first cells are cold": same cell, three warmup/iteration shapes |
| `dpdk.sh` | ctrl | DPDK preparation: deploy the DPDK packages + librte, bind/unbind the members' `eth1` to `vfio-pci`, and write `c6-dpdk.env` (media, PCI, neighbours) |

## Conventions these scripts keep

- **No addresses in the scripts.** Hosts come from the batch environment
  (`SSH_CLUSTER_NODE0..N`, `SSH_CLIENT_NODE`, `SSH_KEY_FILE`), which lives in
  `environments/*.env` and stays out of git.
- **Clean up by command line, not by comm.** The Rust CM and container rename
  themselves to `consensus-modul` / `clustered-servi`, so `pkill -x
  deepmsg-cluster` misses them; the patterns here are `[d]eepmsg-(…)`.
- **Refuse a stale package.** A harness package without the cell-directory fix,
  or a Rust binary that does not carry 1.54.2, stops the batch before the first
  cell.
- **The first cells are cold.** Every sweep opens with a discard cell; the
  2026-11-27 records show the same 1M cell booking 7.1M/10M before the machine
  settles and 10M/10M after (see `records/2026-11-27-1m-2m/logs/sweep3-aborted.csv`).
