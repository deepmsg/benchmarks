# 2026-12-01 — 60 s matrices: UDP four arms, DPDK two arms

The archive is on the data disk for every cell (never `/dev/shm`). The official
placement is kept: the media driver dir and the archive mark file on
`/dev/shm`, `aeron.cluster.dir` (small metadata) and `aeron.archive.dir` (the
heavy recordings) on `/data`.

| file | what it is |
|---|---|
| `PREREG.md` | the matrices, the labels and the analysis rules, fixed before the first cell |
| `RUN-INFO.md` | the session record: boot, gate, binaries + md5, env md5, disk calibration, node state |
| `UDP-4ARM.md` | Part 1 results, the UDP four-arm 60 s matrices |
| `DPDK.md` | Part 2 results, the DPDK two-arm 60 s matrices |
| `SOAK.md` | the 30 minute cpp DPDK soak |
| `logs/*.csv` | one row per cell, copied from the ctrl after the batch |
| `logs/boundary-cells-counters.csv` | the boundary cells' NAK / flow-control / cluster-error counters |
| `logs/soak-*.txt` | the soak summary, sampler and selected counter lines |
| `logs/<cell>-aeron-stat.txt` etc. | selected evidence for the cells that carry the conclusion |

## How to run

Sync the batch scripts from this repo to the ctrl's batch root first, and record
their md5 in `RUN-INFO.md`:

```bash
scp scripts/aeron/cluster/batch/{matrix.sh,gate.sh,dpdk.sh,run-2026-12-01-60s.sh,disk-calibrate.sh} \
  root@<ctrl>:/root/c6-cluster-bench-2026-11-27/
```

Then, on ctrl, from the batch root (`/root/c6-cluster-bench-2026-11-27`):

```bash
# one-off
TARGET_MBPS=704 bash run-2026-12-01-60s.sh calibrate

# the batch (gate + calibration + Part 1 + Part 2 + unbind)
ALLOW_GATE_FAIL=0 bash run-2026-12-01-60s.sh all

# or one part at a time
bash run-2026-12-01-60s.sh udp
DPDK_DEPLOY=1 bash run-2026-12-01-60s.sh dpdk
```

The driver is `scripts/aeron/cluster/batch/run-2026-12-01-60s.sh`; it calls
`matrix.sh`, `gate.sh`, `dpdk.sh` and `disk-calibrate.sh` from the batch root.
The CSVs land in `<root>/logs/2026-12-01-60s/` and are rerun-safe: a
(rate, arm, round) already in the CSV is skipped.

## Prerequisites

1. The four nodes are up and `00-init-nodes-nospot.sh 1 2 3 4` has run:
   65 data-NIC MSI IRQs on 12–15, hugepages 2048, `rmem_max=32M`, no default
   route on `eth1`, `/dev/shm` 32G. A `eth1` link bounce resets the IRQ
   affinities without a reboot (2026-12-01: 12:55 → 13:08) — re-run init.
2. The 500 GiB ESSD AutoPL data disk is attached to n1–n3 and mounted at
   `/data`, provisioned 30,000 IOPS, **burst off**, **formatted XFS** and mounted
   with `noatime`. Verify the device is the new 500 GiB disk (not the root
   device) before formatting:

   ```bash
   lsblk -o NAME,SIZE,TYPE,MOUNTPOINT,MODEL      # confirm the new 500G device
   mkfs.xfs -f /dev/<new-device>
   mkdir -p /data
   mount -o noatime /dev/<new-device> /data
   # persist by UUID in /etc/fstab so a restart does not lose the mount
   ```

   `disk-calibrate.sh /data` refuses a root filesystem or a non-XFS mount, and
   must report ≥704 MB/s sustained before any cell runs.
3. The six binaries are staged where the matrix arms name them:
   `/opt/deepmsg-test/bin/deepmsg-cluster-node-{main,patch}`,
   `/opt/deepmsg-test/rust-bin-main191/*`, and the DPDK pair under
   `/opt/deepmsg-test/bin-dpdk/` and `/opt/deepmsg-test/rust-bin-dpdk/`.
4. `gate.sh` has a verdict for this boot (`GATE_P50_US=3000`).

## Data

The matrix keeps the full per-cell artifacts in `<root>/results/matrix/<cell>/`
(client + node-0/1/2 tarballs). Only the CSVs and the evidence cells that carry
a conclusion go into `logs/` here; the full tarballs stay in the analysis tree
(they are not committed).

## Anomalies to look for

- A Java cell that books the stream but has p50 in the milliseconds: the
  loss-repair plateau (700K at 288 B on 2026-12-01 is the known example).
- A cell with `warnings=1` or booked < rate: back-pressure; its p50 is a
  backlog reading, not a service latency.
- A cell where `archive-recorder max write time` has a millisecond spike:
  storage-limited; report it separately.
