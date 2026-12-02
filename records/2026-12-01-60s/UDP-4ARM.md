# Part 1 — UDP, 60 s cells, four arms

Session: 2026-12-01, four `ecs.c9i.8xlarge` Spot machines (three members,
one client), boot 16:16, gate **PASS** `10M/10M` p50 **2,600.959 µs**
(`session-baseline.txt`). Archive on the 500 GiB AutoPL data disk (`/data`,
XFS), provisioned 30k IOPS, burst off; 60 s measure + 30 s warmup; 2 rounds;
sender 4/4; cpp arms `receiver.io.vector.capacity=1`; all arms `so_rcvbuf=2m`.

The Java 1.54.2, `rust-main` (#191), `cpp-main` and `cpp-patch` arms were
compared. `cpp-patch` is the raw-`recvfrom`/`sendto` fork build, not upstream.

## 32 B

| rate | cpp-patch | rust-main | cpp-main | ref (Java) |
|---|---|---|---|---|
| 501K | 130.5 / 130.0 | 123.3 / 134.5 | 125.4 / 135.2 | 148.0 / 147.2 |
| 1000K | 146.7 / 148.1 | 146.2 / 149.1 | 150.7 / 158.5 | **2,654 / 2,699** |
| 2000K (3-arm) | 163.5 / 166.4 | 164.1 / 164.4 | 167.3 / 168.2 | — |
| 2800K (3-arm) | **189.6 / 187.9** | 191.6 / 190.8 | 199.8 / 196.9 | — |
| 3000K (3-arm) | **236.7 / 222.6, full, warns=0** | 212.1 (r1 full, p99 1.87 ms) / 1.667 s (r2 95.1%, warns=1) | 256 ms / 667 ms (99.2% / 98.3%, warns=1) | — |

p50 µs, r1 / r2. Every row except 300K booked whole with `warnings=0`.
At 1000K the Java arm is a **2.65–2.70 ms repair plateau**, not a clean cell;
at 3000K only `cpp-patch` still books the stream (cpp-main and rust are the
wall). The 2000K/2800K/3000K tiers are three-arm — the Java ceiling is already
below 1M (PREREG §4.1).

## 288 B

| rate | cpp-patch | rust-main | cpp-main | ref (Java) |
|---|---|---|---|---|
| 250K | 116.9 / 113.0 | 114.1 / 113.3 | 117.8 / 115.3 | 136.1 / 117.5 |
| 600K | 155.8 / 155.9 | 157.4 / 157.8 | 164.9 / 162.3 | **180.6 / 190.8** |
| 700K | 166.8 / 168.7 | 167.2 / 165.1 | 177.0 / 175.2 | **972.6 ms / 1.715 s** (97.4% / 95.3%, warns=1) |
| 850K (3-arm) | 3,326 / 3,742 (full, warns=0) | **188.5 / 193.8** | 1.956 s / 1.279 s (93.9% / 96.1%, warns=1) | — |
| 900K (3-arm) | 2.36 s / 2.51 s (92.5% / 92.1%, warns=1) | 1.57 s / 536 ms (95.3% / 98.7%, warns=1) | 3.16 s / 3.56 s (90.0% / 88.5%, warns=1) | — |

The Java 60 s ceiling is **600K**: the 700K cells book whole but sit at ~1 s,
the same shape the 30 s cells showed as a 7–8 ms plateau. At 850K only rust is
clean; cpp-patch books the stream at a 3.3–3.7 ms plateau, cpp-main is
back-pressure. At 900K all three are back-pressure.

## 1024 B

| rate | cpp-patch | rust-main | cpp-main | ref (Java) |
|---|---|---|---|---|
| 50K | 91.4 / ? | 92.4 / 92.4 | 93.6 / 97.1 | 92.5 / 93.1 |
| 100K | 94.2 / 94.6 | 95.1 / 96.3 | 95.9 / 97.1 | 95.4 / 94.5 |
| 150K | 134.0 / 135.2 | 132.1 / 134.3 | 134.5 / 142.0 | **135.6 / 135.9** |
| 200K | 161.2 / 160.3 | 161.3 / 159.9 | 165.0 / 168.8 | **3.68 s / 3.38 s (88.4% / 89.2%, warns=1)** |
| 250K (r1 only) | 3.65 s (88.3%, warns=1) | 2.64 s (91.7%, warns=1) | 3.67 s (88.2%, warns=1) | 9.11 s (70.2%, warns=1) |

The 1024 B Java cliff is between **150K and 200K**: 150K is a clean
135.6/135.9 µs cell (both rounds), 200K books 89% at 3.4–3.7 s. The
`150K` decision was registered in `java-150k-decision.txt`. At 250K even
rust books only 91.7%, so the tier ran one round (PREREG §4.1).

## Clean ceilings at 60 s

| arm | 32 B | 288 B | 1024 B |
|---|---|---|---|
| ref (Java) | 501K (1M already a plateau) | **600K** | **150K** |
| rust-main | 2800K (3000K bimodal) | **850K** | **200K** |
| cpp-patch | **3000K** (full, p99 1.1–2.1 ms) | 700K (850K full but plateau) | **200K** |
| cpp-main | 2800K (3000K back-pressure) | 700K (850K back-pressure) | **200K** |

## What changed from the 30 s rounds

- 32 B 3000K: at 30 s all three arms were clean; at 60 s only cpp-patch books
  the stream (cpp-main and rust are the wall).
- 288 B 850K: at 30 s all three arms were clean; at 60 s only rust is clean.
- The data disk is not the limiter in those cells: the clean rust and the
  plateaued cpp-patch cells report the same device write rate (154–159 MB/s),
  and the archive is well under the 819 MB/s the disk sustained in calibration
  (60 s, O_DIRECT, on all three members).
- 60 s cells also cross the page-cache dirty thresholds; the longer window is
  the harsher test, which is why the clean ceilings move down.

## Files

- `logs/32B-udp-4arm-60s.csv`, `logs/32B-udp-3arm-high-60s.csv`
- `logs/288B-udp-4arm-60s.csv`, `logs/288B-udp-3arm-high-60s.csv`
- `logs/1024B-udp-4arm-60s.csv`
- `logs/java-150k-decision.txt`
- Full per-cell tarballs: `analysis/cpp/records/2026-12-01-c9i/part1-60s/`
  (ctrl package `part1-60s-2026-12-01.tgz`, md5 `0c45ed9cafd48c2590eee70d306f5424`).
