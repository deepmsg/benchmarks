# 2026-11-27 — three-arm ceiling sweep, 1.0M–2.0M msg/s

A single session on the four c6 nodes (three members + one client), run through
the A′ seam in `scripts/aeron/cluster/`: the official Java `LoadTestRig` is the
client in every cell; only the server implementation changes.

| file | what it is |
|---|---|
| `SWEEP-2026-11-27-1M-2M.md` | the batch: design, the 33 cells, the ceilings, the two anomalies |
| `COMPARE-2026-11-27-vs-2026-11-25.md` | why this batch and the 2026-11-25 capacity round do not contradict (different media, client, payload, window) |
| `JAVA-CEILING-2026-11-27.md` | post-hoc analysis of the Java arm's ~1.43M plateau: what was ruled out, what was not |
| `PREP-2026-11-27-rust-arm.md` | the Rust arm's preparation that day: three defects and their fixes, plus the first cloud run |
| `PREP-2026-11-27-next-round.md` | what the next batch (C++ pinned vs unpinned, and the two DPDK arms) needs |
| `logs/sweep3.csv` | one row per cell: rc, booked samples, p50/p99/max, warning count |
| `logs/sweep3-<rate>-<arm>.log` | the client's own log for that cell |
| `logs/sweep3-aborted.csv` | the first attempt's two cells, kept because they are the cold-start evidence: the same 1M cell that booked 7.1M/10M at p50 1.9 s here booked 10M/10M at 268 µs four cells later |

**Read `USABILITY.md` before quoting any number here**: it says which claims
survive (the Java plateau, the Rust cell booked whole at 1.9M, the ordering)
and which do not (any absolute ceiling, any cross-session comparison).

## The shape in one table (p50 µs; the ceiling is where booking stops)

| rate | Java | C++ | Rust |
|---|---|---|---|
| 1.0M | 262 | 275 | 257 |
| 1.3M | 322 | 279 | 270 |
| 1.4M | 92,996 | 286 | 269 |
| 1.7M | 1,102,053 | 119,800 | 292 |
| 1.9M | 1,556,087 | 725,615 | 339 (19M/19M booked) |
| 2.0M | 1,614,807 | 978,321 | 316 (19.4M/20M booked) |

Sustained: Java ≈ 1.43M, C++ ≈ 1.70M, Rust ≈ 1.95M msg/s.

## Caveats that travel with these numbers

- One cell per arm per rate, rotating order. Not a paired reading; there is no
  noise floor for any single number here.
- 10 s measurement windows. The 2026-11-25 round used 30 s and recorded that
  its own 1.9–2.0M "clean" cells were bursts served from the page cache.
- **The machines are Spot, and capacity changes at every boot.** The same
  `1M x 10 s` cell measured 1.0M msg/s in the afternoon session and 0.75M in
  the evening one; a later 30 s cell at the same rate measured 0.71M. That
  withdrew an earlier reading of these numbers as a "30 s window" effect: the
  cells that failed were simply the ones run soon after a boot. Every figure
  here is relative to this session's own baseline, and a session should open
  with a calibration cell before anyone reads absolutes from it.
- The Java arm is the reference harness's shape (archive inside the node JVM,
  media driver in its own JVM); cpp and rust are four native processes. This is
  a comparison of harness shapes, not of three implementations' best forms.
- The C++ arm's media-driver threads were never pinned (see
  `PREP-2026-11-27-next-round.md` §1); its number is an unpinned one.
- Addresses are replaced: management 10.0.1.x → 192.0.2.x, data 10.42.0.x →
  198.51.100.x (RFC 5737 documentation ranges), key path → `REPLACE_ME`.

## Reproducing

`../../scripts/aeron/cluster/batch/sweep3.sh` (this branch), with an
`environments/c6.env` derived from the template. The CSV is resumable: a
(rate, arm) already in it is skipped, so an interrupted batch continues.
