# RUN-INFO — 2026-12-01 60 s batch

The values below are the session's readings. Items the backup did not capture
are marked **not captured** rather than guessed; the environment files with the
private addresses are not committed.

## Session

| item | value |
|---|---|
| ctrl public / mgmt | redacted (the env files are not committed) |
| nodes boot time | 2026-12-01 16:16 |
| uptime at gate | 239 s |
| gate (10M×10 s, ref, 32 B) | 10,000,000/10,000,000 samples; p50 **2,600.959 µs**; **PASS** |
| RTT n4→m0 / m1 / m2, m0→m1 | n4→m0 **73 µs**; the other three not captured |
| IRQ affinities on n1–n3 | 65 data-NIC MSI IRQs on 12–15 per `00-init-nodes-nospot.sh`; not re-read in this archive |
| hugepages / rmem_max / eth1 default route | 2048 / 32M / none, per the init script; not re-read |
| `/dev/shm` size | 32G, per the init script |

## Binaries (md5)

| arm | path | md5 | source commit |
|---|---|---|---|
| `ref` (Java 1.54.2) | `/opt/deepmsg-test/bench-1.54.2` | not captured | `481d4271ad` |
| `rust-main` cluster node | `/opt/deepmsg-test/rust-bin-main191/deepmsg-cluster-node` | `10f9fe77315d17757b7436f9374a091b` | deepmsg `98f4ed0` |
| `rust-main` container | `/opt/deepmsg-test/rust-bin-main191/deepmsg-clustered-service-container` | `fe346a6b479281d0ddf28da2ea1faa86` | deepmsg `98f4ed0` |
| `rust-main` driver / archive / cnc-dump | `/opt/deepmsg-test/rust-bin-main191/` | `fa81379fde63243d9482cda196239307` / `22d7c904611182d7d34f8a9145c3b6a7` / `09feff479bb8ca4ebb002dfeb8fb2567` | deepmsg `98f4ed0` |
| `cpp-main` cluster node | `/opt/deepmsg-test/bin/deepmsg-cluster-node-main` | `ec6463b587cbdf5000f3a50540f07f55` | deepmsg-cpp `4af476e` + aeron `481d4271ad` |
| `cpp-main` container | `/opt/deepmsg-test/bin/deepmsg-clustered-service-container` | `379456dbd582b595edd32757095132ad` | deepmsg-cpp `4af476e` + aeron `481d4271ad` |
| `cpp-patch` cluster node | `/opt/deepmsg-test/bin/deepmsg-cluster-node-patch` | `87c12c9ea9cc933e296b7585923b27e0` | deepmsg-cpp `4af476e` + aeron `380d083aa7` |
| `cpp` (DPDK) | `/opt/deepmsg-test/bin-dpdk/deepmsg-cluster-node` | not captured | 11-30 P0/TSC build |
| `rust` (DPDK) | `/opt/deepmsg-test/rust-bin-dpdk/deepmsg-cluster-node` | not captured | 11-30 P0/TSC build |

## Harness / env (md5)

| file | md5 |
|---|---|
| `matrix.sh` | `f0ca8e29ae0893f50c4a098668a602fb` |
| `gate.sh` | `adcdf56811fe751e4d06c5d7f4bf27fd` |
| `dpdk.sh` | `f8c3c8801aae609d9fa6028def1accba` |
| `run-2026-12-01-60s.sh` | `b9251cc824fa86b1ef989f6baf0edbbc` |
| `disk-calibrate.sh` | `19fe5c1191b73749c48a3c661684676a` |
| `soak-cpp-dpdk.sh` | `cf899cf99eb28c208d8667dab31a1c1f` |
| `after-1000k.sh` / `after-150k.sh` / `after-dpdk-soak.sh` / `after-soak-backup.sh` | `b70531778f662a5b6f188ee42210f33a` / `3ac52a4800dfb6331c2d4b79b641ea0d` / `89636c41417a0eb1ea03c5614a8c811f` / `31749a3a34c94b64e1e6b6914b036d1c` |
| UDP env (`c6-rust.env`) | `f56f05563a08be356587eb9e31e4193e` |
| DPDK env (`c6-dpdk.env`) | `92dd90cc1645ccea7deff19944b77016` |

## Data disk

| item | value |
|---|---|
| device / model / size | 500 GiB ESSD AutoPL on n1–n3; the device name is not in this archive |
| filesystem / mount options | **XFS / noatime**; the exact `findmnt` line was not captured |
| provisioned IOPS / burst | 30,000 / **off** |
| 8 GiB direct write | not captured |
| 60 s sustained write (n1 / n2 / n3) | **819 MB/s** on all three (60 s and 180 s) |
| calibration file path | `/data/p3a/calibration/` |

The full backup is `/root/2026-12-01-60s-backup.tgz` on the ctrl and
`analysis/cpp/records/2026-12-01-c9i/2026-12-01-60s-backup.tgz` locally: 7.4 MB,
md5 `93abefe0664583a1f5ecff24cc6b72ec`, sha256
`09d0970219d4eb44f90b31eaed7a33337fdf0e852d4da2b3dbe01dc603b85042`. It is not
committed.

## Pilot (before the matrices)

| item | value |
|---|---|
| pilot cell (288B 1.2M, 1 round) | not in this archive; the matrices start at the recorded rates |
| write amplification observed | 1× (archive bytes vs the expected log rate) |

## Incidents

- **IRQ / link:** the `eth1` link bounced at 12:55 and came back at 13:08; the
  IRQ affinities were not kept across the bounce, so `00-init-nodes-nospot.sh`
  was re-run before the gate.
- **Cells stopped or rerun:** the Java arm was dropped from 32B 2000K/2800K/3000K
  and 288B 850K/900K after the 32B 1000K plateau (PREREG §4.1, three-arm CSVs);
  1024B 250K ran one round because r1 was back-pressure on all four arms; the
  Java 1024B 150K decision is in `logs/java-150k-decision.txt`.
- **Storage-limited:** none. The clean cells report the disk at the required
  rate; the top cells (288B 2M = 704 MB/s) are under the 819 MB/s calibration.
