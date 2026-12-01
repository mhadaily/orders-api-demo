#!/usr/bin/env bash
#
# show-target.sh - READ-ONLY. Recording step 1 ("Confirm actor and target").
# Calls only: az account show, az webapp show, az webapp deployment slot list. Changes nothing.
# Prints the subscription NAME (never the ID), the signed-in user, RESOURCE_GROUP/APP_NAME, the
# production host and the 'staging' slot host that Azure reports for this app, and compares them
# with PRODUCTION_URL, STAGING_URL and APPROVED_TARGET.
#
# APPROVED_TARGET=<resource-group>/<app> is YOUR typed copy of the target in the owner's approval
# record. The script compares strings; it cannot verify that anyone approved anything.
# Exit 0 only when APPROVED_TARGET is set and equal to RESOURCE_GROUP/APP_NAME and both URL hosts
# equal the hosts Azure reports. Anything else exits 1: stop, nothing was changed.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
[ "$#" -eq 0 ] || die "usage: show-target.sh (no arguments)" 2
load_env; validate_inputs; need_cmds az
show_target
if [ -n "$TARGET_PROBLEMS" ] || [ -n "$TARGET_NOTES" ]; then
  printf 'TARGET: NOT CONFIRMED - stop. %s%s\n' "$TARGET_PROBLEMS" "$TARGET_NOTES" >&2
  exit 1
fi
printf 'TARGET: CONFIRMED (read-only; nothing was changed; a string/host comparison, not proof of the owner approval)\n'
