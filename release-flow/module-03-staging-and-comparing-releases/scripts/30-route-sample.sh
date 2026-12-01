#!/usr/bin/env bash
#
# 30-route-sample.sh - MUTATING (temporary routing rule: staging=PERCENT).
# Recording steps 1, 2.1, 2.2. Step 1 and the count are read-only.
# Guard: CONFIRM_MUTATION=yes. PERCENT defaults to 10 (illustrative, not advice).
# SAMPLES defaults to 20. Each request is a separate curl, so no cookie jar.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl seq sort uniq
PERCENT="${PERCENT:-10}"; SAMPLES="${SAMPLES:-20}"
[[ "$PERCENT" =~ ^[0-9]{1,2}$ ]] && [ "$PERCENT" -ge 1 ] && [ "$PERCENT" -le 50 ] || die "PERCENT must be an integer 1-50" 2
[[ "$SAMPLES" =~ ^[0-9]{1,3}$ ]] && [ "$SAMPLES" -ge 1 ] && [ "$SAMPLES" -le 200 ] || die "SAMPLES must be an integer 1-200" 2

echo "== Step 1 - current distribution =="
rules="$(az webapp traffic-routing show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME")"
printf '%s\n' "$rules"
rc=0; printf '%s' "$rules" | routing_preflight || rc=$?
[ "$rc" -eq 0 ] || die "preflight: existing routing rule has a positive percentage or names a slot other than staging (or output unreadable). 'traffic-routing clear' removes ALL rules; stop and review. Not mutating." 1

run_policy_gate "will not set a routing rule (no exposure started)"
require_confirm "route $PERCENT percent of production traffic to slot 'staging'" \
  "az webapp traffic-routing clear --resource-group $RESOURCE_GROUP --name $APP_NAME"
require_marker "$PRODUCTION_URL" "$BASELINE_MARKER" "production"
require_marker "$STAGING_URL" "$CANDIDATE_MARKER" "staging"

echo "== Step 2.1 - set $PERCENT percent =="
az webapp traffic-routing set --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --distribution staging="$PERCENT"

echo "== Step 2.2 - count which release answers ($SAMPLES clean requests) =="
BODIES=""
for i in $(seq 1 "$SAMPLES"); do
  if ! out="$(curl --silent --show-error --max-time 10 --write-out '\n%{http_code}' "$PRODUCTION_URL/release")"; then
    echo "HOLD: transport error on sample $i; not aggregating. Reset: az webapp traffic-routing clear --resource-group $RESOURCE_GROUP --name $APP_NAME" >&2; exit 1
  fi
  code="${out##*$'\n'}"; body="${out%$'\n'*}"
  case "$code" in
    200) BODIES="$BODIES$body"$'\n' ;;
    *) echo "HOLD: sample $i returned HTTP $code (exactly 200 required); not aggregating. Reset: az webapp traffic-routing clear --resource-group $RESOURCE_GROUP --name $APP_NAME" >&2; exit 1 ;;
  esac
done
printf '%s' "$BODIES" | sort | uniq -c
echo "Note: a small sample cannot show an exact ratio; the configured rule is not per-request evidence."
