#!/usr/bin/env bash
#
# 32-verify-production.sh - MUTATING only in step 5.1 (clears routing rules).
# Recording steps 5.1, 5.2, 6.1, 6.2, 7, 8. Guard: CONFIRM_MUTATION=yes.
# Step 8 sends a request WITH a made-up affinity cookie to show pinning; it
# changes nothing. Cookie behaviour is documented but UNOBSERVED by the author.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az curl
[ -f fixtures/order-validation-request.json ] || die "fixture missing" 2

require_confirm "clear ALL traffic-routing rules (all traffic to production)" \
  "az webapp traffic-routing set --resource-group $RESOURCE_GROUP --name $APP_NAME --distribution staging=10   (re-creates the sample rule)" contain

echo "== Step 5.1 - clear routing =="
az webapp traffic-routing clear --resource-group "$RESOURCE_GROUP" --name "$APP_NAME"
echo "== Step 5.2 - confirm distribution =="
rules="$(az webapp traffic-routing show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME")"
printf '%s\n' "$rules"
printf '%s' "$rules" | no_staging_rule || die "NOT VERIFIED: a positive routing percentage remains or routing output is unreadable after clear" 1
FAILS=0
fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS+1)); }
get() { curl --silent --show-error --max-time 10 --write-out '\n%{http_code}' "$@"; } # body, newline, status
echo "== Step 6.1 - production marker =="
out="$(get "$PRODUCTION_URL/release")" || fail "production /release transport error"
p_body="${out%$'\n'*}"; p_code="${out##*$'\n'}"; printf '%s\nHTTP %s\n' "$p_body" "$p_code"
[ "$p_code" = 200 ] && [ "$p_body" = "$CANDIDATE_MARKER" ] || fail "production /release must be $CANDIDATE_MARKER with HTTP 200 (got '$p_body', HTTP $p_code)"
echo "== Step 6.2 - staging marker =="
out="$(get "$STAGING_URL/release")" || fail "staging /release transport error"
s_body="${out%$'\n'*}"; s_code="${out##*$'\n'}"; printf '%s\nHTTP %s\n' "$s_body" "$s_code"
[ "$s_code" = 200 ] && [ "$s_body" = "$BASELINE_MARKER" ] || fail "staging /release must be $BASELINE_MARKER with HTTP 200 (got '$s_body', HTTP $s_code)"
echo "== Step 7 - semantic check on production =="
out="$(get --header 'Content-Type: application/json' --data @fixtures/order-validation-request.json "$PRODUCTION_URL/orders/validate")" || fail "validate transport error"
v_body="${out%$'\n'*}"; v_code="${out##*$'\n'}"; printf '%s\nHTTP %s\n' "$v_body" "$v_code"
{ [ "$v_code" = 200 ] && printf '%s' "$v_body" | grep -q '"valid":true'; } || fail "validate must return HTTP 200 with \"valid\":true (HTTP $v_code)"
if [ "$FAILS" -gt 0 ]; then
  echo "NOT VERIFIED: $FAILS assertion(s) failed. Decide advance/hold/rollback; do not proceed." >&2; exit 1
fi
echo "== Step 8 - pinned client =="
curl --silent --show-error --max-time 10 --cookie "x-ms-routing-name=staging" "$PRODUCTION_URL/release"; echo
