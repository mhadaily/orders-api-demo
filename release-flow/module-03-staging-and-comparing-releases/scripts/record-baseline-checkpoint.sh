#!/usr/bin/env bash
#
# record-baseline-checkpoint.sh - writes ONLY the `baseline-confirmed` checkpoint into the release
# record, from a REAL baseline observation. No Azure call, no network, no deployment.
#
# WHEN: right after the baseline was really observed (runbook beat 2.1 guarded block, or
# 20-confirm-baseline.sh) and BEFORE any candidate deployment. Beat 3.2 / script 21 then refuse to
# stage the candidate until this checkpoint is in the record (the candidate-stage gate).
#
# UTC source (never invented, never typed): $BASELINE_UTC from the beat 2.1 block, or
# evidence/baseline-confirmed.utc written by script 20. Both set but different: refuses.
#   manual :  BASELINE_UTC="${BASELINE_UTC:-}" bash scripts/record-baseline-checkpoint.sh
#   script :  bash scripts/record-baseline-checkpoint.sh      (reads evidence/baseline-confirmed.utc)
#
# Refuses, changing nothing, when: the pre-baseline gate fails (approved policy hash not recorded);
# the UTC is missing, malformed or in the future; baseline-confirmed is ALREADY filled (completed
# evidence is never overwritten: preserve the record and start a new one); any later checkpoint is
# filled; or the candidate-stage gate (--pre-stage, incl. Module 4's ordinary gate, which needs
# approved_utc <= this UTC) does not accept the result. The record is changed only after the result
# was validated on a temporary copy; a backup of the previous record is kept next to it.
# RELEASE_RECORD=<path> selects another record. Values written: productionMarker orders-baseline,
# stagingMarker not-checked.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
need_cmds python3
[ "$#" -eq 0 ] || die "usage: record-baseline-checkpoint.sh (no arguments; UTC comes from \$BASELINE_UTC or evidence/baseline-confirmed.utc)" 2
REC="$(record_path)"
run_pre_baseline_gate "the baseline checkpoint was not recorded: the approved policy hash (or another pre-baseline prerequisite) is missing from the record"

from_env="${BASELINE_UTC:-}"; from_file=""
[ -f evidence/baseline-confirmed.utc ] && from_file="$(tr -d '\r\n ' < evidence/baseline-confirmed.utc)"
if [ -n "$from_env" ] && [ -n "$from_file" ] && [ "$from_env" != "$from_file" ]; then
  die "BASELINE_UTC ($from_env) differs from evidence/baseline-confirmed.utc ($from_file). Two different observations: use one, delete nothing, and re-observe if unsure. Nothing was recorded." 1
fi
U="${from_env:-$from_file}"
[ -n "$U" ] || die "no baseline observation time. Run the beat 2.1 block (sets BASELINE_UTC) or scripts/20-confirm-baseline.sh first; this script never invents or accepts a hand-typed time. Nothing was recorded." 1
[[ "$U" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || die "baseline UTC '$U' is not YYYY-MM-DDTHH:MM:SSZ. Nothing was recorded." 1
NOW="$(utc)"
[[ "$U" > "$NOW" ]] && die "baseline UTC $U is later than now ($NOW). Nothing was recorded." 1

TMP="$REC.tmp-baseline.$$"
trap 'rm -f "$TMP"' EXIT
python3 - "$REC" "$TMP" "$U" <<'PY' || exit 1
import json, sys
src, dst, u = sys.argv[1:]
r = json.load(open(src))
cps = r["releaseFlow"]["checkpoints"]
if [c.get("id") for c in cps][0] != "baseline-confirmed":
    sys.exit("REFUSED: checkpoint list does not start with baseline-confirmed. Nothing was recorded.")
for c in cps:
    if c.get("utc") or c.get("productionMarker") or c.get("stagingMarker"):
        sys.exit("REFUSED: checkpoint %s is already filled. Completed evidence is never overwritten: preserve this record and start a NEW one. Nothing was recorded." % c.get("id"))
b = cps[0]
b.update(utc=u, productionMarker="orders-baseline", stagingMarker="not-checked")
if not b.get("evidence"):
    b["evidence"] = "production reported orders-baseline with HTTP 200 and matching baseline file fingerprints (app self-report; not attestation)"
json.dump(r, open(dst, "w"), indent=2); open(dst, "a").write("\n")
PY
# Validate the RESULT on the temporary copy BEFORE touching the real record.
RELEASE_RECORD="$TMP" bash "$MODULE_ROOT/scripts/05-policy-gate.sh" --pre-stage \
  || die "the candidate-stage gate does not accept this baseline checkpoint (see the POLICY GATE line above). The record was NOT changed." 1
BAK="$REC.bak-before-baseline-$(printf '%s' "$NOW" | tr -d ':-')"
cp -p "$REC" "$BAK"
mv "$TMP" "$REC"; trap - EXIT
printf 'RECORDED baseline-confirmed utc=%s productionMarker=orders-baseline stagingMarker=not-checked in %s\n' "$U" "$REC"
printf 'Previous record kept at %s. The candidate-stage gate accepts the record: the candidate may now be staged (beat 3.2).\n' "$BAK"
