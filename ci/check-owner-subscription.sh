#!/usr/bin/env bash
# Identity gate: the subscription the service connection signs in to must equal the owner's private subscription ID.
# This is the FIRST az call of any rollback job; it prints nothing about either ID.
# EXPECTED_SUBSCRIPTION_ID comes from a SECRET pipeline variable (OWNER_SUBSCRIPTION_ID) the owner entered in the
# pipeline settings; it is never a run parameter, so it is not shown in the run UI. An unset secret reaches the
# job as the literal text "$(OWNER_SUBSCRIPTION_ID)", which fails the format test below: the gate fails closed.
set -euo pipefail
die() { echo "STOP: $*" >&2; exit 1; }
want="${EXPECTED_SUBSCRIPTION_ID:-}"
[[ "$want" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]] \
  || die "OWNER_SUBSCRIPTION_ID is not set as a secret pipeline variable holding a subscription GUID; no resource was read"
have="$(az account show --query id -o tsv)"
[ "$(printf '%s' "$have" | tr 'A-F' 'a-f')" = "$(printf '%s' "$want" | tr 'A-F' 'a-f')" ] \
  || die "the service connection's subscription is not the owner's recorded subscription; no resource was read"
echo "active subscription matches the owner record"
