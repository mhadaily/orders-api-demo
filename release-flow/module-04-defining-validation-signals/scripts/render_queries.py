#!/usr/bin/env python3
"""render_queries.py - fill the placeholders in queries/*.kql and print the result.

Usage:
  python3 scripts/render_queries.py --start 2026-01-01T10:00:00Z --end 2026-01-01T10:05:00Z \
      --role gmb-orders-api  [a|b|c|all]  [--policy-file F] [--release-record F] [--addendum F]

Prints ready-to-paste KQL to standard output. It changes nothing, contacts
nothing and runs nothing: KQL executes only in the portal Logs blade.
It refuses a bad UTC format, an end before the start, an empty role name and
any placeholder left in the output. Pure text substitution, stdlib only; the
.kql files remain the source you can also fill by hand.

Queries A and B (the ones whose result decides) are rendered ONLY against the
owner-approved telemetry policy: it must pass the same checks as
scripts/05-policy-gate.sh (complete, bound to releaseFlow.policy.sha256,
approved no later than baseline-confirmed), the role must equal the policy
scope, the window must start no earlier than the recorded candidate-staged
checkpoint, must have ended already and must not exceed window_minutes_max.
The policy minimum, freshness limit and a 12-character hash prefix are then
written into Query A as columns beside the counts. Query C (finding the
identity) needs no policy. Exit 4 = policy missing, incomplete or unbound.
"""
import argparse, datetime, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import validate_telemetry_policy as tp  # noqa: E402
M3 = os.path.join(os.path.dirname(HERE), "..", "module-03-staging-and-comparing-releases")

QDIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "queries")
FILES = {"c": "query-c-emitted-records.kql", "a": "query-a-comparison.kql", "b": "query-b-by-operation.kql"}
UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
ROLE = re.compile(r"^[A-Za-z0-9._-]{1,100}$")


def parse(ts, label):
    if not UTC.match(ts):
        sys.exit("ERROR: %s must look like 2026-01-31T14:05:09Z (UTC, with the Z)" % label)
    try:
        return datetime.datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        sys.exit("ERROR: %s is not a real date and time" % label)


def render(text, start, end, role, pol=None, prefix=None):
    out = (text.replace("<WINDOW_START_UTC>", start)
               .replace("<WINDOW_END_UTC>", end)
               .replace("<ACTUAL_APP_ROLE_NAME>", role))
    if pol is not None:
        out = (out.replace("<POLICY_MIN_PER_RELEASE>", str(int(pol["minimum_attributed_requests_per_release"])))
                  .replace("<POLICY_FRESHNESS_LIMIT_MIN>", str(int(pol["freshness_limit_minutes"])))
                  .replace("<POLICY_HASH_PREFIX>", prefix))
    left = re.findall(r"<[A-Z_]+>", out)
    if left:
        sys.exit("ERROR: placeholder(s) left unfilled: %s" % ", ".join(sorted(set(left))))
    return out


def stop(msgs):
    for m in msgs:
        print("PROBLEM:", m, file=sys.stderr)
    print("STOP: queries A and B are rendered only against a complete, owner-approved telemetry policy bound to the recorded policy hash. Nothing was rendered.", file=sys.stderr)
    sys.exit(4)


def load_policy(a, s, e):
    """Gate-equivalent checks, then scope and window checks. Return (values, hash prefix)."""
    rec = os.path.abspath(a.release_record or os.environ.get("RELEASE_RECORD") or os.path.join(M3, "release-record.json"))
    try:
        if a.addendum:
            path = a.addendum
            problems, pol = tp.check_policy(path, None, rec if os.path.isfile(rec) else None)
        else:
            path = a.policy_file or os.path.join(M3, "validation-policy.md")
            if not os.path.isfile(rec):
                stop(["no release record at %s" % rec])
            problems, pol = tp.check_infile_policy(path, rec)
    except OSError as err:
        stop(["cannot read the policy: %s" % err])
    if problems:
        stop(problems)
    extra = []
    if a.role != pol["telemetry_scope_app_role_name"]:
        extra.append("--role %r is outside the policy scope %r" % (a.role, pol["telemetry_scope_app_role_name"]))
    minutes = (e - s).total_seconds() / 60.0
    if minutes > int(pol["window_minutes_max"]):
        extra.append("window is %.1f minutes, longer than the policy window_minutes_max %s" % (minutes, pol["window_minutes_max"]))
    staged = tp.staged_utc_from_record(rec) if os.path.isfile(rec) else None
    if not staged:
        extra.append("the release record has no candidate-staged utc: the window cannot be tied to exposure")
    else:
        try:
            if s < tp.when(staged):
                extra.append("--start is before candidate-staged (%s)" % staged)
        except ValueError:
            extra.append("candidate-staged utc in the release record is not a valid UTC value")
    if e > datetime.datetime.utcnow():
        extra.append("--end is in the future: the window must have ended before the query runs")
    if extra:
        stop(extra)
    return pol, tp.sha256_of(path)[:12]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--start", required=True, help="WINDOW_START_UTC, e.g. 2026-01-31T14:05:09Z")
    ap.add_argument("--end", required=True, help="WINDOW_END_UTC")
    ap.add_argument("--role", required=True, help="the AppRoleName value the owner's policy names (Query A, B and C filter on it; Query C does not project it)")
    ap.add_argument("--policy-file", help="Module 3 validation-policy.md (default: Module 3's)")
    ap.add_argument("--release-record", help="release record (default: $RELEASE_RECORD, else Module 3's release-record.json)")
    ap.add_argument("--addendum", help="a later, separate telemetry-policy.md (not the policy that gated exposure)")
    ap.add_argument("which", nargs="?", default="all", choices=["a", "b", "c", "all"])
    a = ap.parse_args()
    s, e = parse(a.start, "--start"), parse(a.end, "--end")
    if e < s:
        sys.exit("ERROR: --end is before --start")
    if not ROLE.match(a.role):
        sys.exit("ERROR: --role has unexpected characters")
    keys = ["c", "a", "b"] if a.which == "all" else [a.which]
    pol, prefix = None, None
    if any(k in ("a", "b") for k in keys):
        pol, prefix = load_policy(a, s, e)
    for key in keys:
        with open(os.path.join(QDIR, FILES[key])) as fh:
            print(render(fh.read(), a.start, a.end, a.role, pol if key in ("a", "b") else None, prefix))
        print()


if __name__ == "__main__":
    main()
