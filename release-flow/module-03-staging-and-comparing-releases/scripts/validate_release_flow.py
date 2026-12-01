#!/usr/bin/env python3
"""Offline structural check of a Module 3 release record's releaseFlow section.

  python3 scripts/validate_release_flow.py [FILE]         # structure only (template ok)
      # FILE is optional: default is $RELEASE_RECORD (the selected record), else ./release-record.json.
      # The record actually checked is printed to stderr as 'RECORD: <abs path>'.
  python3 scripts/validate_release_flow.py FILE --through <checkpoint-id>
      # checkpoints up to and including <id> must be filled (UTC, markers); later ones are not
      # checked. ids: baseline-confirmed candidate-staged staging-validated promotion-decided
      # promoted production-verified. baseline-confirmed stagingMarker may be "not-checked".
      # policy/candidate sha256 required from baseline-confirmed; exposureSample from
      # promotion-decided; affinityCheck.markerReturned at production-verified.
  python3 scripts/validate_release_flow.py FILE --through <id> --policy-file validation-policy.md
      # also require releaseFlow.policy.sha256 == SHA-256 of that file (used by 05-policy-gate.sh)
  python3 scripts/validate_release_flow.py FILE --pre-baseline --policy-file validation-policy.md
      # PRE-BASELINE gate (used by 05-policy-gate.sh --pre-baseline, before the baseline is seeded,
      # observed or the candidate staged): policy, baselineArtifact and candidateArtifact sha256 must
      # be recorded, policy.sha256 must equal the file, and no checkpoint from promotion-decided on
      # may be filled (a record that already carries a promotion belongs to a finished run: preserve
      # it and start a new record). Checkpoints before that may be empty or filled.
  python3 scripts/validate_release_flow.py FILE --pre-stage --policy-file validation-policy.md
      # CANDIDATE-STAGE gate (05-policy-gate.sh --pre-stage; guard-pre-stage.sh and 21): everything
      # --pre-baseline requires, PLUS baseline-confirmed filled from the real observation
      # (valid UTC, productionMarker orders-baseline), PLUS every checkpoint from candidate-staged
      # on still EMPTY (the candidate is not yet staged; if it is, do not deploy again).
  python3 scripts/validate_release_flow.py FILE --filled   # alias: --through production-verified

Exit 0 ok, 1 problems, 2 usage/unreadable. Standard library only (py 3.6+).
Proves the record is well-formed. It does NOT prove anything about Azure.
"""
import hashlib, json, os, re, sys

CHECKPOINTS = ["baseline-confirmed", "candidate-staged", "staging-validated",
               "promotion-decided", "promoted", "production-verified"]
MARKERS = ("orders-baseline", "orders-candidate")
SHA = re.compile(r"^[0-9a-f]{64}$")
UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
NAME = re.compile(r"^[A-Za-z0-9_.:\-]+$")  # setting NAME: no '=', no spaces => no value pasted


