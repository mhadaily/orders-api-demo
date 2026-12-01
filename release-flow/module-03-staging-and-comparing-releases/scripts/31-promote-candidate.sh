#!/usr/bin/env bash
#
# 31-promote-candidate.sh - MUTATING (one swap: staging -> production).
# Recording step 4. Guard: CONFIRM_MUTATION=yes. Production is always the target.
# Pre: policy gate (05) and, if a sample rule is live, LIVE_RULE_REVIEWED=yes.
# Preconditions: production=orders-baseline, staging=orders-candidate.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl

run_policy_gate "will not swap"
require_confirm "swap slot 'staging' into 'production' (the two releases trade places)" \
  "No raw swap command is shown here. A swap-back needs independently authorized containment (clear any live routing rule), BOTH slot markers verified (production orders-candidate AND staging orders-baseline) and explicit owner approval; then use only: CONFIRM_MUTATION=yes RESET_SWAP=yes bash scripts/90-reset-slots.sh"
require_marker "$PRODUCTION_URL" "$BASELINE_MARKER" "production"
require_marker "$STAGING_URL" "$CANDIDATE_MARKER" "staging"
require_runtime_ready "the slots are swapped (the stack setting can move with a swap)"

echo "== Review live routing before the swap =="
rules="$(az webapp traffic-routing show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME")"
printf '%s\n' "$rules"
rc=0; printf '%s' "$rules" | no_staging_rule || rc=$?
if [ "$rc" -eq 2 ]; then die "routing output unreadable; not swapping. Review by hand (containment: az webapp traffic-routing clear --resource-group $RESOURCE_GROUP --name $APP_NAME)." 1; fi
if [ "$rc" -eq 1 ]; then
  [ "${LIVE_RULE_REVIEWED:-}" = "yes" ] || die "a sample routing rule with a positive percentage is LIVE (above). Review it and the decision, then re-run with LIVE_RULE_REVIEWED=yes to swap with it still set (the normal flow clears it after the swap, step 5.1). To stop exposure instead (operator-authorized): az webapp traffic-routing clear --resource-group $RESOURCE_GROUP --name $APP_NAME" 1
  echo "LIVE_RULE_REVIEWED=yes accepted: swapping with the sample rule still set; clear it next (script 32)."
fi
echo "== Step 4 - swap =="
date -u +%Y-%m-%dT%H:%M:%SZ && az webapp deployment slot swap --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --target-slot production && date -u +%Y-%m-%dT%H:%M:%SZ
