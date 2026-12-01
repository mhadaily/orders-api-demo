#!/usr/bin/env bash
#
# 10-seed-baseline.sh - SETUP, off camera. MUTATING only when production does not already run
# the shared baseline. Run it AFTER the owner approved the policy and its hash is recorded
# (runbook S5) and BEFORE the baseline is observed (script 20 / beat 2.1).
#
# What it does, in this order:
#   1. PRE-BASELINE GATE (read-only): release record exists, policy.sha256 equals the current
#      validation-policy.md, both artifact digests recorded, owner-approved Module 4 policy section
#      complete. Otherwise STOP: nothing is deployed.
#   2. Shared-pair check (read-only): artifacts/orders-baseline.zip is byte-identical to Module 4's
#      build manifest AND to baselineArtifact.sha256 in the record.
#   3. Read-only look at production /release:
#        orders-baseline  -> only if production's own /release/build self-report ALSO equals the pinned
#                            shared baseline manifest (all five selected-file fingerprints): then it is a
#                            PRE-EXISTING baseline, nothing is deployed (exit 0), go to script 20. A missing,
#                            malformed or mismatched report is a STOP for owner review (exit 1); the marker
#                            alone is never accepted and nothing is replaced. The report is a self-report,
#                            not remote attestation.
#        orders-candidate -> HARD STOP (exit 1). Never deploy the baseline over the candidate here;
#                            reset with script 90 and the owner.
#        anything else    -> a NEW or UNKNOWN target. One deployment to PRODUCTION is needed, which
#                            REPLACES whatever runs there. It needs BOTH:
#                              CONFIRM_MUTATION=yes
#                              TARGET_HOLDS_NO_NEEDED_CONTENT=yes   (your attestation: this app is a
#                                disposable demo target and nothing on it must be kept; the script
#                                cannot verify this)
#   4. One `az webapp deploy` of the baseline zip to production, then a bounded wait (SEED_POLL_TRIES
#      times, SEED_POLL_SLEEP seconds apart; defaults 12 x 10 s) until /release reports
#      orders-baseline AND /release/build matches the pinned baseline manifest. It never prints BASELINE_CONFIRMED_UTC: that value only comes from script 20 /
#      beat 2.1, a separate, later, real observation.
# Needs az (signed in as you), curl, python3, and the four .env keys. Never touches the staging slot.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl python3

run_pre_baseline_gate "the baseline was not seeded: the approved policy hash (or another pre-baseline prerequisite) is missing from the record"
require_shared_artifact baseline

echo "== Read-only: what does production report now? =="
show_target
out="$(curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}' "$PRODUCTION_URL/release" 2>/dev/null)" || out=""
code="${out##*HTTP }"; body="$(printf '%s' "${out%$'\n'HTTP *}" | tr -d '\r\n ')"
[ -n "$out" ] || { code="none"; body=""; }
if [ "$code" = 200 ] && [ "$body" = "$BASELINE_MARKER" ]; then
  # The marker alone is not accepted: production's own /release/build self-report must equal the pinned
  # shared baseline manifest. Missing, malformed or mismatched = STOP (nothing is deployed or replaced).
  if ! check_build_report production baseline; then
    die "production reports the $BASELINE_MARKER marker but its build report does not match the shared baseline manifest. Stop for owner review: this script never replaces it. Nothing was deployed." 1
  fi
  echo "Production already reports $BASELINE_MARKER (HTTP 200) and its self-reported build matches the pinned baseline manifest: PRE-EXISTING baseline. Nothing was deployed."
  echo "NOTE: that is the app's self-report about five selected files, not remote attestation (dependencies, runtime and platform are not covered)."
  echo "Next: bash scripts/20-confirm-baseline.sh (the real observation; it takes the baseline-confirmed UTC)."
  exit 0
fi
if [ "$body" = "$CANDIDATE_MARKER" ]; then
  die "production already reports $CANDIDATE_MARKER. Stop: never deploy the baseline over it from this script. Reset with scripts/90-reset-slots.sh and the owner, then decide; a finished run's record must be preserved." 1
fi
printf 'Production reports %s with HTTP %s: not the baseline. This target is new or unknown.\n' "${body:-<nothing readable>}" "$code"

require_confirm "DEPLOY $(sha256_file artifacts/orders-baseline.zip | cut -c1-12)... (artifacts/orders-baseline.zip) to PRODUCTION once; this REPLACES whatever runs there" \
  "re-run this script's deploy with the same zip; or scripts/90-reset-slots.sh with the owner. Nothing here deletes the app"
if [ "${TARGET_HOLDS_NO_NEEDED_CONTENT:-}" != "yes" ]; then
  printf 'REFUSED: also set TARGET_HOLDS_NO_NEEDED_CONTENT=yes to attest that this is a disposable demo target whose current content may be replaced. The script cannot verify it. Nothing was deployed.\n' >&2
  exit 3
fi

echo "== Runtime prerequisite (read-only; both slots) =="
require_runtime_ready "the baseline is deployed"
echo "== Deploy the shared baseline to production (setup) =="
printf 'deploy started %s\n' "$(utc)"
az webapp deploy --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --src-path artifacts/orders-baseline.zip --type zip
printf 'deploy finished %s\n' "$(utc)"

tries="${SEED_POLL_TRIES:-12}"; nap="${SEED_POLL_SLEEP:-10}"
[[ "$tries" =~ ^[0-9]{1,3}$ ]] && [[ "$nap" =~ ^[0-9]{1,3}$ ]] || die "SEED_POLL_TRIES and SEED_POLL_SLEEP must be small integers" 2
i=0; why=""
while [ "$i" -lt "$tries" ]; do
  i=$((i + 1))
  got="$(curl --silent --max-time 10 "$PRODUCTION_URL/release" 2>/dev/null | tr -d '\r\n ')" || got=""
  if [ "$got" = "$BASELINE_MARKER" ]; then
    # The marker is not enough: the deployed build must also self-report the pinned baseline fingerprints.
    if why="$(build_report_matches "$PRODUCTION_URL" baseline production)"; then
      echo "Production now reports $BASELINE_MARKER and its self-reported build matches the pinned baseline manifest ($why; after $i check(s)). This is setup, NOT the recorded observation; the report is a self-report, not remote attestation."
      echo "Next: bash scripts/20-confirm-baseline.sh (separate observation; only that output gives the baseline-confirmed UTC)."
      exit 0
    fi
  fi
  [ "$i" -lt "$tries" ] && sleep "$nap"
done
die "production did not report $BASELINE_MARKER with a matching /release/build self-report after $tries checks (last build-report result: ${why:-marker not seen}). Do not loop further: read the deployment output, check the app log, and ask the owner." 1