def check(rec, through=None, policy_file=None, pre_baseline=False, pre_stage=False):
    """through = index into CHECKPOINTS (or None for structure only)."""
    p = []
    t = -1 if through is None else through
    if not isinstance(rec, dict):
        return ["top level must be an object"]
    if "targetFit" not in rec:
        p.append("missing targetFit (keep the Module 1 section)")
    rf = rec.get("releaseFlow")
    if not isinstance(rf, dict):
        return p + ["missing releaseFlow object"]
    for k in ("policy", "candidateArtifact", "baselineArtifact", "slotStickySettingNames",
              "checkpoints", "exposureSample", "affinityCheck"):
        if k not in rf:
            p.append("releaseFlow." + k + " missing")
    cps = rf.get("checkpoints")
    if isinstance(cps, list):
        ids = [c.get("id") if isinstance(c, dict) else None for c in cps]
        if ids != CHECKPOINTS:
            p.append("checkpoint ids must be exactly %s" % CHECKPOINTS)
        for i, c in enumerate(cps):
            if not isinstance(c, dict) or i > t:
                continue  # later checkpoints are not checked
            cid = c.get("id")
            if not UTC.match(c.get("utc", "")):
                p.append("checkpoint %s: utc must be YYYY-MM-DDTHH:MM:SSZ" % cid)
            if c.get("productionMarker") not in MARKERS:
                p.append("checkpoint %s: productionMarker must be one of %s" % (cid, MARKERS))
            ok_staging = MARKERS + (("not-checked",) if cid == "baseline-confirmed" else ())
            if c.get("stagingMarker") not in ok_staging:
                p.append("checkpoint %s: stagingMarker must be one of %s" % (cid, ok_staging))
        filled = [c.get("utc") for i, c in enumerate(cps) if isinstance(c, dict) and i <= t and UTC.match(c.get("utc", ""))]
        if filled != sorted(filled):
            p.append("checkpoint utc values must not go backwards in checkpoint order")
    else:
        p.append("checkpoints must be a list")
    names = rf.get("slotStickySettingNames")
    if not isinstance(names, list):
        p.append("slotStickySettingNames must be a list")
    else:
        for n in names:
            if not isinstance(n, str) or not NAME.match(n):
                p.append("slotStickySettingNames must hold setting NAMES only (bad entry: %r)" % (n if len(str(n)) < 20 else "<long>"))
    for key in ("policy", "candidateArtifact", "baselineArtifact"):
        d = rf.get(key)
        if not isinstance(d, dict):
            continue
        v = d.get("sha256", "")
        required = key != "baselineArtifact" and t >= 0
        if (required or v) and not SHA.match(v if isinstance(v, str) else ""):
            p.append("%s.sha256 must be 64 lowercase hex" % key)
    if policy_file is not None:
        try:
            h = hashlib.sha256(open(policy_file, "rb").read()).hexdigest()
        except OSError as e:
            h = None
            p.append("cannot read policy file %s: %s" % (policy_file, e))
        pol = rf.get("policy")
        if h and (not isinstance(pol, dict) or pol.get("sha256") != h):
            p.append("policy.sha256 does not equal the SHA-256 of %s (edited after the hash was recorded, or not recorded)" % policy_file)
    if pre_baseline:
        if policy_file is None:
            p.append("--pre-baseline needs --policy-file")
        for key in ("policy", "baselineArtifact", "candidateArtifact"):
            d = rf.get(key)
            v = d.get("sha256", "") if isinstance(d, dict) else ""
            if not (isinstance(v, str) and SHA.match(v)):
                p.append("%s.sha256 must be recorded (64 lowercase hex) BEFORE the baseline is deployed or observed" % key)
        if isinstance(cps, list):
            for c in cps:
                if isinstance(c, dict) and c.get("id") in CHECKPOINTS[3:] and (c.get("utc") or c.get("productionMarker") or c.get("stagingMarker")):
                    p.append("checkpoint %s is already filled: this record belongs to a finished run. Preserve it (rename or move it) and start a NEW record; never overwrite completed evidence" % c.get("id"))
    if pre_stage:
        # CANDIDATE-STAGE gate: baseline-confirmed (real observation) is filled and production was the
        # baseline; nothing from candidate-staged on is filled yet (the candidate is not staged/recorded).
        if isinstance(cps, list) and cps and isinstance(cps[0], dict):
            if cps[0].get("productionMarker") != "orders-baseline":
                p.append("baseline-confirmed.productionMarker must be orders-baseline before the candidate is staged")
        if isinstance(cps, list):
            for c in cps:
                if isinstance(c, dict) and c.get("id") in CHECKPOINTS[1:] and (c.get("utc") or c.get("productionMarker") or c.get("stagingMarker")):
                    p.append("checkpoint %s is already filled: the candidate is staged or this record belongs to a finished run. Do not deploy again; preserve it and start a NEW record" % c.get("id"))
    ex = rf.get("exposureSample")
    if isinstance(ex, dict) and t >= CHECKPOINTS.index("promotion-decided"):
        c = ex.get("counts") or {}
        try:
            if sum(int(c[m]) for m in MARKERS) != int(ex["requests"]):
                p.append("exposureSample counts do not add up to requests")
        except (KeyError, TypeError, ValueError):
            p.append("exposureSample requests/counts must be integers")
    af = rf.get("affinityCheck")
    if t == len(CHECKPOINTS) - 1 and isinstance(af, dict) and af.get("markerReturned") not in MARKERS:
        p.append("affinityCheck.markerReturned must be one of %s" % (MARKERS,))
    return p


def main(argv):
    through, args, i, policy_file, pre, stage = None, [], 0, None, False, False
    while i < len(argv):
        a = argv[i]
        if a in ("-h", "--help"):
            print(__doc__)
            return 0
        elif a == "--pre-baseline":
            pre = True
        elif a == "--pre-stage":
            pre = True; stage = True; through = 0
        elif a == "--filled":
            through = len(CHECKPOINTS) - 1
        elif a == "--policy-file" and i + 1 < len(argv):
            policy_file = argv[i + 1]; i += 1
        elif a == "--through" and i + 1 < len(argv) and argv[i + 1] in CHECKPOINTS:
            through = CHECKPOINTS.index(argv[i + 1]); i += 1
        elif a.startswith("-"):
            print(__doc__, file=sys.stderr)
            return 2
        else:
            args.append(a)
        i += 1
    if len(args) > 1:
        print(__doc__, file=sys.stderr)
        return 2
    # The selected record is the single source of truth: an explicit path, else $RELEASE_RECORD,
    # else this module's release-record.json. The record actually checked is always printed.
    path = os.path.abspath(args[0] if args else (os.environ.get("RELEASE_RECORD") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "release-record.json")))
    try:
        rec = json.load(open(path))
    except (OSError, ValueError) as e:
        print("cannot read %s: %s" % (path, e), file=sys.stderr)
        return 2
    print("RECORD: %s" % path, file=sys.stderr)
    probs = check(rec, through, policy_file, pre, stage)
    for x in probs:
        print("PROBLEM:", x)
    print("OK" if not probs else "%d problem(s)" % len(probs))
    return 1 if probs else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
