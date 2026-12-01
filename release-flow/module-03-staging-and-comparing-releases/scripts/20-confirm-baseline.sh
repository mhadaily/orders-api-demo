#!/usr/bin/env bash
#
# 20-confirm-baseline.sh - READ-ONLY. Recording steps 2.1 and 2.2.
# Prints what production serves and lists the slots. Changes nothing.
# Needs: az (signed in as you), curl, and RESOURCE_GROUP APP_NAME PRODUCTION_URL
# STAGING_URL (exported or in .env).
# Runs AFTER the owner-approved policy hash is recorded (pre-baseline gate): the baseline is
# observed only once the hash exists. Refuses, changing nothing, if it does not.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl python3
run_pre_baseline_gate "the baseline was not observed: the approved policy hash (or another pre-baseline prerequisite) is missing from the record"
printf 'Read-only script, started %s\n' "$(utc)"

echo "== Step 2.1 - production marker =="
# The baseline-confirmed UTC is taken ONLY after this exact observation succeeds
# (HTTP 200 and body orders-baseline, AND production's /release/build self-report equals the pinned
# shared baseline manifest; a self-report, not remote attestation). Any stale value is removed first.
mkdir -p evidence; rm -f evidence/baseline-confirmed.utc
out="$(curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}' "$PRODUCTION_URL/release")" || die "GET $PRODUCTION_URL/release failed; baseline NOT confirmed, no UTC captured" 1
printf '%s\n' "$out"
code="${out##*HTTP }"; body="$(printf '%s' "${out%$'\n'HTTP *}" | tr -d '\r\n ')"
[ "$code" = 200 ] && [ "$body" = "$BASELINE_MARKER" ] || die "production reports '$body' with HTTP $code, not $BASELINE_MARKER with HTTP 200; baseline NOT confirmed, no UTC captured" 1
# Marker alone is not enough: production's /release/build self-report must equal the pinned baseline manifest.
check_build_report production baseline || die "the $BASELINE_MARKER marker is served but the build report does not match the shared baseline manifest; baseline NOT confirmed, no UTC captured" 1
baseline_utc="$(utc)"; printf '%s\n' "$baseline_utc" > evidence/baseline-confirmed.utc
echo "BASELINE_CONFIRMED_UTC=$baseline_utc   (use this as baseline-confirmed utc; saved to evidence/baseline-confirmed.utc)"

echo "== Step 2.2 - slots =="
az webapp deployment slot list --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --query "[].{slot:name, host:defaultHostName, state:state}" --output table
