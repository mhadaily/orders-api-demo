#!/usr/bin/env bash
#
# 00-local-check.sh - offline checks of this module's own files.
# Calls no Azure command, no curl, no network; does not read .env or your
# Azure profile. Needs bash and python3. Exit 0 = all pass, 1 = a check failed,
# 2 = prerequisite missing. A pass proves the LOCAL FILES are consistent; it
# says nothing about Azure and cannot verify the live target.
#   bash scripts/00-local-check.sh [--record PATH]   # also check YOUR record
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
command -v python3 >/dev/null || { echo "python3 required" >&2; exit 2; }
fail=0
ok() { printf 'PASS  %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=1; }

RECORD=""
if [ "${1:-}" = "--record" ]; then RECORD="${2:-}"; [ -n "$RECORD" ] || { echo "--record needs a path" >&2; exit 2; }; fi

for f in scripts/*.sh; do
  if bash -n "$f" 2>/dev/null; then ok "syntax $f"; else bad "syntax $f"; fi
done
for f in fixtures/order-validation-request.json release-record.releaseflow.template.json captures/captures.manifest.json; do
  if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$f" 2>/dev/null; then ok "json $f"; else bad "json $f"; fi
done
if [ -f ../module-04-defining-validation-signals/scripts/05-policy-gate.sh ]; then ok "sibling Module 4 policy gate present"; else bad "Module 4 sibling missing (../module-04-defining-validation-signals): exposure and promotion will STOP"; fi
for f in validation-policy.md .env.example scripts/01-check-runtime.sh; do
  if [ -f "$f" ]; then ok "present $f"; else bad "present $f"; fi
done
if grep -q 'advance\|Advance' validation-policy.md && grep -qi 'hold' validation-policy.md && grep -qi 'rollback\|roll back' validation-policy.md; then
  ok "policy has advance, hold and rollback sections"; else bad "policy sections"; fi
if python3 scripts/validate_release_flow.py release-record.releaseflow.template.json >/dev/null; then ok "release-flow template shape"; else bad "release-flow template shape"; fi
if python3 scripts/check_captures.py >/dev/null; then ok "captures manifest consistent"; else bad "captures manifest"; fi
if grep -nE '(^|[^A-Za-z])(KEY|SECRET|TOKEN|PASSWORD)=[^<[:space:]]' .env.example >/dev/null; then bad ".env.example holds a secret-looking value"; else ok ".env.example has placeholders only"; fi

if [ -f artifacts/orders-baseline.zip ] && [ -f artifacts/orders-candidate.zip ]; then
  if bash scripts/use-shared-artifacts.sh --check >/dev/null 2>&1; then
    ok "artifacts are the shared pair (byte-identical to Module 4's manifests); digests below"
  else
    bad "artifacts/orders-*.zip are NOT the shared pair (differ from Module 4's manifests): bash scripts/use-shared-artifacts.sh --check"
  fi
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 artifacts/orders-*.zip; else sha256sum artifacts/orders-*.zip; fi
else
  echo "NOTE  shared artifacts not imported yet: build the pair (ci/build-release-pair.sh) into ../module-04-defining-validation-signals/artifacts, then bash scripts/use-shared-artifacts.sh"
fi
if [ -n "$RECORD" ]; then
  if python3 scripts/validate_release_flow.py "$RECORD" --through production-verified; then ok "your record (filled)"; else bad "your record (filled)"; fi
fi
if [ "$fail" -eq 0 ]; then echo "ALL LOCAL CHECKS PASSED (no Azure was contacted; the .NET runtime on the slots is NOT checked here: run scripts/01-check-runtime.sh)"; else echo "LOCAL CHECKS FAILED"; fi
exit "$fail"
