#!/usr/bin/env bash
##
## Package the Rust arm's binaries for the C6 cluster batch (local machine).
##
##   ./stage-rust.sh
##
## Produces /tmp/c6-p0-pkgs/rust-bin-${SUFFIX}.tar.gz and appends a
## `rust_*` block to /tmp/c6-p0-pkgs/fingerprint.txt.
##
## ★ The tarball unpacks into /opt/deepmsg-test/bin-rust, never into bin:
## the Rust and C++ arms both ship `deepmsg-cluster-node` and
## `deepmsg-clustered-service-container` under the same names.
##
## It refuses a binary whose embedded COMPAT_VERSION_TEXT is not 1.54.2, so a
## stale 1.53.2 build cannot be packaged by accident (it was, once: the first
## `cargo build` of the day died on a bad package name and `| tail` hid the
## exit code).

set -euo pipefail

RUST=${RUST:-/home/gavin/data/trader/deepmsg}
RUST_BUILD=${RUST_BUILD:-${RUST}/target/release}
OUT=${OUT:-/tmp/c6-p0-pkgs}
# c6-dpdk staging: a different build tree and package name (2026-11-28).
SUFFIX=${SUFFIX:-1.54.2}
WANT=1.54.2

BINARIES=(deepmsg-driver deepmsg-archive deepmsg-cluster-node
  deepmsg-clustered-service-container cnc-dump deepmsg-stat deepmsg-cluster-tool)

die() { echo "stage-rust: $*" >&2; exit 1; }

mkdir -p "${OUT}/rust-bin"
rm -rf "${OUT}/rust-bin"; mkdir -p "${OUT}/rust-bin"

missing=()
for b in "${BINARIES[@]}"
do
  [[ -x "${RUST_BUILD}/${b}" ]] || { missing+=("$b"); continue; }
  cp "${RUST_BUILD}/${b}" "${OUT}/rust-bin/${b}"
done
(( ${#missing[@]} == 0 )) || die "missing binaries under ${RUST_BUILD}: ${missing[*]}"

# The version is compiled in as "Aeron software: version=1.54.2 commit=..."
# (a substring, not a standalone string: `grep -x 1.54.2` finds nothing).
# `grep -q` here would exit early, SIGPIPE `strings`, and `pipefail` would call
# that a failure; read the count instead.
if (( $(strings "${OUT}/rust-bin/deepmsg-driver" | grep -c -- "version=${WANT} ") == 0 ))
then
  seen=$(strings "${OUT}/rust-bin/deepmsg-driver" | grep -oE 'version=[0-9]+\.[0-9]+\.[0-9]+' | sort -u | tr '\n' ' ')
  die "deepmsg-driver does not carry version=${WANT} (saw: ${seen:-none})"
fi

cat > "${OUT}/rust-bin/VERSION" <<EOF
compat_version_text ${WANT}
built_from $(git -C "${RUST}" rev-parse HEAD)
built_from_subject $(git -C "${RUST}" log -1 --format=%s)
built_at $(date -Iseconds)
EOF

tar -czf "${OUT}/rust-bin-${SUFFIX}.tar.gz" -C "${OUT}/rust-bin" .

{
  echo "rust_compat_version_text ${WANT}"
  echo "rust_commit $(git -C "${RUST}" rev-parse HEAD)"
  echo "rust_commit_subject $(git -C "${RUST}" log -1 --format=%s)"
  echo "rust_binaries_mtime $(date -r "${OUT}/rust-bin/deepmsg-driver" -Iseconds)"
  sha256sum "${OUT}/rust-bin-${SUFFIX}.tar.gz"
  for b in "${BINARIES[@]}"; do sha256sum "${OUT}/rust-bin/${b}"; done
} > "${OUT}/.rust-fingerprint"

# Replace the previous rust block rather than appending a second one.
if [[ -f "${OUT}/fingerprint.txt" ]]
then
  grep -vE '^rust_|^[0-9a-f]{64}  .*/rust-bin' "${OUT}/fingerprint.txt" \
    > "${OUT}/.fingerprint.keep" || true
  mv "${OUT}/.fingerprint.keep" "${OUT}/fingerprint.txt"
fi
cat "${OUT}/.rust-fingerprint" >> "${OUT}/fingerprint.txt"

ls -lh "${OUT}/rust-bin-${SUFFIX}.tar.gz"
echo
cat "${OUT}/.rust-fingerprint"
echo
echo "next:"
echo "  scp -i /home/gavin/data/trader/cluster-1.pem ${OUT}/rust-bin-${SUFFIX}.tar.gz ${OUT}/fingerprint.txt root@CTRL_IP:${OUT}/"
