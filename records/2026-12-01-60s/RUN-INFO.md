# RUN-INFO — 2026-12-01 60 s batch

Fill this in **during** the session; every number below is a live reading, not a
placeholder to be guessed later. The PREREG's claims depend on it.

## Session

| item | value |
|---|---|
| ctrl public / mgmt | |
| nodes boot time | |
| uptime at gate | |
| gate (10M×10 s, ref, 32 B) | samples / p50 µs / verdict |
| RTT n4→m0 / m1 / m2, m0→m1 | |
| IRQ affinities on n1–n3 | 65 MSI IRQs = 12–15? |
| hugepages / rmem_max / eth1 default route | |
| `/dev/shm` size | |

## Binaries (md5)

| arm | path | md5 | source commit |
|---|---|---|---|
| `ref` (Java 1.54.2) | | | `481d4271ad` |
| `rust-main` | `/opt/deepmsg-test/rust-bin-main191/` | | deepmsg `98f4ed0` |
| `cpp-main` | `/opt/deepmsg-test/bin/deepmsg-cluster-node-main` | | deepmsg-cpp `4af476e` + aeron `481d4271ad` |
| `cpp-patch` | `/opt/deepmsg-test/bin/deepmsg-cluster-node-patch` | | + aeron `380d083aa7` |
| `cpp` (DPDK) | | | |
| `rust` (DPDK) | | | |

## Harness / env (md5)

| file | md5 |
|---|---|
| `matrix.sh` | |
| `gate.sh` | |
| `dpdk.sh` | |
| `run-2026-12-01-60s.sh` | |
| `disk-calibrate.sh` | |
| UDP env (`c6-rust.env`) | |
| DPDK env (`c6-dpdk.env`) | |

## Data disk

| item | value |
|---|---|
| device / model / size | |
| filesystem / mount options | XFS / noatime (record the exact `findmnt` line) |
| provisioned IOPS / burst | 30,000 / off |
| 8 GiB direct write | MB/s |
| 60 s sustained write (n1 / n2 / n3) | MB/s |
| calibration file path | `/data/p3a/calibration/` |

## Pilot (before the matrices)

| item | value |
|---|---|
| pilot cell (288B 1.2M, 1 round) | samples / p50 / disk_mb_s / recorder max write |
| write amplification observed | 1× (archive bytes vs expected) |

## Incidents

- IRQ / hugepages / eth1 state after any link bounce:
- Cells stopped or rerun, and why:
- Any cell labelled storage-limited:
