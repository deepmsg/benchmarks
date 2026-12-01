#!/usr/bin/env bash
##
## Keep this round on the ctrl before the three cluster nodes are released.
##
##   bash backup-2026-12-01-60s.sh
##
## Copies the run's reading and evidence to /root/2026-12-01-60s/ on ctrl:
##   logs/     the batch CSVs, matrix.out, session baseline, decisions
##   results/  every 2026-12-01 per-cell tarball (UDP + DPDK)
##   soak/     the soak OUTs and /root/soak-backup tarballs
##   envs/     the real env files (private addresses; ctrl-local, not committed)
##   harness/  matrix.sh, gate.sh, dpdk.sh, the batch driver, soak, calibrate
## and writes MANIFEST.md5 plus /root/2026-12-01-60s-backup.tgz.
##
## The archives themselves stay on the member disks: they are hundreds of GB
## and are not the reading. Pull the tarball to the analysis tree when there
## is time; the ctrl copy is the safety net before the nodes go away.

set -uo pipefail

ROOT=${ROOT:-/root/c6-cluster-bench-2026-11-27}
TAG=${TAG:-2026-12-01-60s}
DEST=${DEST:-/root/${TAG}}
BACKUP=${BACKUP:-/root/${TAG}-backup.tgz}

note() { printf '\n===== %s %s\n' "$(date '+%F %T')" "$*"; }

note "backup ${TAG} -> ${DEST}"
rm -rf "$DEST"
mkdir -p "$DEST"/{logs,results,soak,envs,harness}

cp -a "$ROOT/logs/2026-12-01-60s" "$DEST/logs/" 2>/dev/null || true
cp -a "$ROOT/logs/matrix.out" "$ROOT/logs/session-baseline.txt" "$DEST/logs/" 2>/dev/null || true

cp -a "$ROOT"/c6.env "$ROOT"/c6-rust.env "$ROOT"/c6-dpdk.env "$DEST/envs/" 2>/dev/null || true

cp -a "$ROOT"/matrix.sh "$ROOT"/gate.sh "$ROOT"/dpdk.sh \
      "$ROOT"/run-2026-12-01-60s.sh "$ROOT"/disk-calibrate.sh \
      "$ROOT"/soak-cpp-dpdk.sh "$DEST/harness/" 2>/dev/null || true
cp -a "$ROOT"/after-*.sh "$DEST/harness/" 2>/dev/null || true

# Every per-cell tarball the harness downloaded today, both UDP and DPDK.
(
  cd "$ROOT" || exit 1
  find results/matrix -maxdepth 2 -name 'aeron-cluster-2026-12-01-*' -print |
    tar czf "$DEST/results/matrix-2026-12-01.tgz" -T -
) 2>/dev/null || true

cp -a "$ROOT/results/soak/." "$DEST/soak/" 2>/dev/null || true
cp -a /root/soak-backup "$DEST/soak/" 2>/dev/null || true

(
  cd "$DEST" || exit 1
  find . -type f ! -name MANIFEST.md5 -print0 | xargs -0 md5sum > MANIFEST.md5
)

note "backup size"
du -sh "$DEST"
note "packing ${BACKUP}"
tar czf "$BACKUP" -C /root "$TAG"
ls -lh "$BACKUP"
md5sum "$BACKUP"
note "contents"
find "$DEST" -maxdepth 2 -type f | sed "s#^${DEST}/##" | sort | head -40
