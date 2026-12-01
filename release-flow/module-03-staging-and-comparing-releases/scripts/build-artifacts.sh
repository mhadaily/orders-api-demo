#!/usr/bin/env bash
#
# build-artifacts.sh - LOCAL SAMPLE ONLY. Builds marker-only sample zips into
# artifacts/local-sample/ (marker only), then prints SHA-256 digests.
#
# These are NOT the course release pair and can never be deployed by this module:
# 10-seed-baseline.sh and 21-stage-candidate.sh deploy only artifacts/orders-*.zip
# that are byte-identical to Module 4's build (see scripts/use-shared-artifacts.sh).
# The course has ONE baseline and ONE candidate that travel Modules 3, 4 and 6.
# Marker-only stand-ins for the offline test suite; the real pair is built by ci/build-release-pair.sh.
# Local only: no Azure, no network. Needs bash and python3.
# Zips are reproducible (fixed timestamps, sorted entries), so the same source
# gives the same hash on every machine with the same python zip implementation
# (zlib level may differ across zlib versions: compare hashes only on the same
# machine, and record the hash you actually deploy).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }
mkdir -p artifacts/local-sample
echo "LOCAL SAMPLE - not the course release pair; output: artifacts/local-sample/"

python3 - <<'PY'
import os, zipfile
for marker in ("orders-baseline", "orders-candidate"):
    out = os.path.join("artifacts", "local-sample", marker + ".zip")
    if os.path.exists(out):
        os.remove(out)
    files = []
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for name in files:
            zi = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zi.external_attr = 0o644 << 16
            z.writestr(zi, open(os.path.join("app", name), "rb").read())
        zi = zipfile.ZipInfo("release-marker.txt", date_time=(2026, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zi.external_attr = 0o644 << 16
        z.writestr(zi, marker + "\n")
PY

if command -v shasum >/dev/null 2>&1; then
  shasum -a 256 artifacts/local-sample/orders-baseline.zip artifacts/local-sample/orders-candidate.zip
else
  sha256sum artifacts/local-sample/orders-baseline.zip artifacts/local-sample/orders-candidate.zip
fi
