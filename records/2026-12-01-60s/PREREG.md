# PREREG — 2026-12-01 60 s matrices: UDP four arms, DPDK two arms

A pre-registered batch. The matrices, the clean/plateau/back-pressure labels
and the storage criteria below are fixed **before** the first cell; the results
are reported against them, not re-fitted afterwards.

## 1. Question

1. **UDP** — with every cell 60 s, where is each arm's clean ceiling, and how
   do `ref` (Java 1.54.2), `rust-main`, `cpp-main` and `cpp-patch` order?
2. **DPDK** — with every cell 60 s, where is the clean ceiling for `cpp` and
   `rust`, and how do they differ at the same payloads?

The archive is on the data disk for every cell (never `/dev/shm`). The data
disk is therefore part of the measured system; see §4.

## 2. Environment and paths (official placement)

| item | value |
|---|---|
| machines | 4× `ecs.c9i.8xlarge` Spot; n1–n3 members, n4 client |
| client | official Java `LoadTestRig` in every cell |
| `aeron.dir` (media driver) | `/dev/shm/aeron` |
| `aeron.archive.mark.file.dir` | `/dev/shm/aeron` |
| `aeron.cluster.dir` | `/data/p3a/cluster` (small: mark, `recording.log` index, `node-state.dat`) |
| `aeron.archive.dir` | `/data/p3a/archive` (heavy: log recordings, snapshots, catalog, mark) |
| archive sync | `--file-sync-level 0` (and catalog 0), as the reference's low-latency profile |
| payloads | **32 B / 288 B / 1024 B** (14 / 4 / 1 frames per datagram at 1408 MTU) |
| cell | `ITERATIONS=60`, `WARMUP=30` at 25K, `BURST_SIZE=1`, rounds=2 |
| sender | `max.messages.per.send=4`, `sender.io.vector.capacity=4` (Java ignores both; recorded) |
| receiver | `so_rcvbuf=2m`, `rcv.initial.window=2m`; cpp arms `receiver.io.vector.capacity=1` |
| pin | on (the c6 core map) |
| per cell | `rm -rf /data/p3a/{cluster,archive}; sync; drop_caches; fstrim` on all three arms |

`aeron.cluster.dir` holds only the mark, the `recording.log` index and the
node state; the Raft log bytes live in the archive recording. **The disk write
amplification is therefore 1× the archive rate, not 2×.**

## 3. Disk

| item | value |
|---|---|
| disk | 500 GiB ESSD AutoPL attached to n1–n3, mounted at `/data` |
| filesystem | **XFS** (`mkfs.xfs`, mounted with `noatime`); the batch refuses a non-XFS `/data` |
| provisioned | **30,000 IOPS** (~469 MB/s provisioned + 350 baseline ≈ **819 MB/s**) |
| burst | **off** (a burst-assisted cell is not a ceiling reading) |
| calibration | `disk-calibrate.sh /data`: 8 GiB `oflag=direct` + 60 s sustained; target **≥704 MB/s** |
| per-cell evidence | matrix `disk_mb_s`; `archive-recorder total write bytes / max write time` |

Archive write at the top rates: 288 B 2.0M = **704 MB/s**; 1024 B 500K = 544;
288 B 1.5M = 528; 32 B 4.5M = 432. The 819 MB/s provisioned ceiling covers all.
The 12 GiB dirty limit only postpones writeback (~17–38 s at these rates); it
does not lower the sustained requirement.

## 4. Matrices

### Part 1 — UDP, four arms (`ref rust-main cpp-main cpp-patch`)

| size | rates (msg/s) | ingress pps | archive/s | 60 s archive/member |
|---|---|---|---|---|
| 32 B | 501K / 1000K / 2000K / 2800K / 3000K | 36k / 71k / 143k / 200k / 214k | 48–288 MB/s | 5.8–17.3 GB |
| 288 B | 250K / 600K / 700K / 850K / 900K | 62.5k / 150k / 175k / 212.5k / 225k | 88–317 MB/s | 12.7–19.0 GB |
| 1024 B | 50K / 100K / 150K / 200K / 250K | 50k / 100k / 150k / 200k / 250k | 54–272 MB/s | 6.5–16.3 GB |

15 rates × 4 arms × 2 rounds = **120 cells** (plus one discard per size).

