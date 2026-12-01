#!/usr/bin/env bash
#
# check-build-report.sh <production|staging> <baseline|candidate> - READ-ONLY (one curl GET).
# GETs <PRODUCTION_URL|STAGING_URL>/release/build and compares the app's own report of the five
# selected files (release-marker.txt, Orders.Api.dll, Orders.Contracts.dll, Orders.Api.deps.json, Orders.Api.runtimeconfig.json) with the
# shared pair's manifest in Module 4 (orders-<baseline|candidate>.files.json).
# Exit 0 only when HTTP 200 and every manifest fingerprint equals the report. A missing (404), failed,
# non-JSON, empty or mismatched report, or an empty manifest, exits 1 (stop; nothing was changed).
# This is the app's SELF-REPORT, not remote attestation: the runtime, dependencies and the platform
# are not covered, and a marker alone ("orders-baseline") never proves which bytes run.
# Used by the manual beat 2.1 block (production baseline) and by scripts 10, 20, 21 and 22.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
[ "$#" -eq 2 ] || die "usage: check-build-report.sh <production|staging> <baseline|candidate>" 2
case "$1" in production|staging) ;; *) die "usage: check-build-report.sh <production|staging> <baseline|candidate>" 2 ;; esac
case "$2" in baseline|candidate) ;; *) die "usage: check-build-report.sh <production|staging> <baseline|candidate>" 2 ;; esac
load_env; validate_inputs; need_cmds curl python3
check_build_report "$1" "$2"
