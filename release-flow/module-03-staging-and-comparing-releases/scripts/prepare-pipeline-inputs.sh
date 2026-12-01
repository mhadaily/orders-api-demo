#!/usr/bin/env bash
set -euo pipefail

MODULE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_ROOT="$(cd "$MODULE_ROOT/.." && pwd)"
PAIR="${PIPELINE_PAIR:?PIPELINE_PAIR must name the downloaded artifact directory}"
POLICY="${PIPELINE_POLICY:?PIPELINE_POLICY must name the downloaded policy}"
RELEASE_RECORD="${RELEASE_RECORD:?RELEASE_RECORD must name the downloaded record}"
export RELEASE_RECORD

[ -f "$PAIR/source-commit.txt" ] || { echo "Missing artifact source commit" >&2; exit 1; }
read -r expected_commit < "$PAIR/source-commit.txt"
actual_commit="$(git -C "$SOURCE_ROOT" rev-parse HEAD)"
[ "$expected_commit" = "$actual_commit" ] || {
  echo "Source commit differs from the selected build; refusing release" >&2
  exit 1
}
[ -f "$POLICY" ] && [ -f "$RELEASE_RECORD" ] || {
  echo "Policy or release record missing" >&2
  exit 1
}

for name in orders-baseline.zip orders-candidate.zip orders-baseline.files.json orders-candidate.files.json; do
  [ -f "$PAIR/$name" ] || { echo "Missing build artifact: $name" >&2; exit 1; }
done
python3 - "$PAIR" "$RELEASE_RECORD" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

pair, record = Path(sys.argv[1]), Path(sys.argv[2])
flow = json.loads(record.read_text())["releaseFlow"]
for name in ("baseline", "candidate"):
    archive = pair / ("orders-" + name + ".zip")
    manifest = json.loads((pair / ("orders-" + name + ".files.json")).read_text())
    digest = hashlib.sha256(archive.read_bytes()).hexdigest()
    if manifest.get("release") != "orders-" + name or manifest.get("zipSha256") != digest:
        sys.exit("Artifact does not match its manifest: " + name)
    if flow[name + "Artifact"]["sha256"] != digest:
        sys.exit("Artifact does not match the selected release record: " + name)
print("Both selected ZIPs match their manifests and the release record.")
PY
mkdir -p "$SOURCE_ROOT/module-04-defining-validation-signals/artifacts"
for name in orders-baseline.zip orders-candidate.zip orders-baseline.files.json orders-candidate.files.json; do
  cp "$PAIR/$name" "$SOURCE_ROOT/module-04-defining-validation-signals/artifacts/$name"
done
cp "$POLICY" "$MODULE_ROOT/validation-policy.md"
cd "$MODULE_ROOT"
bash scripts/use-shared-artifacts.sh
echo "Selected build source commit: $expected_commit"
