#!/usr/bin/env bash
#
# 01-check-runtime.sh - READ-ONLY .NET runtime prerequisite for BOTH slots. Run it before any deployment.
# One `az webapp config show --query linuxFxVersion` per slot; nothing is changed or deployed.
# Exit 0 = both slots report REQUIRED_RUNTIME (default DOTNETCORE|10.0); 1 = BLOCKED.
# It proves the configured stack only, not that the app starts on it. Changing the runtime is the
# platform owner's action; this repo never does it.
set -euo pipefail
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
cd "$MODULE_ROOT"
load_env; validate_inputs; need_cmds az
[ "$#" -eq 0 ] || die "usage: 01-check-runtime.sh (no arguments)" 2
show_target
[ -z "$TARGET_PROBLEMS" ] || die "TARGET NOT CONFIRMED: $TARGET_PROBLEMS" 1
require_runtime_ready "any deployment"
echo "RUNTIME PREREQUISITE: OK"
