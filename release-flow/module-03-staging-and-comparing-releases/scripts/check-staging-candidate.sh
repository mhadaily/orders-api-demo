#!/usr/bin/env bash
#
# check-staging-candidate.sh - READ-ONLY assertions on the staging slot AFTER the candidate deploy
# (four GETs/one POST of the fixed validate-only order; no Azure call, nothing written).
# Passes only when ALL hold: staging /release is exactly orders-candidate with HTTP 200; /health/ready is
# exactly ready with HTTP 200; POST /orders/validate answers HTTP 200 with valid=true and
# release=orders-candidate; and /release/build equals the shared candidate manifest (the app's
# SELF-REPORT about five selected files, not remote attestation). Any failure exits 1: do not record
# candidate-staged or staging-validated and do not expose. Runbook Clip 2 beat 4.5 (manual path); script 22
# runs the same checks.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
[ "$#" -eq 0 ] || die "usage: check-staging-candidate.sh (no arguments)" 2
load_env; validate_inputs; need_cmds curl python3
[ -f fixtures/order-validation-request.json ] || die "fixture missing" 2
staging_candidate_checks
