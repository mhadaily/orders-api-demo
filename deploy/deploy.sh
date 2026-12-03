#!/usr/bin/env bash
# Orders API slot deployment: check-runtime | stage | validate-staging | route | promote | verify-production | validate-production
#                              | seed-baseline production|staging | rollback
# Hook-sized commands used by the lifecycle-hook pipelines (each does ONE duty):
#   check-stage | check-route | expose | sample | check-promote | clear-routing | report-state | check-rollback (read-only)
#   route = check-route + expose + sample in one process (kept for manual use); stage/promote/verify-production unchanged.
# Inputs (environment): RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL  PAIR_DIR (built release pair)
#   EXPECTED_SOURCE (commit the pair must have been built from; pipelines always set it)
#   Mutations (stage, route, promote, verify-production, seed-baseline, rollback) also need
#   CONFIRM_MUTATION=yes and APPROVED_TARGET=<RESOURCE_GROUP>/<APP_NAME> supplied independently of those two
#   values (a typed string compared here; it does NOT prove the owner approved anything).
# Mutations can deploy to either slot, change routing, or swap slots.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PAIR_DIR="${PAIR_DIR:-$HERE/../release-pair}"
FIXTURE="$HERE/order-validation-request.json"
REQUIRED_RUNTIME="${REQUIRED_RUNTIME:-DOTNETCORE|10.0}"
BASE=orders-baseline; CAND=orders-candidate

die() { echo "STOP: $*" >&2; exit 1; }
utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1; else sha256sum "$1" | cut -d' ' -f1; fi; }

