#!/usr/bin/env bash
#
# 21-stage-candidate.sh - MUTATING (one deployment to the staging slot ONLY).
# Recording steps 3.1, 3.2, 3.3.
# Guard: refuses unless CONFIRM_MUTATION=yes. Prints target first.
# Preconditions (each stops it before any deploy):
#   - the CANDIDATE-STAGE gate passes (05-policy-gate.sh --pre-stage: approved policy hash and both
#     digests recorded, the baseline-confirmed checkpoint recorded from the real baseline
#     observation, nothing from candidate-staged on filled, Module 4's ordinary gate accepts);
#   - both zips are the course's ONE shared pair (byte-identical to Module 4's build and to the
#     digests in release-record.json);
#   - production reports orders-baseline;
#   - the staging slot is replaceable (staging_preflight in lib.sh): orders-baseline = OK;
#     already orders-candidate = STOP FOR OWNER REVIEW (exit 1, nothing deployed, no checkpoint, the
#     marker alone is not evidence that this take deployed it); unreadable/5xx or unknown content =
#     refuse, unless the owner's separate explicit authorization is typed as
#     STAGING_OVERWRITE_APPROVAL=<reference> (cannot be verified here). Production and staging are
#     re-read immediately before the deploy to narrow the stale/concurrent window (a snapshot only).
# After the deploy it verifies staging (marker orders-candidate AND the app's /release/build self-report
# equals the shared candidate manifest; bounded wait STAGE_POLL_TRIES x STAGE_POLL_SLEEP, 12 x 10 s) and
# exits 1 with no checkpoint suggestion otherwise. Script 22 then asserts readiness and the fixed order.
# A baseline staging marker is only accepted when its own report also matches the baseline manifest.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl
ART="artifacts/orders-candidate.zip"
[ -f "$ART" ] || die "$ART not found. Build the shared pair in Module 4, then run: bash scripts/use-shared-artifacts.sh" 2
run_pre_stage_gate "the candidate was not staged: the approved policy hash, both digests or the baseline-confirmed checkpoint is missing or stale"
require_shared_artifact baseline
require_shared_artifact candidate
if command -v shasum >/dev/null 2>&1; then SHA=(shasum -a 256); else SHA=(sha256sum); fi

require_confirm "deploy $ART to slot 'staging' only (production is not touched)" \
  "az webapp deploy --resource-group $RESOURCE_GROUP --name $APP_NAME --slot staging --src-path artifacts/orders-baseline.zip --type zip"
require_marker "$PRODUCTION_URL" "$BASELINE_MARKER" "production"
src=0; staging_preflight || src=$?
[ "$src" -eq 0 ] || exit 1   # 7 = candidate already served: STOP for owner review, never continue

echo "== Step 3.1 - fingerprint =="
"${SHA[@]}" "$ART"

echo "== Step 3.2 - deploy to staging =="
# Re-check right before the mutation (stale or concurrent change): production and staging again.
require_marker "$PRODUCTION_URL" "$BASELINE_MARKER" "production"
src=0; staging_preflight || src=$?
[ "$src" -eq 0 ] || exit 1   # staging changed while this ran (7 = now the candidate): stop, nothing deployed
require_runtime_ready "the candidate is staged"
printf 'deploy started %s\n' "$(utc)"
az webapp deploy --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --src-path artifacts/orders-candidate.zip --type zip
printf 'deploy finished %s\n' "$(utc)"

echo "== Step 3.2b - staging build identity (before any candidate-staged checkpoint) =="
# The deploy command returning is not proof. Staging must serve the candidate marker AND its /release/build
# self-report must equal the shared candidate manifest. Bounded wait (STAGE_POLL_TRIES x STAGE_POLL_SLEEP
# seconds, defaults 12 x 10 s, for the restart); then STOP. A self-report, not remote attestation.
tries="${STAGE_POLL_TRIES:-12}"; nap="${STAGE_POLL_SLEEP:-10}"
[[ "$tries" =~ ^[0-9]{1,3}$ ]] && [[ "$nap" =~ ^[0-9]{1,3}$ ]] || die "STAGE_POLL_TRIES and STAGE_POLL_SLEEP must be small integers (the candidate WAS deployed; verify staging by hand before anything else)" 2
i=0; why="staging marker not seen"; verified=""
while [ "$i" -lt "$tries" ]; do
  i=$((i + 1))
  got="$(curl --silent --max-time 10 "$STAGING_URL/release" 2>/dev/null | tr -d '\r\n ')" || got=""
  if [ "$got" = "$CANDIDATE_MARKER" ]; then
    if why="$(build_report_matches "$STAGING_URL" candidate staging)"; then verified=yes; break; fi
  else why="staging /release reports '${got:0:40}', not $CANDIDATE_MARKER"; fi
  [ "$i" -lt "$tries" ] && sleep "$nap"
done
[ -n "$verified" ] || die "the candidate was deployed to staging but staging did NOT verify as the shared candidate after $tries checks ($why). Do NOT record candidate-staged or staging-validated and do not expose. Stop and ask the owner; check the deployment output and app log." 1
echo "Staging reports $CANDIDATE_MARKER and its self-reported build matches the shared candidate manifest ($why; after $i check(s)): a self-report about five selected files, not remote attestation."
echo "== Step 3.3 - production unchanged? =="
curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}\n' "$PRODUCTION_URL/release"
require_marker "$PRODUCTION_URL" "$BASELINE_MARKER" "production"
printf 'CANDIDATE_STAGED_UTC=%s\n' "$(utc)"
echo "Next: bash scripts/22-validate-staging.sh (asserts marker, readiness, fixed order and build report); only after it passes record candidate-staged and staging-validated."
