#!/usr/bin/env bash
#
# 22-validate-staging.sh - READ-ONLY checks of the staging endpoint, now ASSERTED.
# Recording steps 4.1-4.4 (+ the machine check of beat 4.5). The POST is non-destructive (validate only).
# Each response is printed (body, then HTTP status) and checked; the script exits 1 when ANY check
# fails, so a failure can never be followed by a candidate-staged / staging-validated record:
#   4.1 /release          HTTP 200, body exactly orders-candidate
#   4.2 /health/ready     HTTP 200, body exactly ready
#   4.3 POST /orders/validate (fixtures/order-validation-request.json): HTTP 200, valid=true, release=orders-candidate
#   build report          /release/build equals the shared candidate manifest (the app's SELF-REPORT about
#                         five selected files, not remote attestation; dependencies, runtime and platform not covered)
# Sticky settings (4.4): NAMES ONLY via --query; values are never printed; shown only when 4.1-4.3 + report passed.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl python3
[ -f fixtures/order-validation-request.json ] || die "fixture missing" 2

echo "== Steps 4.1-4.3 and build report - asserted =="
staging_candidate_checks show || exit 1
echo "== Step 4.4 - slot-sticky setting NAMES =="
az webapp config appsettings list --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --query "[?slotSetting].name" --output tsv
