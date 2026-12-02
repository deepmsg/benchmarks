# The 30 minute cpp DPDK soak

Session: 2026-12-01, boot 16:16, gate **PASS** `10M/10M` p50 **2,600.959 µs**.
The soak ran after Part 1 and Part 2:

```bash
RATE=600K SIZE=288B SECS=1800 bash soak-cpp-dpdk.sh
```

The members' `eth1` was bound to vfio and the archive was on the 500 GiB AutoPL
data disk (`/data`, XFS, 30k IOPS, burst off). The run is
`20261201-220415-288b-600K-1800s`.

## Reading

| item | value |
|---|---|
| messages | 1,080,000,000 (`600K` × 1800 s) |
| rc / warnings | 0 / 0 |
| p50 / p99 / max | **102.079 µs / 175.871 µs / 1.246 ms** |
| client NAKs / retransmits / back-pressure | 0 / 0 / 0 |
| leader `archive-recorder` total write bytes | 380,424,181,728 (380.4 GB) |
| follower `archive-recorder` total write bytes (node 1 / node 2) | 380,424,181,728 each |
| `archive-recorder` max write time | 681,218 ns (0.681 ms) |
| `receiver` max cycle time | 527,929 ns (0.528 ms) |
| `cluster container` max cycle time | 925,902 ns (0.926 ms) |
| cluster max cycle time | 3,904,325 ns (3.904 ms) |
| `Cluster election count` | 1 (no leader change) |
| leader `Cluster commit-pos` | 380,424,363,200 |
| RSS / threads | 809,224–809,544 KB / 10 |

The sampler is `sampler-n1.log`; its first and last samples are `-1` because
the node process was not running at that instant, the middle 30 minutes are the
reading above. The sampler's `archive_bytes` (the directory size) reads
380,508,307,470; the `archive-recorder` counter in the table is the bytes the
recorder itself wrote.

## Counters

The leader's counters show the data path clean: `NAKs sent/received = 0`,
`Retransmits sent = 0`, `Flow control under/over runs = 0`, `Cluster Container
Errors = 0`, the driver `Errors = 0`, and the client's `Errors = 0`,
`NAKs received = 0`, `Sender flow control limits = 0`. Both followers report
the same `Cluster commit-pos` and the same archive byte count.

Two counters needed a note:

**`Cluster Errors = 974,872`, leader only.** The followers read 0 and the
Java and rust arms read 0 in their cells. The mark-file distinct error is the
leader's transient commit-position claim (`failed to publish commit position`).
The reference retries `SEND_ATTEMPTS` and then drops the transient result; this
build tried once and reported every false claim through the counted error
handler. The value is **time/round driven, not message driven** (20,000–35,000
per 60 s cell at every payload, 974,872 over 1800 s ≈ 542 per second), so the
earlier "scales with message count" note was a correlation with duration. It
is fixed after this round by deepmsg-cpp PR #86; the data path in this soak is unaffected
(1.08B booked, p99 175.9 µs, zero retransmits).

**`Bytes received = 0`.** The DPDK receive binding did not write the receiver
byte out-param, so system counter 1 stayed at zero while the binding's own
`dpdk bytes` (83) read 547,886,046,400 (547.9 GB), `dpdk packets` (82) read
2,228,045,850 and the Aeron `rcv-pos` read 380,428,353,664. It is a telemetry
gap, not a loss; it is fixed after this round by deepmsg-cpp PR #87.

## Files

- `logs/soak-SUMMARY.txt` (the evidence summary, endpoints removed)
- `logs/soak-sampler-n1.log`
- `logs/soak-counters.txt` (the leader/follower counter lines used above)
- The full soak cell and evidence are in the local backup
  `analysis/cpp/records/2026-12-01-c9i/2026-12-01-60s-backup.tgz`, not in git.
