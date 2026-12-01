#!/usr/bin/env bash
#
# guard-pre-stage.sh - READ-ONLY, not network-free: GET <production>/release and <staging>/release;
# for a baseline marker, also GET <staging>/release/build. Last, the read-only show-target check (az account show, az webapp show,
# az webapp deployment slot list). No deployment, no mutation, no az deploy.
# Run it IMMEDIATELY before the manual staging deploy (runbook Clip 2 beat 3.2), chained with &&:
#
#   bash scripts/guard-pre-stage.sh && az webapp deploy ... --slot staging --src-path artifacts/orders-candidate.zip --type zip
#
# It re-checks, at the moment of deployment, the two things that may have changed since setup:
#   1. the CANDIDATE-STAGE policy gate (05-policy-gate.sh --pre-stage): the record exists, policy.sha256
#      equals the CURRENT validation-policy.md, both artifact digests are recorded, the
#      baseline-confirmed checkpoint (recorded from the real baseline observation, BEFORE this deploy)
#      is present, no checkpoint from candidate-staged on is filled, and Module 4's ORDINARY telemetry
#      gate (the one its own candidate deploy needs) accepts the policy;
#   2. BOTH shared artifacts (baseline AND candidate): each zip in artifacts/ is byte-identical to
#      Module 4's manifest zipSha256 and to the digest in the release record.
#   3. (LAST, after 1 and 2) production still serves exactly orders-baseline: one read-only
#      GET <PRODUCTION_URL>/release (needs RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL as in
#      script 21; curl failure, non-200 or any other body, e.g. orders-candidate, refuses);
#   4. The staging slot is in a state this deploy may replace: read-only GET of
#      <STAGING_URL>/release. orders-baseline needs a matching /release/build self-report; orders-candidate: STOP FOR OWNER REVIEW (the marker
#      alone is not evidence this take deployed it); the guard exits non-zero so nothing is deployed. Transport error or 5xx: refuse (state unknown, maybe a
#      concurrent deploy). Any other answer (404/default page of a fresh slot, 401/403, unknown body):
#      refuse; unknown content is never overwritten silently. Only the owner's SEPARATE explicit
#      authorization, typed as STAGING_OVERWRITE_APPROVAL=<reference> (not verifiable here), lets it pass.
#      The check is a snapshot: staging can still change between this guard and the deploy.
#   5. (VERY LAST, immediately before the deploy) a FRESH show-target check: the signed-in subscription
#      name, RESOURCE_GROUP/APP_NAME, your typed APPROVED_TARGET, and the production and 'staging' slot
#      hosts Azure reports versus PRODUCTION_URL and STAGING_URL. Any mismatch, unreadable host or unset
#      APPROVED_TARGET refuses (a string/host comparison, not proof of the owner's approval).
# Any failure exits non-zero, so the && chain never reaches az. Exit 0 prints PRE-STAGE GUARD: OK.
# RELEASE_RECORD=<path> selects another record, as everywhere in this module.
# The staged deploy itself is still your one action.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
need_cmds python3 curl az
[ "$#" -eq 0 ] || die "usage: guard-pre-stage.sh (no arguments)" 2
run_pre_stage_gate "deploy to staging without a passing candidate-stage gate"
require_shared_artifact baseline
require_shared_artifact candidate
load_env; validate_inputs
require_marker "$PRODUCTION_URL" "$BASELINE_MARKER" "production"
src=0; staging_preflight || src=$?
[ "$src" -eq 0 ] || exit 1
# Fresh target check immediately before the mutation (read-only az; changes nothing).
show_target
if [ -n "$TARGET_PROBLEMS" ] || [ -n "$TARGET_NOTES" ]; then
  printf 'PRE-STAGE GUARD: REFUSED: TARGET NOT CONFIRMED - %s%s Nothing was deployed.\n' "$TARGET_PROBLEMS" "$TARGET_NOTES" >&2
  exit 1
fi
require_runtime_ready "the candidate is staged"
printf 'PRE-STAGE GUARD: OK (runtime stack on both slots, policy hash, baseline-confirmed checkpoint, both shared artifacts, the production baseline marker, the staging state and the app/slot target agree; read-only HTTP and az checks, nothing was deployed) %s\n' "$(utc)"