load_inputs() { # [mutating]
  if [ "${1:-}" = mutating ]; then
    [ -n "${APPROVED_TARGET:-}" ] || die "APPROVED_TARGET is not set (RESOURCE_GROUP/APP_NAME, provided independently)"
    [ "$APPROVED_TARGET" = "${RESOURCE_GROUP:-}/${APP_NAME:-}" ] || die "APPROVED_TARGET '$APPROVED_TARGET' does not equal RESOURCE_GROUP/APP_NAME"
  fi
  for v in RESOURCE_GROUP APP_NAME PRODUCTION_URL STAGING_URL; do
    [ -n "$(printenv "$v" || true)" ] || die "$v is not set"
  done
  [[ "$RESOURCE_GROUP" =~ ^[A-Za-z0-9._()-]{1,90}$ && "$APP_NAME" =~ ^[A-Za-z0-9-]{2,60}$ ]] || die "RESOURCE_GROUP/APP_NAME have unexpected characters"
  for u in "$PRODUCTION_URL" "$STAGING_URL"; do
    [[ "$u" =~ ^https://[A-Za-z0-9.-]+$ ]] || die "URLs must be https://host with no path or trailing slash: $u"
  done
  # The URLs must be the hosts Azure reports for this app (guards against a typo pointing at another app).
  local ph sh
  ph="$(az webapp show -g "$RESOURCE_GROUP" -n "$APP_NAME" --query defaultHostName -o tsv)"
  sh="$(az webapp deployment slot list -g "$RESOURCE_GROUP" -n "$APP_NAME" --query "[?name=='staging'].defaultHostName | [0]" -o tsv)"
  [ "https://$ph" = "$PRODUCTION_URL" ] || die "PRODUCTION_URL does not match the app's production host ($ph)"
  [ "https://$sh" = "$STAGING_URL" ] || die "STAGING_URL does not match the staging slot host ($sh)"
}
confirm() { [ "${CONFIRM_MUTATION:-}" = yes ] || die "set CONFIRM_MUTATION=yes to $1 (nothing was changed)"; }

check_runtime() { # read-only; both slots must run the required stack; never changes it
  local p s
  p="$(az webapp config show -g "$RESOURCE_GROUP" -n "$APP_NAME" --query linuxFxVersion -o tsv)"
  s="$(az webapp config show -g "$RESOURCE_GROUP" -n "$APP_NAME" --slot staging --query linuxFxVersion -o tsv)"
  echo "runtime: production='$p' staging='$s' required='$REQUIRED_RUNTIME'"
  [ "$p" = "$REQUIRED_RUNTIME" ] && [ "$s" = "$REQUIRED_RUNTIME" ] || die "both slots must run $REQUIRED_RUNTIME before a deploy or swap; the platform owner changes the runtime, this script never does"
}

verify_pair() { # zip digests match manifests; pair built from EXPECTED_SOURCE
  for v in baseline candidate; do
    [ -f "$PAIR_DIR/orders-$v.zip" ] && [ -f "$PAIR_DIR/orders-$v.files.json" ] || die "missing $PAIR_DIR/orders-$v.zip or manifest"
    want="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["zipSha256"])' "$PAIR_DIR/orders-$v.files.json")"
    [ "$(sha "$PAIR_DIR/orders-$v.zip")" = "$want" ] || die "orders-$v.zip does not match its manifest digest"
  done
  [ -n "${EXPECTED_SOURCE:-}" ] || die "EXPECTED_SOURCE (the commit the pair must come from) is not set"
  [ "$(tr -d '\r\n ' < "$PAIR_DIR/source-commit.txt")" = "$EXPECTED_SOURCE" ] || die "pair was not built from $EXPECTED_SOURCE"
  echo "pair verified: both zips match their manifests; source $EXPECTED_SOURCE"
}

# Direct-slot probe. While a percentage rule is live, an ordinary request to the production hostname may be served by the
# staging slot. Identity, build, health and business guards must test the slot they name, so requests to the production
# host carry App Service's documented x-ms-routing-name=self cookie (selects the production slot). The staging host
# needs no cookie. sample_run deliberately does NOT use request(): its requests stay ordinary, unpinned user-like requests.
request() { # <url> [curl options]: diagnostic bound, not a latency acceptance threshold
  local url="$1" out rc pin=(); shift
  case "$url" in "$PRODUCTION_URL"|"$PRODUCTION_URL"/*) pin=(-H 'Cookie: x-ms-routing-name=self') ;; esac
  if out="$(curl -q --silent --show-error --max-time 30 ${pin[@]+"${pin[@]}"} "$@" "$url")"; then
    printf '%s' "$out"
  else
    rc=$?
    die "$url request failed (curl exit $rc; 30-second limit). Inspect the current slot state; do not blindly retry a deployment or swap."
  fi
}

marker() { request "$1/release" --fail | tr -d '\r\n '; }
need_marker() { local got; got="$(marker "$1")" || got=""; [ "$got" = "$2" ] || die "$3 reports '${got:0:40}', expected $2"; echo "$3 reports $2"; }

build_matches() { # <url> <baseline|candidate>: app's /release/build equals the manifest (self-report of selected files)
  request "$1/release/build" --fail | python3 -c '
import json,sys
m=json.load(open(sys.argv[1])); want="orders-"+sys.argv[2]
try: l=json.loads(sys.stdin.read())
except ValueError: print("not JSON"); sys.exit(1)
lf=l.get("files") if isinstance(l,dict) else None
if l.get("release")!=want or not isinstance(lf,dict) or not m.get("files"): print("release/files missing"); sys.exit(1)
if l.get("rules")!=sys.argv[2]: print("running rules %r, expected %r (stale process?)"%(l.get("rules"),sys.argv[2])); sys.exit(1)
bad=[k for k in sorted(m["files"]) if lf.get(k)!=m["files"][k]]
if bad: print("differs: "+", ".join(bad)); sys.exit(1)
print("matches manifest (%d files)"%len(m["files"]))' "$PAIR_DIR/orders-$2.files.json" "$2"
}

validate_site() { # <url> <expected-release>
  local out code body
  [ "$(request "$1/health/ready" -o /dev/null -w '%{http_code}')" = 200 ] || die "$1/health/ready is not HTTP 200"
  need_marker "$1" "$2" "$1"
  out="$(request "$1/orders/validate" -w '\n%{http_code}' -H 'Content-Type: application/json' --data @"$FIXTURE")" || return 1
  code="${out##*$'\n'}"; body="${out%$'\n'*}"; echo "validate: HTTP $code $body"
  [ "$code" = 200 ] && printf '%s' "$body" | grep -q '"valid":true' || die "fixed USD order must be HTTP 200 valid:true"
}

routing_state() { # 0 = no active rule, 1 = readable active rule, 2 = unreadable or unrecognized (fail closed)
  az webapp traffic-routing show -g "$RESOURCE_GROUP" -n "$APP_NAME" 2>/dev/null | python3 -c '
import json,math,sys
try: r=json.load(sys.stdin)
except ValueError: sys.exit(2)
if not isinstance(r,list): sys.exit(2)
active=False
for x in r:
    if not isinstance(x,dict): sys.exit(2)
    if "reroutePercentage" not in x: sys.exit(2)
    p=x["reroutePercentage"]
    if isinstance(p,bool) or not isinstance(p,(int,float)) or not math.isfinite(p) or not 0<=p<=100: sys.exit(2)
    if p>0: active=True
sys.exit(1 if active else 0)'
}

url_of() { if [ "$1" = production ]; then echo "$PRODUCTION_URL"; else echo "$STAGING_URL"; fi; }

restart_site() { # [slot]: full stop/start so the running process loads the zip-deployed files (a plain restart left a stale process in run 65)
  local s=()
  [ -n "${1:-}" ] && s=(--slot "$1")
  az webapp stop -g "$RESOURCE_GROUP" -n "$APP_NAME" "${s[@]}"
  sleep 5
  az webapp start -g "$RESOURCE_GROUP" -n "$APP_NAME" "${s[@]}"
}

wait_for() { # <url> <baseline|candidate> <label>: bounded READ-ONLY polling after a deploy or swap; never redeploys
  local m="orders-$2" ok="" i
  for i in $(seq 1 "${POLL_TRIES:-12}"); do
    if [ "$(marker "$1" || true)" = "$m" ] && build_matches "$1" "$2" >/dev/null; then ok=yes; break; fi
    sleep "${POLL_SLEEP:-10}"
  done
  [ -n "$ok" ] || die "$3 did not verify as $m (marker plus matching /release/build) after the bounded wait. Not retrying. Inspect by hand."
  echo "$3 identity/build verified as $m (business validation is separate)"
}

staging_gate() { # staging must be a verified baseline; never redeploy over an existing candidate
  local got; got="$(marker "$STAGING_URL" || true)"
  [ "$got" != "$CAND" ] || die "staging already reports $CAND; refusing to redeploy over it. Owner review needed (to reset, use seed-baseline staging with its own approval)."
  if [ "$got" = "$BASE" ] && build_matches "$STAGING_URL" baseline >/dev/null; then return 0; fi
  [ -n "${STAGING_OVERWRITE_APPROVAL:-}" ] || die "staging is not a verified baseline (marker '${got:0:40}', build report did not match). A marker alone is not enough. Overwrite only with the owner's STAGING_OVERWRITE_APPROVAL=<reference> (a typed reference, not verified here)."
  echo "staging overwrite approved by reference: $STAGING_OVERWRITE_APPROVAL"
}

route_params() {
  P="${PERCENT:-10}"; N="${SAMPLES:-100}"
  [[ "$P" =~ ^[0-9]{1,2}$ ]] && [ "$P" -ge 1 ] && [ "$P" -le 50 ] || die "PERCENT must be 1-50"
  [[ "$N" =~ ^[0-9]{1,3}$ ]] && [ "$N" -ge 1 ] && [ "$N" -le 200 ] || die "SAMPLES must be 1-200"
}

route_tail() { # read-only exposure preconditions: no rule yet, baseline in production, validated candidate in staging
  local rc=0; routing_state || rc=$?; [ "$rc" = 0 ] || die "a routing rule is already live (1) or output unreadable (2): code $rc; review it first"
  need_marker "$PRODUCTION_URL" "$BASE" production; build_matches "$PRODUCTION_URL" baseline
  need_marker "$STAGING_URL" "$CAND" staging; build_matches "$STAGING_URL" candidate
  validate_site "$STAGING_URL" "$CAND"   # semantic readiness immediately before exposure
}

# Ownership evidence: expose writes $ROUTE_OWNERSHIP_FILE only after its rule is visible. A later hook (possibly a fresh
# agent/workspace) must download that CURRENT-RUN artifact; it counts only if run id and target match this run.
write_ownership() { # <percent>
  [ -n "${ROUTE_OWNERSHIP_FILE:-}" ] || return 0
  [ -n "${BUILD_BUILDID:-}" ] || die "BUILD_BUILDID is required to record route ownership"
  mkdir -p "$(dirname "$ROUTE_OWNERSHIP_FILE")"
  python3 -c 'import json,sys
json.dump({"schema":"orders-route-ownership.v1","runId":sys.argv[1],"target":sys.argv[2],"percent":int(sys.argv[3]),"utc":sys.argv[4]},open(sys.argv[5],"w"))' \
    "$BUILD_BUILDID" "$RESOURCE_GROUP/$APP_NAME" "$1" "$(utc)" "$ROUTE_OWNERSHIP_FILE"
  echo "ROUTE_OWNERSHIP_RECORDED run=$BUILD_BUILDID target=$RESOURCE_GROUP/$APP_NAME"
}
ownership_valid() { # 0 only for well-formed evidence for THIS run and target
  [ -n "${ROUTE_OWNERSHIP_FILE:-}" ] && [ -f "$ROUTE_OWNERSHIP_FILE" ] && [ -n "${BUILD_BUILDID:-}" ] || return 1
  python3 -c 'import json,sys
try: d=json.load(open(sys.argv[1]))
except Exception: sys.exit(1)
ok=isinstance(d,dict) and d.get("schema")=="orders-route-ownership.v1" and d.get("runId")==sys.argv[2] and d.get("target")==sys.argv[3]
sys.exit(0 if ok else 1)' "$ROUTE_OWNERSHIP_FILE" "$BUILD_BUILDID" "${RESOURCE_GROUP:-}/${APP_NAME:-}" 2>/dev/null
}
# Failure containment. Clears ONLY a rule this process created or one backed by valid ownership evidence. Otherwise it reports and leaves routing alone: a handler cannot infer who created a rule.
OWNS_RULE=no
contain_failed_route() {
  local c=$?
  trap - EXIT
  if [ "$c" != 0 ]; then
    if [ "$OWNS_RULE" = yes ]; then
      echo "Route/sample failed; clearing the temporary traffic allocation this run set." >&2
      if az webapp traffic-routing clear -g "$RESOURCE_GROUP" -n "$APP_NAME" && routing_state; then
        echo "ROUTING_CONTAINED_UTC=$(utc): no positive automatic allocation"
      else
        echo "CONTAINMENT REQUIRED: cleanup failed or routing could not be verified. Run: az webapp traffic-routing clear -g $RESOURCE_GROUP -n $APP_NAME (authorized operator), then verify with: az webapp traffic-routing show" >&2
      fi
    else
      echo "ROUTING NOT CHANGED by this command: it cannot prove this run set any rule. Inspect with 'deploy.sh report-state'; an authorized operator decides whether to run: az webapp traffic-routing clear -g $RESOURCE_GROUP -n $APP_NAME" >&2
    fi
  fi
  exit "$c"
}
arm_containment() { trap contain_failed_route EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; }

sample_run() { # fixed bounded observation; reads marker only; never changes routing itself
  echo "waiting 30 seconds for propagation before a fixed $N-request sample"
  sleep 30
  echo "SAMPLE_STARTED_UTC=$(utc): clean requests, no forced-slot cookie, 180-second sampling deadline"
  local deadline=$((SECONDS + 180)) BODIES="" i out nc nb
  for i in $(seq 1 "$N"); do
    [ "$SECONDS" -lt "$deadline" ] || die "sampling deadline reached before all $N requests completed"
    out="$(curl -q -s --max-time 10 -H 'Cache-Control: no-cache' -w '\n%{http_code}' "$PRODUCTION_URL/release")" || die "transport error on sample $i"
    [ "${out##*$'\n'}" = 200 ] || die "sample $i was not HTTP 200"
    BODIES="$BODIES$(printf '%s' "${out%$'\n'*}" | tr -d '\r\n ')"$'\n'
    [ "$i" = "$N" ] || sleep 1
  done
  echo "SAMPLE_COMPLETED_UTC=$(utc)"
  printf '%s' "$BODIES" | sort | uniq -c
  nc="$(printf '%s' "$BODIES" | grep -cx "$CAND" || true)"; nb="$(printf '%s' "$BODIES" | grep -cx "$BASE" || true)"
  [ "$nc" -gt 0 ] || die "no sample returned $CAND; the exposure is not demonstrated"
  [ "$nb" -gt 0 ] || die "no sample returned $BASE; the baseline control is not demonstrated"
  [ $((nc + nb)) = "$N" ] || die "some samples returned an unknown marker"
  echo "RULE STILL LIVE: staging=${P}. Review telemetry; promotion or containment (az webapp traffic-routing clear) is the next decision. A small sample cannot show an exact ratio."
}

promote_checks() { # read-only swap preconditions
  need_marker "$PRODUCTION_URL" "$BASE" production; need_marker "$STAGING_URL" "$CAND" staging
  build_matches "$PRODUCTION_URL" baseline; build_matches "$STAGING_URL" candidate
  local rc=0; routing_state || rc=$?
  [ "$rc" != 2 ] || die "routing output is unreadable or unrecognized; always stop (LIVE_RULE_REVIEWED does not override). Review by hand."
  [ "$rc" = 0 ] || [ "${LIVE_RULE_REVIEWED:-}" = yes ] || die "a routing rule is live; review it, then LIVE_RULE_REVIEWED=yes (clear-routing or verify-production clears it after the swap)"
}

rollback_checks() { # read-only rollback preconditions, shared by check-rollback and rollback (same checks, same order)
  local rc=0; routing_state || rc=$?
  [ "$rc" = 0 ] || die "contain first: a routing rule is live or unreadable (code $rc). Clear it: az webapp traffic-routing clear -g $RESOURCE_GROUP -n $APP_NAME, then re-run"
  need_marker "$PRODUCTION_URL" "$CAND" production; build_matches "$PRODUCTION_URL" candidate
  need_marker "$STAGING_URL" "$BASE" staging; build_matches "$STAGING_URL" baseline
}

rollback_verify() { # READ-ONLY post-swap verification, shared by `rollback` and `verify-rollback`; never swaps or retries
  wait_for "$PRODUCTION_URL" baseline production; validate_site "$PRODUCTION_URL" "$BASE"
  wait_for "$STAGING_URL" candidate "staging (candidate kept for investigation)"
}

cmd="${1:-}"; shift || true
case "$cmd" in
  check-runtime) load_inputs; check_runtime ;;
  check-stage) # read-only preflight for the preDeploy hook; the target guard is checked, nothing is changed
    load_inputs mutating; verify_pair; check_runtime
    need_marker "$PRODUCTION_URL" "$BASE" production; build_matches "$PRODUCTION_URL" baseline; staging_gate
    echo "STAGE_PREFLIGHT_OK_UTC=$(utc): nothing was changed" ;;
  stage)
    load_inputs mutating; verify_pair; check_runtime; confirm "deploy the candidate to the staging slot only"
    need_marker "$PRODUCTION_URL" "$BASE" production; build_matches "$PRODUCTION_URL" baseline
    staging_gate
    need_marker "$PRODUCTION_URL" "$BASE" production; staging_gate   # re-read right before the mutation
    echo "deploy started $(utc)"
    az webapp deploy -g "$RESOURCE_GROUP" -n "$APP_NAME" --slot staging --src-path "$PAIR_DIR/orders-candidate.zip" --type zip
    restart_site staging
    wait_for "$STAGING_URL" candidate staging
    need_marker "$PRODUCTION_URL" "$BASE" production; echo "CANDIDATE_STAGED_UTC=$(utc)" ;;
  validate-staging)
    load_inputs; verify_pair; validate_site "$STAGING_URL" "$CAND"; build_matches "$STAGING_URL" candidate
    echo "STAGING_VALIDATED_UTC=$(utc)" ;;
  check-route) # read-only preflight for the preDeploy hook
    load_inputs mutating; verify_pair; check_runtime; route_params; route_tail
    echo "ROUTE_PREFLIGHT_OK_UTC=$(utc): nothing was changed" ;;
  expose) # routeTraffic hook: ONLY sets the temporary allocation. Re-reads the preconditions immediately before.
    load_inputs mutating; verify_pair; check_runtime; confirm "route a limited sample of production traffic to staging"
    route_params; route_tail
    OWNS_RULE=yes; arm_containment   # armed only now: only a rule this process may have set can be cleared by it
    az webapp traffic-routing set -g "$RESOURCE_GROUP" -n "$APP_NAME" --distribution staging="$P"
    rc=0; routing_state || rc=$?; [ "$rc" = 1 ] || die "the allocation was set but is not visible as an active readable rule (code $rc)"
    echo "ROUTE_CONFIGURED_UTC=$(utc): staging=$P; no traffic has been sampled yet"
    write_ownership "$P"
    trap - EXIT ;;
  sample) # postRouteTraffic hook: observe the already-configured rule with fixed bounded sampling
    # Failure containment needs valid CURRENT-RUN ownership evidence (the artifact written by expose); otherwise read-only.
    if ownership_valid; then load_inputs mutating; confirm "contain the allocation this run set if sampling fails"; OWNS_RULE=yes
    else load_inputs; echo "No valid ownership evidence for this run and target: sampling is read-only and will not clear routing"; fi
    arm_containment
    verify_pair; route_params
    rc=0; routing_state || rc=$?; [ "$rc" = 1 ] || die "no readable active routing rule to observe (code $rc)"
    need_marker "$PRODUCTION_URL" "$BASE" production
    sample_run ;;
  route) # compatibility: check + expose + sample in one process
    load_inputs mutating; verify_pair; check_runtime; confirm "route a limited sample of production traffic to staging"
    route_params; route_tail
    OWNS_RULE=yes; arm_containment
    az webapp traffic-routing set -g "$RESOURCE_GROUP" -n "$APP_NAME" --distribution staging="$P"
    echo "ROUTE_CONFIGURED_UTC=$(utc): staging=$P"
    sample_run ;;
  check-promote) # read-only preflight for the preDeploy hook
    load_inputs mutating; verify_pair; check_runtime; promote_checks
    echo "PROMOTE_PREFLIGHT_OK_UTC=$(utc): nothing was changed" ;;
  promote)
    load_inputs mutating; verify_pair; check_runtime; confirm "swap staging into production"
    promote_checks
    az webapp deployment slot swap -g "$RESOURCE_GROUP" -n "$APP_NAME" --slot staging --target-slot production
    echo "PROMOTED_UTC=$(utc)" ;;
  clear-routing) # routeTraffic hook, a separate step that runs only after the swap step succeeded; does not infer swap state
    load_inputs mutating; confirm "clear all routing rules"
    az webapp traffic-routing clear -g "$RESOURCE_GROUP" -n "$APP_NAME"
    rc=0; routing_state || rc=$?; [ "$rc" = 0 ] || die "routing rule remains or output unreadable (code $rc)"
    echo "ROUTING_CLEARED_UTC=$(utc)" ;;
  report-state) # read-only handler output; best effort, always exits 0 after the inputs are accepted
    load_inputs
    echo "REPORT (${REPORT_CONTEXT:-unspecified}) $(utc): read-only; nothing was retried, rolled back or cleared"
    rc=0; routing_state || rc=$?; echo "routing state code: $rc (0 none, 1 active rule, 2 unreadable)"
    az webapp traffic-routing show -g "$RESOURCE_GROUP" -n "$APP_NAME" || true
    echo "production marker: '$(marker "$PRODUCTION_URL" || true)'"; echo "staging marker: '$(marker "$STAGING_URL" || true)'"
    echo "An owner decides the next step; a hook handler cannot tell from this whether a swap completed. Rollback is a separate, explicitly approved command." ;;
  verify-production|validate-production)
    if [ "$cmd" = verify-production ]; then
      load_inputs mutating; verify_pair; confirm "clear all routing rules and verify production"
      az webapp traffic-routing clear -g "$RESOURCE_GROUP" -n "$APP_NAME"
    else
      load_inputs; verify_pair
      echo "READ-ONLY: checking the already-promoted application; no deployment, swap or routing changes"
    fi
    rc=0; routing_state || rc=$?; [ "$rc" = 0 ] || die "routing rule remains or output unreadable (code $rc)"
    wait_for "$PRODUCTION_URL" candidate production; validate_site "$PRODUCTION_URL" "$CAND"
    wait_for "$STAGING_URL" baseline "staging (retained baseline)"
    echo "PRODUCTION_VERIFIED_UTC=$(utc)" ;;
  seed-baseline)
    # Explicitly authorized: deploys orders-baseline to ONE named target. Overwrites whatever runs there.
    t="${1:-}"; [ "$t" = production ] || [ "$t" = staging ] || die "usage: seed-baseline production|staging"
    load_inputs mutating; verify_pair; check_runtime
    [ -n "${SEED_APPROVAL:-}" ] || die "SEED_APPROVAL=<owner approval reference> is required (typed reference, not verified here)"
    confirm "overwrite the $t slot of $APP_NAME with orders-baseline"
    rc=0; routing_state || rc=$?
    [ "$rc" = 0 ] || die "a routing rule is live or unreadable (code $rc); inspect and contain it before seeding"
    u="$(url_of "$t")"; echo "current $t marker: '$(marker "$u" || true)' (before)"
    echo "seed started $(utc) target=$RESOURCE_GROUP/$APP_NAME/$t approval=$SEED_APPROVAL"
    if [ "$t" = production ]; then az webapp deploy -g "$RESOURCE_GROUP" -n "$APP_NAME" --src-path "$PAIR_DIR/orders-baseline.zip" --type zip
    else az webapp deploy -g "$RESOURCE_GROUP" -n "$APP_NAME" --slot staging --src-path "$PAIR_DIR/orders-baseline.zip" --type zip; fi
    if [ "$t" = production ]; then restart_site; else restart_site staging; fi
    wait_for "$u" baseline "$t"; validate_site "$u" "$BASE"
    echo "BASELINE_SEEDED_UTC=$(utc) target=$t" ;;
  check-rollback) # read-only preflight (manual rollback pipeline): the rollback preconditions, nothing is changed
    load_inputs mutating; verify_pair; check_runtime; rollback_checks
    echo "ROLLBACK_PREFLIGHT_OK_UTC=$(utc): nothing was changed" ;;
  rollback)
    # Explicitly authorized: one swap that returns the retained baseline (now in staging) to production.
    load_inputs mutating; verify_pair; check_runtime
    [ -n "${ROLLBACK_APPROVAL:-}" ] || die "ROLLBACK_APPROVAL=<owner approval reference> is required (typed reference, not verified here)"
    confirm "swap slots back so production serves orders-baseline"
    rollback_checks
    echo "rollback swap started $(utc) approval=$ROLLBACK_APPROVAL"
    az webapp deployment slot swap -g "$RESOURCE_GROUP" -n "$APP_NAME" --slot staging --target-slot production
    rollback_verify
    echo "ROLLED_BACK_UTC=$(utc)  Not restored by a swap: data the candidate wrote outside the app, slot-sticky settings." ;;
  verify-rollback) # read-only: used by the pipeline AFTER its native swap task; no CONFIRM_MUTATION, nothing is changed
    load_inputs mutating; verify_pair
    echo "READ-ONLY: checking the app after the swap task; no deployment, swap or routing changes, no retry"
    rc=0; routing_state || rc=$?; [ "$rc" = 0 ] || die "a routing rule is live or unreadable after the swap (code $rc); not verified"
    rollback_verify
    echo "ROLLBACK_VERIFIED_UTC=$(utc)  Identity, build and the fixed USD order were checked. Not proven: data/schema compatibility, slot-sticky settings, telemetry health." ;;
  *) echo "usage: deploy.sh check-runtime|check-stage|stage|validate-staging|check-route|expose|sample|route|check-promote|promote|clear-routing|verify-production|validate-production|report-state|seed-baseline production|staging|check-rollback|rollback|verify-rollback" >&2; exit 2 ;;
esac
