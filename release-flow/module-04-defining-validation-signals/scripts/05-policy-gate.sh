#!/usr/bin/env bash
#
# 05-policy-gate.sh - STOP unless an owner-approved telemetry evidence policy
# exists AND is the policy whose hash was recorded before exposure.
#
# Run BEFORE scripts/20-deploy-m4-artifact.sh (exposure) and again BEFORE any
# promotion decision. Read-only: it only reads local files and contacts nothing.
#
#   bash scripts/05-policy-gate.sh                    # CANONICAL: in-file section
#   bash scripts/05-policy-gate.sh --baseline-deploy  # only the baseline deploy
#   bash scripts/05-policy-gate.sh --addendum FILE    # later, separate addendum
#
# --baseline-deploy tolerates an EMPTY baseline-confirmed utc (the baseline is
# confirmed after it is deployed); the hash and approval checks still apply.
#
# CANONICAL (in-file) mode reads the '## Telemetry evidence policy' section of
# Module 3's validation-policy.md (override the file with POLICY_FILE) and
# requires, all of them:
#   * the Module 3 release record (RELEASE_RECORD, default Module 3's
#     release-record.json) - a missing record is a STOP;
#   * the policy file's SHA-256 equals releaseFlow.policy.sha256, the hash
#     recorded BEFORE the baseline is deployed or observed (so the file was not
#     edited after it was hashed);
#   * approved_utc is no later than the baseline-confirmed checkpoint, which is
#     recorded LATER, from the real baseline observation;
#   * every field is a real value (no placeholders, no automated approver).
# Never retrofit a policy after its hash was recorded: start a new approved
# release record, or use a properly described later addendum.
#
# ADDENDUM mode (--addendum FILE, or a lone positional FILE for compatibility):
# a separate telemetry-policy.md bound by policy_sha256. It ALSO requires the
# release record: the base policy it names must equal releaseFlow.policy.sha256.
# It is NOT part of the policy hash recorded before exposure and is labelled that way in the output.
# Environment variables do not select it: a stale TELEMETRY_POLICY or a stray
# telemetry-policy.md can never replace the in-file policy (deploy and probe
# scripts accept TELEMETRY_ADDENDUM=<file>, which they pass here as --addendum).
#
# Exit 0 = complete (prints the SHA-256 of the file that carries the policy;
# record it as telemetry_policy_sha256_at_gate). Non-zero = STOP.
# This script never writes a policy and never fills in a value.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
M3="$ROOT/../module-03-staging-and-comparing-releases"
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }

ADDENDUM=""; EXTRA=()
if [ "${1:-}" = "--baseline-deploy" ]; then EXTRA=(--baseline-deploy); shift; fi
case "${1:-}" in
  --addendum)
    [ -n "${2:-}" ] || { echo "usage: 05-policy-gate.sh [--addendum FILE]" >&2; exit 2; }
    ADDENDUM="$2" ;;
  --*) echo "usage: 05-policy-gate.sh [--addendum FILE]" >&2; exit 2 ;;
  '') ;;
  *) ADDENDUM="$1" ;;
esac
# The selected record is the single source of truth: RELEASE_RECORD (absolute, or made absolute from
# the CALLER's directory), else Module 3's default. The record actually used is printed below.
if [ -n "${RELEASE_RECORD:-}" ]; then case "$RELEASE_RECORD" in /*) ;; *) RELEASE_RECORD="$PWD/$RELEASE_RECORD" ;; esac; fi
RECORD="${RELEASE_RECORD:-$M3/release-record.json}"
echo "POLICY GATE: release record $RECORD" >&2

if [ -n "$ADDENDUM" ]; then
  if [ ! -f "$ADDENDUM" ]; then
    echo "STOP: no addendum file at $ADDENDUM." >&2
    exit 2
  fi
  echo "Mode: ADDENDUM (separate file). Not part of the policy hash recorded before exposure; it did not gate any earlier exposure."
  if [ ! -f "$RECORD" ]; then
    echo "STOP: no release record at $RECORD." >&2
    echo "Even the addendum is only valid for the policy whose hash the release record froze (releaseFlow.policy.sha256). Nothing was evaluated." >&2
    exit 2
  fi
  ARGS=("$ADDENDUM" --release-record "$RECORD")
  python3 "$ROOT/scripts/validate_telemetry_policy.py" "${ARGS[@]}"
  exit $?
fi

POLICY="${POLICY_FILE:-$M3/validation-policy.md}"
if [ -f "$ROOT/telemetry-policy.md" ]; then
  echo "NOTICE: ignoring $ROOT/telemetry-policy.md; it is an addendum and is used only with --addendum." >&2
fi
if [ ! -f "$POLICY" ]; then
  echo "STOP: no validation policy at $POLICY." >&2
  echo "Module 3's validation-policy.md must exist and carry the owner-approved '## Telemetry evidence policy' section." >&2
  exit 2
fi
if [ ! -f "$RECORD" ]; then
  echo "STOP: no release record at $RECORD." >&2
  echo "The in-file policy is only valid when tied to releaseFlow.policy.sha256, recorded in the release record BEFORE the baseline is deployed or observed. Create Module 3's release record first. Nothing was evaluated." >&2
  exit 2
fi
echo "Mode: IN-FILE (canonical): '## Telemetry evidence policy' in $(basename "$POLICY"), bound to the recorded policy hash."
python3 "$ROOT/scripts/validate_telemetry_policy.py" "$POLICY" --in-file --release-record "$RECORD" ${EXTRA[@]+"${EXTRA[@]}"}
