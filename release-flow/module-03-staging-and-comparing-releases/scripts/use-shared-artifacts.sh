#!/usr/bin/env bash
#
# use-shared-artifacts.sh - LOCAL ONLY (no Azure, no network, no npm). Puts the course's ONE
# shared baseline/candidate pair into this module's artifacts/ folder, byte-identical.
#
# Why: the approved outline has ONE baseline and ONE candidate travel the whole course
# (Module 3 stages and promotes them; Module 4 reads their telemetry; Module 6 recovers them).
# ci/build-release-pair.sh builds that pair once (the Orders API, a seeded
# defect compiled into the candidate, per-file manifests). This script copies it here so Module 3's
# `az webapp deploy --src-path artifacts/orders-<name>.zip` deploys exactly those bytes.
#
#   bash scripts/use-shared-artifacts.sh            # verify Module 4's zips, then copy
#   bash scripts/use-shared-artifacts.sh --check    # verify only; change nothing
#   REPLACE_LOCAL_ZIPS=yes bash scripts/use-shared-artifacts.sh
#                                                   # replace DIFFERENT zips already in artifacts/
#                                                   # (the old ones are MOVED to artifacts/previous/<utc>/,
#                                                   # never deleted)
#
# Refuses when: a Module 4 zip is missing, its SHA-256 differs from its manifest zipSha256,
# or artifacts/ already holds a DIFFERENT zip (without REPLACE_LOCAL_ZIPS=yes). It never
# edits a release record: you record the digests it prints (runbook S4).
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
need_cmds python3
CHECK=0
case "${1:-}" in '') ;; --check) CHECK=1 ;; *) die "usage: use-shared-artifacts.sh [--check]" 2 ;; esac

for n in baseline candidate; do
  [ -f "$M4_ARTIFACTS/orders-$n.zip" ] && [ -f "$M4_ARTIFACTS/orders-$n.files.json" ] \
    || die "Module 4 has not built the shared pair ($M4_ARTIFACTS/orders-$n.zip and .files.json). Build the pair once (ci/build-release-pair.sh, needs the .NET SDK, or download the build pipeline's orders-release-pair artifact) and copy the four files there, then re-run this script." 2
  want="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("zipSha256",""))' "$M4_ARTIFACTS/orders-$n.files.json")" || die "cannot read the Module 4 manifest for $n" 2
  got="$(sha256_file "$M4_ARTIFACTS/orders-$n.zip")"
  [ "$want" = "$got" ] || die "Module 4's orders-$n.zip ($got) does not match its manifest ($want). Rebuild it in Module 4; nothing was copied." 1
done

stamp=""; moved=0
for n in baseline candidate; do
  dst="artifacts/orders-$n.zip"
  if [ -f "$dst" ]; then
    if [ "$(sha256_file "$dst")" = "$(sha256_file "$M4_ARTIFACTS/orders-$n.zip")" ]; then continue; fi
    if [ "$CHECK" = 1 ]; then die "$dst differs from Module 4's shared $n zip (check only; nothing changed)." 1; fi
    [ "${REPLACE_LOCAL_ZIPS:-}" = "yes" ] || die "$dst is a DIFFERENT zip. Refusing to overwrite it. Set REPLACE_LOCAL_ZIPS=yes to move it to artifacts/previous/ and use the shared pair. A zip you already deployed or recorded is evidence: check it first." 1
    [ -n "$stamp" ] || stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    mkdir -p "artifacts/previous/$stamp"; mv "$dst" "artifacts/previous/$stamp/"; moved=$((moved + 1))
  elif [ "$CHECK" = 1 ]; then
    die "$dst is missing (check only; nothing changed)." 1
  fi
  mkdir -p artifacts
  [ "$CHECK" = 1 ] || cp "$M4_ARTIFACTS/orders-$n.zip" "$dst"
done

[ "$moved" = 0 ] || echo "Moved $moved previous zip(s) to artifacts/previous/$stamp/ (not deleted)."
echo "Shared pair $( [ "$CHECK" = 1 ] && echo verified || echo ready ) in artifacts/ (byte-identical to Module 4's build):"
for n in baseline candidate; do printf '%s  artifacts/orders-%s.zip\n' "$(sha256_file "artifacts/orders-$n.zip")" "$n"; done
echo "Record these two digests as releaseFlow.baselineArtifact.sha256 and releaseFlow.candidateArtifact.sha256 (runbook S4). Do not rebuild after recording."
