# shellcheck shell=bash disable=SC2034
# lib.sh - shared helpers for Module 3 scripts. Source it; do not execute it.
# No script sources your .env: load_env reads ONLY the four allowed keys.

MODULE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASELINE_MARKER="orders-baseline"
CANDIDATE_MARKER="orders-candidate"

# RELEASE_RECORD (optional) selects a record other than ./release-record.json (for example a
# fresh record for a new take while the finished one is preserved). Made absolute NOW, from the
# caller's directory, before any script changes directory; exported for child scripts.
if [ -n "${RELEASE_RECORD:-}" ]; then
  case "$RELEASE_RECORD" in /*) ;; *) RELEASE_RECORD="$PWD/$RELEASE_RECORD" ;; esac
  export RELEASE_RECORD
fi
record_path() { printf '%s' "${RELEASE_RECORD:-$MODULE_ROOT/release-record.json}"; }
M4_ARTIFACTS="$MODULE_ROOT/../module-04-defining-validation-signals/artifacts"

die() { printf 'ERROR: %s\n' "$*" >&2; exit "${2:-1}"; }
utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
run() { printf '+ %s\n' "$*"; "$@"; }

# Variables already exported win; otherwise read the four keys from .env.
load_env() {
  local f="$MODULE_ROOT/.env" line key val
  if [ -f "$f" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      case "$line" in ''|'#'*) continue ;; esac
      key="${line%%=*}"; val="${line#*=}"
      case "$key" in
        RESOURCE_GROUP|APP_NAME|PRODUCTION_URL|STAGING_URL)
          if [ -z "${!key:-}" ]; then printf -v "$key" '%s' "$val"; fi ;;
        *) die ".env contains an unexpected key '$key'. Allowed: RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL" 2 ;;
      esac
    done < "$f"
  fi
}

validate_inputs() {
  local v
  for v in RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL; do
    [ -n "${!v:-}" ] || die "$v is not set (see .env.example)" 2
    case "${!v}" in *'<'*|*'>'*) die "$v still looks like a placeholder" 2 ;; esac
  done
  [[ "$RESOURCE_GROUP" =~ ^[A-Za-z0-9._()-]{1,90}$ ]] || die "RESOURCE_GROUP has unexpected characters" 2
  [[ "$APP_NAME" =~ ^[A-Za-z0-9-]{2,60}$ ]] || die "APP_NAME has unexpected characters" 2
  [[ "$PRODUCTION_URL" =~ ^https://[A-Za-z0-9.-]+$ ]] || die "PRODUCTION_URL must look like https://host (no path, no trailing slash)" 2
  [[ "$STAGING_URL" =~ ^https://[A-Za-z0-9.-]+$ ]] || die "STAGING_URL must look like https://host (no path, no trailing slash)" 2
  [ "$PRODUCTION_URL" != "$STAGING_URL" ] || die "PRODUCTION_URL and STAGING_URL must differ" 2
}

need_cmds() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "required command not found: $c" 2; done; }

url_host() { local h="${1#https://}"; printf '%s' "${h%%/*}"; }

# show_target: prints what the next action will touch and COMPARES it, read-only (az account show,
# az webapp show, az webapp deployment slot list; never prints the subscription ID):
#   - subscription NAME and signed-in user;
#   - RESOURCE_GROUP/APP_NAME versus APPROVED_TARGET=<resource-group>/<app>, which YOU copy from the
#     owner's approval record: a typed string comparison, NOT proof that anyone approved anything;
#   - the production host and the 'staging' slot host Azure reports for this app versus the host in
#     PRODUCTION_URL and STAGING_URL (so a URL pointing at another app or slot is caught).
# Problems are collected in TARGET_PROBLEMS (hard: wrong or unreadable target) and TARGET_NOTES
# (soft: APPROVED_TARGET not set). show_target itself only dies when not signed in; require_confirm and
# show-target.sh turn problems into a refusal.
TARGET_PROBLEMS=""; TARGET_NOTES=""
show_target() {
  local sub who ph sh
  TARGET_PROBLEMS=""; TARGET_NOTES=""
  sub="$(az account show --query name --output tsv 2>/dev/null)" || die "not signed in to Azure CLI (sign in before recording; this repo never runs az login)" 2
  who="$(az account show --query user.name --output tsv 2>/dev/null)" || who="(not readable)"
  printf 'Target subscription : %s\n' "$sub"
  printf 'Signed-in user      : %s\n' "$who"
  printf 'Target resource grp : %s\n' "$RESOURCE_GROUP"
  printf 'Target app          : %s\n' "$APP_NAME"
  if [ -z "${APPROVED_TARGET:-}" ]; then
    TARGET_NOTES="APPROVED_TARGET is not set (export APPROVED_TARGET=<resource-group>/<app> exactly as in the owner's approval record; the script can only compare strings, it cannot verify the approval)"
    printf 'Approved target     : (not set)\n'
  else
    printf 'Approved target     : %s   (your typed copy of the owner-approved target; compared, not authenticated)\n' "$APPROVED_TARGET"
    [[ "$APPROVED_TARGET" =~ ^[A-Za-z0-9._()-]{1,90}/[A-Za-z0-9-]{2,60}$ ]] || TARGET_PROBLEMS="${TARGET_PROBLEMS}APPROVED_TARGET must look like <resource-group>/<app>. "
    [ "$APPROVED_TARGET" = "$RESOURCE_GROUP/$APP_NAME" ] || TARGET_PROBLEMS="${TARGET_PROBLEMS}APPROVED_TARGET ($APPROVED_TARGET) does not equal RESOURCE_GROUP/APP_NAME ($RESOURCE_GROUP/$APP_NAME): wrong or stale target. "
  fi
  ph="$(az webapp show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --query defaultHostName --output tsv 2>/dev/null | tr -d '\r')" || ph=""
  sh="$(az webapp deployment slot list --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --query "[?name=='staging'||name=='$APP_NAME/staging'].defaultHostName | [0]" --output tsv 2>/dev/null | tr -d '\r')" || sh=""
  printf 'Production host (Azure): %s    PRODUCTION_URL host: %s\n' "${ph:-(unreadable)}" "$(url_host "$PRODUCTION_URL")"
  printf 'Staging slot host (Azure): %s    STAGING_URL host:    %s\n' "${sh:-(unreadable)}" "$(url_host "$STAGING_URL")"
  if [ -z "$ph" ]; then TARGET_PROBLEMS="${TARGET_PROBLEMS}cannot read the production host of $APP_NAME in $RESOURCE_GROUP (wrong target, no access, or not found). "
  elif [ "$ph" != "$(url_host "$PRODUCTION_URL")" ]; then TARGET_PROBLEMS="${TARGET_PROBLEMS}PRODUCTION_URL host differs from the production host Azure reports for this app (the URL may point at another app). "; fi
  if [ -z "$sh" ]; then TARGET_PROBLEMS="${TARGET_PROBLEMS}cannot read the 'staging' slot host of $APP_NAME (no staging slot, wrong target, or no access). "
  elif [ "$sh" != "$(url_host "$STAGING_URL")" ]; then TARGET_PROBLEMS="${TARGET_PROBLEMS}STAGING_URL host differs from the 'staging' slot host Azure reports for this app (the URL may point at another app or slot). "; fi
  if [ -n "$TARGET_PROBLEMS" ]; then printf 'Target check        : MISMATCH: %s\n' "$TARGET_PROBLEMS"
  elif [ -n "$TARGET_NOTES" ]; then printf 'Target check        : hosts agree, but %s\n' "$TARGET_NOTES"
  else printf 'Target check        : OK (app, production host and staging slot host agree with your approved target and URLs; a comparison, not proof of approval)\n'; fi
}

# runtime_prereq: READ-ONLY. The release pair is a framework-dependent .NET publish (ZIP of Orders.Api.dll,
# not a Node app). Before ANY deployment BOTH slots must already run the required Linux stack
# (REQUIRED_RUNTIME, default DOTNETCORE|10.0, the value `az webapp config show --query linuxFxVersion`
# prints). The scripts NEVER change the runtime: it is the platform owner's change, made and recorded
# before recording. A slot on another stack (for example NODE|22-lts), a Windows app (empty
# linuxFxVersion) or an unreadable value is a BLOCKER, not something to try anyway.
# Sets RUNTIME_PROBLEMS (empty = OK) and prints one line per slot.
runtime_prereq() {
  local want="${REQUIRED_RUNTIME:-DOTNETCORE|10.0}" slot got
  RUNTIME_PROBLEMS=""
  for slot in production staging; do
    if [ "$slot" = production ]; then
      got="$(az webapp config show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --query linuxFxVersion --output tsv 2>/dev/null | tr -d '\r')" || got=""
    else
      got="$(az webapp config show --resource-group "$RESOURCE_GROUP" --name "$APP_NAME" --slot staging --query linuxFxVersion --output tsv 2>/dev/null | tr -d '\r')" || got=""
    fi
    printf 'Runtime (%s slot): %s   required: %s\n' "$slot" "${got:-(unreadable or not a Linux stack)}" "$want"
    if [ -z "$got" ]; then RUNTIME_PROBLEMS="${RUNTIME_PROBLEMS}the $slot slot's Linux stack is unreadable or empty (Windows app, wrong target or no access). "
    elif [ "$(printf '%s' "$got" | tr '[:lower:]' '[:upper:]')" != "$(printf '%s' "$want" | tr '[:lower:]' '[:upper:]')" ]; then RUNTIME_PROBLEMS="${RUNTIME_PROBLEMS}the $slot slot runs $got, not $want. "; fi
  done
  if [ -n "$RUNTIME_PROBLEMS" ]; then printf 'Runtime check      : BLOCKED: %s\n' "$RUNTIME_PROBLEMS"
  else printf 'Runtime check      : OK (both slots report %s; stack only, not proof the app starts there)\n' "$want"; fi
}
# require_runtime_ready <what>: stop (exit 1) before a mutation unless both slots report the required stack.
require_runtime_ready() {
  runtime_prereq
  [ -z "$RUNTIME_PROBLEMS" ] || die "RUNTIME BLOCKER: ${RUNTIME_PROBLEMS}The release pair needs the .NET runtime on BOTH slots before $1. Ask the platform owner to change and record it (this repo never changes it). Nothing was deployed." 1
}

# build_report_matches <base-url> <baseline|candidate> <label>: read-only GET of <base-url>/release/build,
# compared with the shared pair's manifest (Module 4's orders-<which>.files.json, file fingerprints).
# Prints the reason on stdout; returns 0 only when HTTP 200 and EVERY file fingerprint in the manifest
# equals the app's own report. It is a self-report by the app about five selected files, not remote
# attestation: dependencies, the runtime and the platform are not covered. A missing, unreadable, non-JSON,
# empty-manifest or mismatched report returns 1 (a marker alone is never enough).
build_report_matches() {
  local base="$1" which="$2" label="$3" man out code body
  man="$M4_ARTIFACTS/orders-$which.files.json"
  out="$(curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}' "$base/release/build" 2>/dev/null)" || { echo "GET /release/build on $label failed (transport error)"; return 1; }
  code="${out##*HTTP }"; body="${out%$'\n'HTTP *}"
  [ "$code" = 200 ] || { echo "$label /release/build answered HTTP $code (no build report to compare)"; return 1; }
  printf '%s' "$body" | python3 -c '
import json, sys
man, which, label = sys.argv[1:4]
want = "orders-" + which
try:
    m = json.load(open(man))
except (OSError, ValueError) as e:
    print("cannot read the shared %s manifest (%s)" % (which, e)); sys.exit(1)
mf = m.get("files")
if m.get("release") != want or not isinstance(mf, dict) or not mf:
    print("the shared %s manifest lists no file fingerprints to compare" % which); sys.exit(1)
try:
    live = json.loads(sys.stdin.read())
except ValueError:
    print("%s /release/build is not JSON" % label); sys.exit(1)
lf = live.get("files") if isinstance(live, dict) else None
if not isinstance(lf, dict) or live.get("release") != want:
    print("%s /release/build does not report release %s with a files map" % (label, want)); sys.exit(1)
bad = [k for k in sorted(mf) if lf.get(k) != mf[k]]
if bad:
    print("%s /release/build fingerprints differ from the shared %s manifest for: %s" % (label, which, ", ".join(bad))); sys.exit(1)
print("%d selected files" % len(mf))
' "$man" "$which" "$label" 2>&1
}
staging_report_matches_baseline() { build_report_matches "$STAGING_URL" baseline staging; }

# check_build_report <production|staging> <baseline|candidate>: prints the verdict; 0 = match, 1 = refuse.
check_build_report() {
  local where="$1" which="$2" base why
  case "$where" in production) base="$PRODUCTION_URL" ;; staging) base="$STAGING_URL" ;; *) die "check_build_report: production|staging" 2 ;; esac
  if why="$(build_report_matches "$base" "$which" "$where")"; then
    printf '%s /release/build equals the shared %s manifest (%s). That is the app'"'"'s self-report about those files, not remote attestation: the runtime, dependencies and the platform are not covered.\n' "$where" "$which" "$why"
    return 0
  fi
  printf 'BUILD REPORT CHECK: REFUSED: %s: %s. The marker alone does not prove which bytes run. Stop; nothing was changed by this check.\n' "$where" "$why" >&2
  return 1
}

# staging_candidate_checks [show]: read-only assertions on the staging slot AFTER the candidate deploy.
# Each must hold, or the function returns 1 (every check still runs so the failures are all visible):
#   release identity : GET /release          HTTP 200, body exactly orders-candidate
#   readiness        : GET /health/ready     HTTP 200, body exactly ready
#   fixed order      : POST fixtures/order-validation-request.json to /orders/validate: HTTP 200, JSON
#                      valid=true and release=orders-candidate
#   build report     : /release/build equals the shared candidate manifest (self-report, not attestation)
# With "show" each response is printed (body, then HTTP status) as the recording beats do.
staging_candidate_checks() {
  local show="${1:-}" fails=0 out code body
  _sc_get() { # <label> <path> <expected-body>
    out="$(curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}' "$STAGING_URL$2" 2>/dev/null)" || { echo "FAIL $1: GET $2 failed (transport error)"; fails=$((fails + 1)); return; }
    code="${out##*HTTP }"; body="$(printf '%s' "${out%$'\n'HTTP *}" | tr -d '\r\n ')"
    [ -z "$show" ] || printf '%s\nHTTP %s\n' "${out%$'\n'HTTP *}" "$code"
    if [ "$code" = 200 ] && [ "$body" = "$3" ]; then echo "PASS $1: HTTP 200, body $3"; else echo "FAIL $1: got '${body:0:40}' with HTTP $code, need exactly $3 with HTTP 200"; fails=$((fails + 1)); fi
  }
  _sc_get "release identity (4.1)" /release "$CANDIDATE_MARKER"
  _sc_get "readiness (4.2)" /health/ready ready
  out="$(curl --silent --show-error --max-time 10 --header 'Content-Type: application/json' --data @fixtures/order-validation-request.json --write-out '\nHTTP %{http_code}' "$STAGING_URL/orders/validate" 2>/dev/null)" || out=""
  if [ -z "$out" ]; then echo "FAIL fixed order (4.3): POST /orders/validate failed (transport error)"; fails=$((fails + 1))
  else
    code="${out##*HTTP }"; body="${out%$'\n'HTTP *}"
    [ -z "$show" ] || printf '%s\nHTTP %s\n' "$body" "$code"
    if [ "$code" = 200 ] && printf '%s' "$body" | python3 -c 'import json,sys
d=json.load(sys.stdin)
sys.exit(0 if isinstance(d,dict) and d.get("valid") is True and d.get("release")=="orders-candidate" else 1)' 2>/dev/null; then
      echo "PASS fixed order (4.3): HTTP 200, valid=true, release=$CANDIDATE_MARKER"
    else echo "FAIL fixed order (4.3): need HTTP 200 with JSON valid=true and release=$CANDIDATE_MARKER; got HTTP $code"; fails=$((fails + 1)); fi
  fi
  local why
  if why="$(build_report_matches "$STAGING_URL" candidate staging)"; then echo "PASS build report: staging /release/build equals the shared candidate manifest ($why); the app's self-report, not remote attestation"
  else echo "FAIL build report: $why"; fails=$((fails + 1)); fi
  if [ "$fails" -ne 0 ]; then echo "STAGING CANDIDATE CHECKS: $fails failed - do NOT record candidate-staged or staging-validated; do not expose. Stop and ask the owner." >&2; return 1; fi
  echo "STAGING CANDIDATE CHECKS: all passed (marker, readiness, fixed order, self-reported build). Not attestation of dependencies, the runtime or the platform."
}

# staging_preflight: read-only GETs of <STAGING_URL>/release (and /release/build), run IMMEDIATELY before a staging deploy.
# Returns 0 = deployable (staging holds the VERIFIED shared baseline, or other content with a typed overwrite
# reference), 7 = staging already serves orders-candidate (STOP for owner review: callers refuse, never continue), 1 = refuse
# (state unreadable, 5xx, or unknown content without STAGING_OVERWRITE_APPROVAL). STAGING_OVERWRITE_APPROVAL
# is the reference of the owner's SEPARATE explicit authorization to replace whatever the slot holds; the
# script cannot verify it. A fresh empty slot normally answers 404 or a default page: that is unknown content.
staging_preflight() {
  local out code body
  out="$(curl --silent --show-error --max-time 10 --write-out '\nHTTP %{http_code}' "$STAGING_URL/release" 2>/dev/null)" || { echo "STAGING PREFLIGHT: REFUSED: GET $STAGING_URL/release failed (transport error); staging state unknown, possibly a concurrent change. Nothing was deployed. Retry once it answers." >&2; return 1; }
  code="${out##*HTTP }"; body="$(printf '%s' "${out%$'\n'HTTP *}" | tr -d '\r\n ')"
  case "$code" in
    5??) echo "STAGING PREFLIGHT: REFUSED: staging answered HTTP $code (restarting, failing or mid-deploy); state unknown. Nothing was deployed. Wait and re-run." >&2; return 1 ;;
  esac
  if [ "$code" = 200 ] && [ "$body" = "$CANDIDATE_MARKER" ]; then
    echo "STAGING PREFLIGHT: STOP FOR OWNER REVIEW: staging already serves $CANDIDATE_MARKER (HTTP 200). This run did not put it there and a marker alone does not prove which bytes are running, so it is NOT treated as this take's deployment. Nothing was deployed, no checkpoint is written and the run must not continue from here. Ask the owner whether this is leftover content; use a new record, or the separately authorised reset, before trying again." >&2
    return 7
  fi
  local what="staging answered HTTP $code with '${body:0:40}', not $BASELINE_MARKER or $CANDIDATE_MARKER" why=""
  if [ "$code" = 200 ] && [ "$body" = "$BASELINE_MARKER" ]; then
    if why="$(staging_report_matches_baseline)"; then
      echo "STAGING PREFLIGHT: OK: staging serves $BASELINE_MARKER and its own /release/build report equals the shared baseline manifest ($why). That is the app's self-report about those files, not attestation of the whole build; replacing it with the candidate is the planned change."
      return 0
    fi
    what="staging serves the $BASELINE_MARKER marker but the pinned build could not be verified ($why); the marker alone is not evidence of which bytes run"
  fi
  if [ -z "${STAGING_OVERWRITE_APPROVAL:-}" ]; then
    echo "STAGING PREFLIGHT: REFUSED: $what. That is treated as unknown content (a fresh empty slot looks like this too, usually 404 or a default page). It is never overwritten silently. Nothing was deployed. If the owner explicitly and separately authorizes replacing it, export STAGING_OVERWRITE_APPROVAL=<the owner's reference> and run the same line again." >&2
    return 1
  fi
  [[ "$STAGING_OVERWRITE_APPROVAL" =~ ^[A-Za-z0-9][A-Za-z0-9._:/#-]{2,79}$ ]] || { echo "STAGING PREFLIGHT: REFUSED: STAGING_OVERWRITE_APPROVAL must be the owner's reference (3-80 characters: letters, digits and . _ : / # -). Nothing was deployed." >&2; return 1; }
  printf 'STAGING PREFLIGHT: OK under STAGING_OVERWRITE_APPROVAL=%s: %s (unknown content); it will be replaced. This script cannot verify that the approval is genuine.\n' "$STAGING_OVERWRITE_APPROVAL" "$what"
  return 0
}

# require_confirm "<what will change>" "<reset/rollback command>" [contain]
# Refuses (exit 3, nothing changed) unless the target check is clean AND CONFIRM_MUTATION=yes.
# "contain" (clear/reset scripts) keeps containment possible when APPROVED_TARGET is simply unset or
# a URL host differs; a typed APPROVED_TARGET that DISAGREES with RESOURCE_GROUP/APP_NAME still refuses.
require_confirm() {
  show_target
  printf 'Planned change      : %s\n' "$1"
  printf 'Reset / rollback    : %s\n' "$2"
  local hard="$TARGET_PROBLEMS"
  if [ "${3:-}" = contain ]; then
    case "$TARGET_PROBLEMS" in *"does not equal RESOURCE_GROUP/APP_NAME"*|*"must look like"*) ;; *) hard="" ;; esac
  elif [ -n "$TARGET_NOTES" ]; then hard="${hard}${TARGET_NOTES}. "; fi
  if [ -n "$hard" ]; then
    printf 'REFUSED: target not confirmed: %s Nothing was changed.\n' "$hard" >&2
    exit 3
  fi
  if [ "${CONFIRM_MUTATION:-}" != "yes" ]; then
    printf 'REFUSED: this script changes a live app. Re-run with CONFIRM_MUTATION=yes after checking the target above.\n' >&2
    exit 3
  fi
  printf 'CONFIRM_MUTATION=yes accepted at %s\n' "$(utc)"
}

sha256_file() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }

# require_shared_artifact <baseline|candidate>: the zip this module would deploy must be the
# course's ONE shared pair: byte-identical to Module 4's build (its manifest zipSha256) and to the
# digest recorded in the release record. A marker-only local sample (artifacts/local-sample/) or
# any other build can never pass. Read-only.
require_shared_artifact() {
  local name="$1" zip="$MODULE_ROOT/artifacts/orders-$1.zip" man="$M4_ARTIFACTS/orders-$1.files.json" got
  [ -f "$zip" ] || die "artifacts/orders-$name.zip not found. Build the pair once in Module 4 (its scripts/build-artifacts.sh), then run: bash scripts/use-shared-artifacts.sh" 2
  [ -f "$man" ] || die "Module 4 manifest $man not found: this module deploys only the shared pair built by Module 4. Nothing was changed." 2
  got="$(sha256_file "$zip")"
  python3 - "$man" "$(record_path)" "$name" "$got" <<'PY' || die "artifacts/orders-$name.zip is not the recorded shared artifact. Nothing was changed. Run scripts/use-shared-artifacts.sh; never edit digests to match a different build." 1
import json, sys
man, rec, name, got = sys.argv[1:5]
bad = []
try:
    m = json.load(open(man))
    if m.get("zipSha256") != got:
        bad.append("zip SHA-256 %s... differs from the Module 4 manifest %s..." % (got[:12], str(m.get("zipSha256"))[:12]))
    if m.get("release") != "orders-" + name:
        bad.append("manifest release is %r, expected 'orders-%s'" % (m.get("release"), name))
except (OSError, ValueError) as e:
    bad.append("cannot read manifest: %s" % e)
try:
    r = json.load(open(rec))["releaseFlow"]["%sArtifact" % name].get("sha256", "")
    if r != got:
        bad.append("release record %sArtifact.sha256 is %s, the zip is %s..." % (name, (r[:12] + "...") if r else "empty", got[:12]))
except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
    bad.append("cannot read %sArtifact.sha256 from the release record: %s" % (name, e))
for b in bad:
    print("SHARED-ARTIFACT CHECK:", b, file=sys.stderr)
sys.exit(1 if bad else 0)
PY
  printf 'shared %s artifact verified: sha256 %s (Module 4 manifest and release record agree)\n' "$name" "$got"
}

# marker <base-url>: prints the /release body, trimmed.
marker() {
  local out
  out="$(curl --silent --show-error --max-time 10 --fail "$1/release")" || die "GET $1/release failed" 1
  printf '%s' "$out" | tr -d '\r\n '
}

require_marker() { # <url> <expected> <label>
  local got; got="$(marker "$1")"
  [ "$got" = "$2" ] || die "$3 reports '$got', expected '$2'. Stop: do not mutate." 1
  printf '%s reports %s (as required)\n' "$3" "$got"
}

# Preflight before `traffic-routing clear` (which removes ALL rules): exit 0 =
# every rule is for slot staging at 0 percent; 1 = a positive percentage or a
# rule naming another slot; 2 = unreadable output (fail closed).
routing_preflight() {
  python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    sys.exit(2)
if d is None: d=[]
if not isinstance(d,list): sys.exit(2)
bad=[r for r in d if not isinstance(r,dict) or (r.get("reroutePercentage") or 0)>0 or r.get("name") not in (None,"staging")]
sys.exit(1 if bad else 0)'
}

# run_policy_gate <phase-text>: read-only; on failure print safe next steps and exit 1.
# Containment (clear) is deliberately NOT gated and is operator-authorized.
run_policy_gate() {
  local rc=0
  bash "$MODULE_ROOT/scripts/05-policy-gate.sh" || rc=$?
  if [ "$rc" -ne 0 ]; then
    {
      printf 'REFUSED: %s (policy gate failed, exit %s). Nothing was changed by this script.\n' "$1" "$rc"
      printf 'A sample routing rule MAY ALREADY BE LIVE from an earlier step. Review: az webapp traffic-routing show --resource-group %s --name %s\n' "$RESOURCE_GROUP" "$APP_NAME"
      printf 'Containment is never blocked by this gate. If you decide to stop exposure (operator-authorized): az webapp traffic-routing clear --resource-group %s --name %s\n' "$RESOURCE_GROUP" "$APP_NAME"
      printf 'Do not swap anything back unless you have verified both markers and have approval.\n'
    } >&2
    exit 1
  fi
}

# run_pre_baseline_gate <phase-text>: read-only; the approved policy hash must already be recorded
# before the baseline is seeded, observed or the candidate staged. Nothing is changed on failure.
run_pre_baseline_gate() {
  local rc=0
  bash "$MODULE_ROOT/scripts/05-policy-gate.sh" --pre-baseline || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'REFUSED: %s (pre-baseline policy gate failed, exit %s). Nothing was changed by this script. Required first, already in place: the owner-approved policy, its hash recorded in the selected record, then the baseline may be seeded, observed or recorded.\n' "$1" "$rc" >&2
    exit 1
  fi
}

# run_pre_stage_gate <phase-text>: read-only; the CANDIDATE-STAGE gate. The baseline-confirmed checkpoint
# (real observation, recorded AFTER the baseline was observed and BEFORE any candidate deploy), the policy
# hash and both digests must be in the record, later checkpoints still empty, and Module 4's ORDINARY
# gate (the one its candidate deploy requires) must accept the policy. Nothing is changed on failure.
run_pre_stage_gate() {
  local rc=0
  bash "$MODULE_ROOT/scripts/05-policy-gate.sh" --pre-stage || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf 'REFUSED: %s (candidate-stage policy gate failed, exit %s). Nothing was changed by this script. Required first, already in place: the approved policy and its recorded hash, the baseline observed, and the baseline-confirmed checkpoint recorded; only then may the candidate be staged.\n' "$1" "$rc" >&2
    exit 1
  fi
}

# Distribution check: exit 0 = no rule with a percentage > 0; 1 = a rule exists;
# 2 = output not a JSON list (fail closed). Field name reroutePercentage is the
# documented ARM property; the CLI output shape is UNOBSERVED until a live run.
no_staging_rule() { # reads `az webapp traffic-routing show` JSON on stdin
  python3 -c '
import json,sys
try:
    d=json.load(sys.stdin)
except Exception:
    sys.exit(2)
if d is None: d=[]
if not isinstance(d,list): sys.exit(2)
sys.exit(1 if any(isinstance(r,dict) and (r.get("reroutePercentage") or 0)>0 for r in d) else 0)'
}
