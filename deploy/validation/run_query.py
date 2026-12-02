#!/usr/bin/env python3
"""Run one deploy/validation/templates/*.kql file against Application Insights (read-only).

Substitutes the <PLACEHOLDERS> (criteria come from criteria.illustrative.json), runs
`az monitor app-insights query`, saves the raw JSON next to --save (optional) and prints a readable table.
Needs `az login` with read access to the component. No secrets are read or printed.
For paste-ready Portal queries, use deploy/queries/validation-*.kql instead.
"""
import argparse, json, subprocess, sys
from datetime import datetime, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def render(name, args, crit):
    text = (ROOT / "deploy/validation/templates" / f"{name}.kql").read_text()
    values = {"WINDOW_START_UTC": args.start, "WINDOW_END_UTC": args.end,
              "RELEASE_IDS": json.dumps(args.release or []),
              "IDENTITY_KEY": args.identity_key or crit["IDENTITY_KEY"],
              "MIN_READINESS": crit["MIN_READINESS"], "MIN_PER_CURRENCY": crit["MIN_PER_CURRENCY"],
              "MAX_AGE_MIN": crit["MAX_AGE_MIN"]}
    for k, v in values.items():
        text = text.replace(f"<{k}>", str(v))
    import re
    if re.search(r"<[A-Z_]+>", text):
        sys.exit("unreplaced placeholder: " + re.search(r"<[A-Z_]+>", text).group(0))
    return text


def table(cols, rows):
    w = [max(len(str(c)), *(len(str(r[i])) for r in rows)) if rows else len(str(c)) for i, c in enumerate(cols)]
    line = lambda r: "  ".join(str(x).ljust(w[i]) for i, x in enumerate(r))
    return "\n".join([line(cols), line(["-" * n for n in w]), *(line(r) for r in rows)])


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("query", choices=["validation-records", "validation-operations", "validation-comparison", "validation-insufficient"])
    ap.add_argument("--app", default="appi-ps-orders-mh-2026")
    ap.add_argument("--resource-group", default="rg-ps-release-rollback")
    ap.add_argument("--start", required=True, help="UTC, e.g. 2026-12-01T23:55:00Z")
    ap.add_argument("--end", required=True)
    ap.add_argument("--release", action="append", help="repeat; omit for every release")
    ap.add_argument("--identity-key", help="diagnostic only: map identity from another custom dimension")
    ap.add_argument("--save", help="write raw JSON result here")
    ap.add_argument("--print-query", action="store_true")
    a = ap.parse_args()
    if not a.start.strip() or not a.end.strip():
        ap.error("START or END is empty. Set START before sending the requests and END afterwards in the same terminal; do not guess the request window.")
    try:
        start = datetime.fromisoformat(a.start.replace("Z", "+00:00"))
        end = datetime.fromisoformat(a.end.replace("Z", "+00:00"))
    except ValueError:
        ap.error("--start and --end must be UTC timestamps, e.g. 2026-12-02T01:23:27Z.")
    if any(value.tzinfo is None or value.utcoffset() != timedelta(0) for value in (start, end)):
        ap.error("--start and --end must include the UTC timezone (Z or +00:00).")
    if start >= end:
        ap.error("--start must be earlier than --end; preserve the actual request window.")
    crit = json.loads((ROOT / "deploy/validation/criteria.illustrative.json").read_text())["criteria"]
    q = render(a.query, a, crit)
    if a.print_query:
        print(q)
        return 0
    r = subprocess.run(["az", "monitor", "app-insights", "query", "--app", a.app, "-g", a.resource_group,
                        "--analytics-query", q, "-o", "json"], capture_output=True, text=True)
    if r.returncode:
        print(r.stderr, file=sys.stderr)
        return r.returncode
    data = json.loads(r.stdout)
    if a.save:
        Path(a.save).write_text(json.dumps(data, indent=2) + "\n")
    t = data["tables"][0]
    print(table([c["name"] for c in t["columns"]], t["rows"]))
    print(f"\nrows: {len(t['rows'])}  (query run {__import__('datetime').datetime.now(__import__('datetime').timezone.utc):%Y-%m-%dT%H:%M:%SZ})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
