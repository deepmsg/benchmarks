# Part 2 — DPDK, 60 s cells, two arms

Session: 2026-12-01, four `ecs.c9i.8xlarge` Spot machines (three members,
one client), boot 16:16, gate **PASS** `10M/10M` p50 **2,600.959 µs**
(`session-baseline.txt`). Archive on the 500 GiB AutoPL data disk (`/data`,
XFS), provisioned 30k IOPS, burst off; 60 s measure + 30 s warmup; 2 rounds; the
members' `eth1` bound to vfio; the Java `ref` arm cannot run while bound;
`DISCARD_ARM=cpp`.

The `cpp` (C++ media driver, 11-30 P0/TSC) and `rust` (Rust media driver) arms
ran the same matrix. p50 is µs, r1 / r2. The clean ceiling is the last rate at
which both rounds booked the stream with `warnings=0` and the latency stayed in
the RTT class; a cell that books whole but has a millisecond tail is called out
rather than folded into the ceiling.

## 32 B

| rate | cpp p50 | rust p50 | cpp p99 | rust p99 | label |
|---|---|---|---|---|---|
| 1000K | 100.5 / 99.9 | 100.5 / 100.4 | 118.7 / 118.1 | 120.4 / 120.2 | clean |
| 2000K | 103.4 / 103.7 | 106.0 / 105.4 | 135.6 / 137.1 | 141.7 / 137.9 | clean |
| 3000K | 109.1 / 109.0 | 112.8 / 113.0 | 200.4 / 195.8 | 239.1 / 216.1 | clean |
| 4000K | 115.3 / 115.9 | 125.4 / 128.4 | 274.7 / 285.2 | 413.7 / 369.9 | clean |
| 4500K | 117.5 / 118.7 | 137.9 / 134.5 | 364.3 / 409.1 | **9,945.1** / 733.2 | booked; rust r1 tail (max 38,568.0) |

Both arms book 4.5M whole (`warnings=0`), but the rust arm's first round has a
9.9 ms p99 and a 38.6 ms max, so the clean ceiling is **4M** for both arms. The
cpp arm's 4.5M p99 is 364 / 409 µs; the tail is a rust-round effect, not a
two-arm ceiling.

## 288 B

| rate | cpp p50 | rust p50 | cpp p99 | rust p99 | label |
|---|---|---|---|---|---|
| 600K | 101.0 / 102.7 | 102.0 / 101.8 | 135.9 / 135.3 | 133.0 / 134.1 | clean |
| 900K | 107.1 / 106.8 | 106.8 / 107.1 | 247.7 / 259.2 | 206.7 / 206.1 | clean |
| 1200K | 111.0 / 112.3 | 111.4 / 111.0 | 308.5 / 338.7 | 292.1 / 389.1 | clean |
| 1500K | 119.2 / 118.3 | 120.7 / 121.6 | 76,939.3 / 18,219.0 | 396,623.9 / **1,291,845.6** | booked; both arms tail |
| 2000K | 4,085,252 / 4,420,796 | 2,394,948 / 2,342,519 | 7,516,193 / 8,225,030 | 5,372,903 / 6,467,617 | back-pressure |

The clean ceiling is **1.2M**. At 1.5M both arms book whole but the leader's
p99 is 76.9 ms (r1) and 18.2 ms (r2) on cpp, and 396.6 ms (r1) and 1.291 s (r2)
on rust; the row is a long-tail, not a clean, cell. At 2M the client books only
103–109M of the 120M target with `warnings=1`; p50 is a backlog reading.

## 1024 B

| rate | cpp p50 | rust p50 | cpp p99 | rust p99 | label |
|---|---|---|---|---|---|
| 100K | 83.5 / 83.4 | 83.6 / 83.9 | 94.5 / 94.1 | 96.2 / 98.5 | clean |
| 200K | 97.2 / 97.2 | 98.0 / 98.4 | 161.3 / 170.8 | 150.4 / 151.4 | clean |
| 300K | 101.8 / 102.3 | 103.8 / 103.8 | 235.6 / 217.2 | 213.4 / 237.3 | clean |
| 400K | 108.3 / 108.4 | 109.2 / 109.3 | 363.8 / 571.4 | 361.2 / 368.6 | clean (cpp r2 max 90.1 ms outlier) |
| 500K | 2,348,810 / 1,265,631 | 2,027,946 / 1,932,526 | 3,756,000 / 3,261,071 | 4,940,890 / 4,030,726 | back-pressure |

The clean ceiling is **400K**. The 400K cpp r2 cell has a single 90.1 ms max
while its p99 stays at 571 µs; the p50 and p99 are in class, so it is not moved
to the long-tail label. At 500K the client books 27.8–28.6M of the 30M target
with `warnings=1`.

## Clean ceilings at 60 s

| arm | 32 B | 288 B | 1024 B |
|---|---|---|---|
| `cpp` | 4M | 1.2M | 400K |
| `rust` | 4M | 1.2M | 400K |

The two arms share the same clean rate at every payload; the difference is the
shape of the edge (rust's 4.5M tail, rust's 1.5M tail, cpp's one 400K max
outlier). Relative to the UDP part, the DPDK clean ceiling is about 1.3–2× the
UDP one (32 B 4M vs 2.8–3M, 288 B 1.2M vs 600–850K, 1024 B 400K vs 150–200K).

## Counters and known gaps

`Bytes received` (system counter 1) reads **0 in every DPDK cell** while the
binding's own `dpdk packets` (82), `dpdk bytes` (83) and the Aeron `rcv-pos`
move; for example 288 B 1.2M cpp r1 has `dpdk packets = 79,225,432`,
`dpdk bytes = 31,475,143,164` and `rcv-pos = 25,608,293,056`. This is a
telemetry gap in the DPDK receive binding, not a loss; it is fixed after this
round by deepmsg-cpp PR #87.

`Cluster Errors` (type 212) grows on the cpp leader in the 60 s DPDK cells too
(30,324 at 288 B 1.2M r1; 34,646 at 600K r1; 25,488 at 32 B 4M r1) and is zero
on the rust arm and on the followers. The distinct error is the leader's
transient commit-position claim (`failed to publish commit position`): the
reference retries `SEND_ATTEMPTS` and drops a transient result, while this
build counted every attempt as an error. It is fixed after this round by
deepmsg-cpp PR #86; the 60 s cells here predate the fix and their data path is unaffected
(`warnings=0`, no NAKs, no flow-control events in the clean cells).

## Files

- `logs/32B-dpdk-2arm-60s.csv`
- `logs/288B-dpdk-2arm-60s.csv`
- `logs/1024B-dpdk-2arm-60s.csv`
- Full per-cell tarballs: `results/matrix-2026-12-01.tgz` in the local backup
  (not committed; the UDP package is `analysis/cpp/records/2026-12-01-c9i/part1-60s/`).
