#!/usr/bin/env bash
# Local reproducible build of orders-baseline.zip / orders-candidate.zip and
# their .files.json manifests into ./release-pair (or $1). Refuses to overwrite.
# Also writes source-commit.txt like the course pipeline's pair artifact.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="${1:-$root/release-pair}"
python3 "$root/ci/build_release_pair.py" --out "$out"
printf '%s\n' "${SOURCE_REVISION:-unrecorded-local}" > "$out/source-commit.txt"
