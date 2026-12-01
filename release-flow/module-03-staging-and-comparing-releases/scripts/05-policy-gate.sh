#!/usr/bin/env bash
#
# 05-policy-gate.sh - READ-ONLY local gate. Contacts nothing; changes nothing.
#
#   bash scripts/05-policy-gate.sh                # FULL gate: before ANY exposure (routing rule)
#                                                 # or promotion (swap)
#   bash scripts/05-policy-gate.sh --pre-baseline # PRE-BASELINE gate: before the baseline is
#                                                 # seeded (10) or observed (20, runbook beat 2.1)
#   bash scripts/05-policy-gate.sh --pre-stage    # CANDIDATE-STAGE gate: before ANY candidate
#                                                 # deployment to staging (guard-pre-stage.sh, 21)
# RELEASE_RECORD=<path> selects another record (default: ./release-record.json in this module);
# the path actually checked is printed. Never point it at a finished run's record to start a new one.
#
# PRE-BASELINE gate: passes only when the approved policy's hash is ALREADY recorded:
#   1. release-record.json exists, policy.sha256 equals the SHA-256 of the CURRENT
#      validation-policy.md, and baselineArtifact / candidateArtifact sha256 are recorded
#      (the pair is fixed before anything is deployed);
#   2. no checkpoint from promotion-decided on is filled (stale/finished record: refuse);
#   3. Module 4's gate accepts the owner-approved '## Telemetry evidence policy' section
#      with --baseline-deploy (empty baseline-confirmed utc tolerated; approved_utc checks apply).
# It does not need any checkpoint to be filled, because the baseline is observed AFTER it.
#
# PRE-STAGE gate: the pre-baseline conditions PLUS the real baseline-confirmed checkpoint (recorded
# right after the baseline observation, BEFORE any candidate deployment; later checkpoints still
# empty), then Module 4's ORDINARY gate (the one its own candidate deploy requires: non-empty
# baseline-confirmed UTC, approved_utc no later than it).
#
# FULL gate passes only when ALL hold:
#   1. release-record.json exists and its releaseFlow is filled through
#      staging-validated (including the baseline-confirmed UTC taken at the
#      baseline observation);
#   2. releaseFlow.policy.sha256 equals the SHA-256 of the CURRENT
#      validation-policy.md (no edit after the hash was recorded);
#   3. the sibling Module 4 gate (single source of truth) accepts the policy's
#      '## Telemetry evidence policy' section against this record.
# Module 4 must sit next to this module (../module-04-defining-validation-signals).
# If it is missing the gate STOPS: restore the course distribution; nothing is exposed.
#
# This checks completeness and consistency. It cannot show that a genuine owner
# approved the section, or when: the approval record (approval_reference) is the
# owner's attestation. The gate never fills a value and never invents an approval.
# It is NOT run before containment (clear) or reset: see runbook "Normal vs emergency".
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
need_cmds python3
RECORD="${RELEASE_RECORD:-$MODULE_ROOT/release-record.json}"   # lib.sh made an override absolute
MODE=full
if [ "${1:-}" = "--pre-baseline" ]; then MODE=pre; shift; elif [ "${1:-}" = "--pre-stage" ]; then MODE=stage; shift; fi
[ "$#" -eq 0 ] || { echo "usage: 05-policy-gate.sh [--pre-baseline|--pre-stage]" >&2; exit 2; }
GATE="$MODULE_ROOT/../module-04-defining-validation-signals/scripts/05-policy-gate.sh"
stop() { printf 'POLICY GATE: STOP - %s\n' "$1" >&2; exit "${2:-1}"; }

[ -f validation-policy.md ] || stop "validation-policy.md is missing." 2
printf 'POLICY GATE (%s): record %s\n' "$MODE" "$RECORD"
if [ "$MODE" != full ]; then
  [ -f "$RECORD" ] || stop "no release record at $RECORD. Create it from the template and record policy.sha256 (after the owner approves the policy) plus both artifact digests first (runbook S4-S5). Nothing was deployed or observed." 2
else
  [ -f "$RECORD" ] || stop "no release-record.json found (checked $RECORD). Record policy.sha256 and the checkpoints (runbook S4-S5, Clip 2 beat 5) first." 2
fi
[ -f "$GATE" ] || stop "Module 4 gate not found at ../module-04-defining-validation-signals/scripts/05-policy-gate.sh. The course distribution includes Module 4; restore it. No exposure or promotion." 2
if [ "$MODE" = stage ]; then
  python3 scripts/validate_release_flow.py "$RECORD" --pre-stage --policy-file validation-policy.md \
    || stop "pre-stage record check failed: the policy hash or an artifact digest is missing or stale, the baseline-confirmed checkpoint (recorded from the real baseline observation, before any candidate deployment) is missing, or a checkpoint from candidate-staged on is already filled (do not deploy again). Nothing was deployed."
  env -u POLICY_FILE RELEASE_RECORD="$RECORD" bash "$GATE" \
    || stop "Module 4 telemetry evidence policy gate (ordinary mode, as its candidate deploy requires) did not pass. Nothing was deployed."
  echo "POLICY GATE (pre-stage): OK (policy hash, both digests and the baseline-confirmed checkpoint are recorded and Module 4's ordinary gate accepts them; the candidate may be staged. Completeness and hash consistency only; approval is the owner's attestation, not proven here)."
  exit 0
fi
if [ "$MODE" = pre ]; then
  python3 scripts/validate_release_flow.py "$RECORD" --pre-baseline --policy-file validation-policy.md \
    || stop "pre-baseline record check failed: policy.sha256 missing or not equal to the current validation-policy.md (record it after the owner approves; never retrofit), an artifact digest is missing, or the record is from a finished run. Nothing was deployed or observed."
  env -u POLICY_FILE RELEASE_RECORD="$RECORD" bash "$GATE" --baseline-deploy \
    || stop "Module 4 telemetry evidence policy gate did not pass (owner approval missing or incomplete). Nothing was deployed or observed."
  echo "POLICY GATE (pre-baseline): OK (the approved policy hash is recorded; the baseline may now be seeded or observed. Completeness and hash consistency only; approval is the owner's attestation, not proven here)."
  exit 0
fi
python3 scripts/validate_release_flow.py "$RECORD" --through staging-validated --policy-file validation-policy.md \
  || stop "release record incomplete, or policy.sha256 does not match the current validation-policy.md (never retrofit: start a new approved record)."
env -u POLICY_FILE RELEASE_RECORD="$RECORD" bash "$GATE" \
  || stop "Module 4 telemetry evidence policy gate did not pass."
echo "POLICY GATE: OK (completeness and hash consistency only; approval is the owner's attestation, not proven here)."
