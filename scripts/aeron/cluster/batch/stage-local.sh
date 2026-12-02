#!/usr/bin/env bash
##
## Build the two packages the C6 one-hour window needs (run locally).
##
##   stage-local.sh [output-dir]      # default /tmp/c6-p0-pkgs
##
## Package 1 (bench-${SUFFIX}.tar.gz): the benchmark harness scripts, the 1.54.2
## jar, and the pre-seam script used for the Java A/A.
## Package 2 (bin-${SUFFIX}.tar.gz): the 1.54.2 C++ release binaries, the C++
## cluster tool, and the Rust `cnc-dump` (a read-only tool; the Rust arm
## itself is NOT in this window).
##
## The script refuses to build a package from a jar whose sha256 is not the
## one P3a measured (`3bb8f340…`), and it prints the scp command to run once
## the ctrl public IP is known.

set -euo pipefail

BENCH=/home/gavin/data/trader/benchmarks-deepmsg
CPP=/home/gavin/data/trader/deepmsg-cpp
# DPDK staging reuses this script: a different build tree and a different
# package name, so the UDP baseline packages are never overwritten
# (2026-11-28).
CPP_BUILD=${CPP_BUILD:-${CPP}/build/release}
SUFFIX=${SUFFIX:-1.54.2}
RUST=/home/gavin/data/trader/deepmsg
OUT=${1:-/tmp/c6-p0-pkgs}
EXPECT_JAR_SHA=3bb8f340b80547f71dd876539e44a80fad82aa35b92acc5fdbac1cee025ed8b6
OLD_SCRIPT_COMMIT=61a891d

die() { echo "stage-local: $*" >&2; exit 1; }

jar="${BENCH}/benchmarks-all/build/libs/benchmarks.jar"
[[ -f "${jar}" ]] || die "no benchmark jar at ${jar}"
got=$(sha256sum "${jar}" | awk '{print $1}')
[[ "${got}" == "${EXPECT_JAR_SHA}" ]] || die "jar sha256 ${got} != ${EXPECT_JAR_SHA}"

for bin in \
  "${CPP_BUILD}/apps/deepmsg-cluster-node/deepmsg-cluster-node" \
  "${CPP_BUILD}/apps/deepmsg-clustered-service-container/deepmsg-clustered-service-container" \
  "${CPP_BUILD}/apps/deepmsg-media-driver/deepmsg-media-driver" \
  "${CPP_BUILD}/apps/deepmsg-archive-server/deepmsg-archive-server" \
  "${CPP_BUILD}/apps/deepmsg-consensus-module/deepmsg-consensus-module" \
  "${CPP_BUILD}/tools/cluster-tool/cluster-tool" \
  "${RUST}/target/release/cnc-dump"
do
  [[ -x "${bin}" ]] || die "missing executable ${bin}"
done

# Only this script's own outputs: `rm -rf "${OUT}"` also took the Rust package
# `stage-rust.sh` writes into the same directory (2026-11-27), so restaging the
# harness silently left the next window one package short.
rm -rf "${OUT}/bench" "${OUT}/bin" "${OUT}/bench-${SUFFIX}.tar.gz" "${OUT}/bin-${SUFFIX}.tar.gz"
mkdir -p "${OUT}/bench/scripts" "${OUT}/bench/benchmarks-all/build/libs" "${OUT}/bin"

# ---- harness --------------------------------------------------------------
cp -a "${BENCH}/scripts/." "${OUT}/bench/scripts/"
rm -rf "${OUT}/bench/scripts/results"
rm -f "${OUT}/bench/scripts/aeron/benchmark.properties"
cp "${jar}" "${OUT}/bench/benchmarks-all/build/libs/benchmarks.jar"
git -C "${BENCH}" show "${OLD_SCRIPT_COMMIT}:scripts/aeron/remote-cluster-benchmarks" \
  > "${OUT}/bench/scripts/aeron/remote-cluster-benchmarks.pre-a-prime"
chmod +x "${OUT}/bench/scripts/aeron/remote-cluster-benchmarks.pre-a-prime"
find "${OUT}/bench/scripts/aeron" -maxdepth 2 -type f \
  \( -name 'remote-cluster-benchmarks*' -o -name 'cluster-node' -o -name 'cluster-client' \
     -o -name 'media-driver' -o -name 'deepmsg-*-media-driver' \) \
  -exec chmod +x {} \;
tar -czf "${OUT}/bench-${SUFFIX}.tar.gz" -C "${OUT}/bench" .

# ---- binaries -------------------------------------------------------------
cp "${CPP_BUILD}/apps/deepmsg-cluster-node/deepmsg-cluster-node" "${OUT}/bin/"
cp "${CPP_BUILD}/apps/deepmsg-clustered-service-container/deepmsg-clustered-service-container" "${OUT}/bin/"
cp "${CPP_BUILD}/apps/deepmsg-media-driver/deepmsg-media-driver" "${OUT}/bin/"
cp "${CPP_BUILD}/apps/deepmsg-archive-server/deepmsg-archive-server" "${OUT}/bin/"
cp "${CPP_BUILD}/apps/deepmsg-consensus-module/deepmsg-consensus-module" "${OUT}/bin/"
cp "${CPP_BUILD}/tools/cluster-tool/cluster-tool" "${OUT}/bin/"
cp "${RUST}/target/release/cnc-dump" "${OUT}/bin/"
chmod +x "${OUT}/bin/"*
tar -czf "${OUT}/bin-${SUFFIX}.tar.gz" -C "${OUT}/bin" .

# ---- fingerprints ---------------------------------------------------------
{
  echo "jar_sha256 ${EXPECT_JAR_SHA}"
  echo "old_script_commit ${OLD_SCRIPT_COMMIT}"
  echo "cpp_commit $(git -C "${CPP}" rev-parse HEAD)"
  echo "cpp_commit_subject $(git -C "${CPP}" log -1 --format=%s)"
  echo "bench_commit $(git -C "${BENCH}" rev-parse HEAD)"
  echo "cpp_binaries_mtime $(stat -c %y "${CPP_BUILD}/apps/deepmsg-cluster-node/deepmsg-cluster-node")"
  echo "rust_cnc_dump_commit $(git -C "${RUST}" rev-parse HEAD)"
  sha256sum "${OUT}/bench-${SUFFIX}.tar.gz" "${OUT}/bin-${SUFFIX}.tar.gz"
  sha256sum "${OUT}/bin/"*
} > "${OUT}/fingerprint.txt.new"

# Carry the Rust block `stage-rust.sh` wrote earlier in the same directory, so
# the order of the two scripts does not decide what the fingerprint says.
if [[ -f "${OUT}/fingerprint.txt" ]]
then
  grep -E '^rust_|^[0-9a-f]{64}  .*/rust-bin' "${OUT}/fingerprint.txt" \
    >> "${OUT}/fingerprint.txt.new" || true
fi
mv "${OUT}/fingerprint.txt.new" "${OUT}/fingerprint.txt"

ls -lh "${OUT}"/*.tar.gz
echo
echo "fingerprint:"
cat "${OUT}/fingerprint.txt"
echo
echo "next (after the ctrl IP is known):"
echo "  scp -i /home/gavin/data/trader/cluster-1.pem ${OUT}/*.tar.gz ${OUT}/fingerprint.txt root@CTRL_IP:/root/c6-p0-pkgs/"
