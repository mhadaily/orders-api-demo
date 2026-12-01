#!/usr/bin/env bash
#
# run-local.sh <baseline|candidate> [port] - run a built artifact locally with the .NET runtime (no Azure).
# Unzips artifacts/orders-<name>.zip (the real pair from ci/build-release-pair.sh) into a fresh
# temp dir and starts `dotnet Orders.Api.dll` on 127.0.0.1:<port>. Needs the .NET 10 runtime.
# The marker-only offline-test stand-ins (build-artifacts.sh) are not runnable.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
name="${1:-}"; port="${2:-8080}"
case "$name" in baseline|candidate) ;; *) echo "usage: run-local.sh <baseline|candidate> [port]" >&2; exit 2 ;; esac
[[ "$port" =~ ^[0-9]{2,5}$ ]] || { echo "bad port" >&2; exit 2; }
command -v dotnet >/dev/null || { echo "the .NET 10 runtime (dotnet) is required" >&2; exit 2; }
zip="$ROOT/artifacts/orders-$name.zip"
[ -f "$zip" ] || { echo "$zip missing; run scripts/use-shared-artifacts.sh first" >&2; exit 2; }
tmp="$(mktemp -d)" || exit 2
[ -n "$tmp" ] && [ -d "$tmp" ] || exit 2
trap 'rm -r -- "$tmp"' EXIT INT TERM
python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip" "$tmp"
[ -f "$tmp/Orders.Api.dll" ] || { echo "$zip has no Orders.Api.dll: not a real release pair" >&2; exit 2; }
cd "$tmp" && ASPNETCORE_URLS="http://127.0.0.1:$port" DOTNET_NOLOGO=1 dotnet Orders.Api.dll