### Part 2 — DPDK, two arms (`cpp rust`)

| size | rates (msg/s) | ingress pps | archive/s | 60 s archive/member |
|---|---|---|---|---|
| 32 B | 1000K / 2000K / 3000K / 4000K / 4500K | 71k / 143k / 214k / 286k / 321k | 96–432 MB/s | 5.8–25.9 GB |
| 288 B | 600K / 900K / 1200K / 1500K / 2000K | 150k / 225k / 300k / 375k / 500k | 211–704 MB/s | 12.7–42.2 GB |
| 1024 B | 100K / 200K / 300K / 400K / 500K | 100k / 200k / 300k / 400k / 500k | 109–544 MB/s | 6.5–32.6 GB |

15 rates × 2 arms × 2 rounds = **60 cells** (plus one discard per size).
The members' `eth1` is bound to vfio; the Java `ref` arm cannot run while bound;
`DISCARD_ARM=cpp`; `unbind` after the batch.

## 5. Labels (fixed before the run)

- **clean**: `rc=0`, booked = rate×60, `warnings=0`, leader `NAKs sent=0`,
  loss-stat empty, p50 in the RTT class (≤~250 µs), **and** the archive kept up
  (`archive-recorder max write time` without ms-scale stalls; `disk_mb_s` at
  least the required rate).
- **repair plateau**: booked whole, `warnings=0`, p50 > 1 ms, NAK/loss non-zero.
- **back-pressure**: booked < target or `warnings>0`; p50 is a backlog reading.
- **storage-limited**: NAK=0 and flow control normal, but the recorder stalls or
  the disk misses the rate. Reported separately; never used as a media ceiling.

### 4.1 Deviations recorded during the run

The Java arm was dropped from four wall-probing tiers **after** the batch
started, because the 32 B 1M cells (both rounds) booked whole but sat at a
2.65–2.70 ms repair plateau: the ceiling was already established below 1M, and
the higher tiers could only add another back-pressure cell.

| size | rates without `ref` | CSV |
|---|---|---|
| 32 B | 2000K / 2800K / 3000K | `32B-udp-3arm-high-60s.csv` |
| 288 B | 850K / 900K | `288B-udp-3arm-high-60s.csv` |

One wall probe was shortened rather than dropped: **1024 B 250K ran one round
only**. The r1 cells booked 70–92% with `warnings=1` on all four arms (rust
91.7%, cpp-main 88.2%, cpp-patch 88.3%, ref 70.2%), so r2 could only repeat a
back-pressure cell; the tier is reported as a one-round wall probe.

Those tiers are **three-arm** (`rust-main cpp-main cpp-patch`). Every other
tier keeps all four arms. The split is in the CSV name so a reader cannot
mistake a three-arm table for a four-arm one. The three-arm Latin rotation is
the matrix's usual shift over the three names.

## 6. Analysis rules

- Two rounds, Latin rotation. A difference is reported only if both rounds have
  the same sign and the p50 delta is ≥3%; p99 needs repetition across rounds.
- Same boot only; the gate line is quoted at the top of the results. Absolute
  numbers are not compared across boots.
- The 60 s disk cells are not compared with the earlier 30 s tmpfs cells as if
  the storage path were the same; the older data is a historical anchor only.
- A Java arm in the plateau/back-pressure is a **control**, not a capacity claim.

## 7. Execution order

1. Start the nodes; run `00-init-nodes-nospot.sh 1 2 3 4`; verify IRQ 12–15,
   hugepages 2048, no default route on `eth1`, `rmem_max=32M`, `/data` on the
   new disk.
2. `GATE_P50_US=3000 bash gate.sh` (the gate uses the Java ref arm; if it fails,
   decide whether this boot is worth measuring).
3. `disk-calibrate.sh` on n1–n3 (the driver does it through ssh); pilot cell
   `288B 1.2M` and read the write amplification and the disk rate.
4. Part 1 (UDP), then Part 2 (DPDK), then `dpdk.sh unbind`.
5. Pull the CSVs and selected evidence into `records/2026-12-01-60s/logs/`.

## 8. What this batch will not claim

- No cross-boot absolute capacities.
- No p50 from a back-pressure or storage-limited cell as a service latency.
- No single-round p99 as a result.
- No statement that the archive path did not matter: it is part of every cell.
