#!/usr/bin/env bash
#
# 90-reset-slots.sh - MUTATING reset between takes. Guard: CONFIRM_MUTATION=yes.
# 1. Clears any routing rule (always).
# 2. If production reports orders-candidate AND RESET_SWAP=yes, swaps back so
#    production=orders-baseline again. Without RESET_SWAP=yes it only reports.
# It never deletes a slot, app or plan. Teardown of billable resources is
# separate and owner-run: see README "Cost and teardown".
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl

require_confirm "clear routing rules; swap back only if RESET_SWAP=yes and production serves $CANDIDATE_MARKER" \
  "re-run 30-route-sample.sh / 31-promote-candidate.sh to repeat the demo" contain

prod="$(marker "$PRODUCTION_URL")"; stg="$(marker "$STAGING_URL")"
printf 'before reset: production=%s staging=%s\n' "$prod" "$stg"
case "$prod" in "$BASELINE_MARKER"|"$CANDIDATE_MARKER") ;; *) die "production reports '$prod', neither $BASELINE_MARKER nor $CANDIDATE_MARKER. Nothing cleared; investigate." 1 ;; esac
if [ "$prod" = "$CANDIDATE_MARKER" ] && [ "${RESET_SWAP:-}" = "yes" ] && [ "$stg" != "$BASELINE_MARKER" ]; then
  die "RESET_SWAP=yes needs production=$CANDIDATE_MARKER AND staging=$BASELINE_MARKER (staging reports '$stg'). Not swapping; nothing cleared. Investigate." 1
fi
echo "== current routing =="
az webapp traffic-routing show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"
echo "== clear routing =="
az webapp traffic-routing clear --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"
if [ "$prod" = "$CANDIDATE_MARKER" ]; then
  if [ "${RESET_SWAP:-}" = "yes" ]; then
    echo "== swap back =="
    az webapp deployment slot swap --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --target-slot production
    prod="$(marker "$PRODUCTION_URL")"; stg="$(marker "$STAGING_URL")"
    printf 'after swap-back: production=%s staging=%s\n' "$prod" "$stg"
  else
    echo "Production serves $CANDIDATE_MARKER. Re-run with RESET_SWAP=yes to swap back."
    exit 4
  fi
fi
[ "$prod" = "$BASELINE_MARKER" ] || die "production is not $BASELINE_MARKER after reset; investigate before the next take" 1
echo "Reset complete. Staging holds: $stg"
