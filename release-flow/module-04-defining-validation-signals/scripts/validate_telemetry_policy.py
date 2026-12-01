#!/usr/bin/env python3
"""validate_telemetry_policy.py <file> [--in-file] [--baseline-deploy] [--template] [--release-record FILE] [--now UTC]

The telemetry evidence policy is what the OWNER approves BEFORE the candidate
is exposed: telemetry scope, evidence window, minimum sample, freshness limit,
a named decision owner, who approved it and when. This checker cannot know
whether a person really approved anything. A refusal means STOP: do not
deploy, expose or promote.

Two forms, same fields:

  --in-file  (CANONICAL for this course)  <policy-file>
      An owner-approved '## Telemetry evidence policy' section INSIDE the
      Module 3 validation-policy.md (or the file named by POLICY_FILE). It is
      bound to the policy hash recorded in the release record before the baseline deployment: the file's SHA-256
      must equal releaseFlow.policy.sha256 (recorded BEFORE the baseline is
      deployed or observed, so before any exposure) and approved_utc must be no later than the
      baseline-confirmed checkpoint. --release-record is REQUIRED. A policy that
      was edited after its hash was recorded is refused: never retrofit it.

  (default)  <telemetry-policy.md>   ADDENDUM (compatibility form)
      A separate file bound by policy_sha256 to the policy on disk. It is a
      LATER addendum: it is not part of the policy hash that was recorded and it
      was NOT used to gate any earlier exposure. Label it that way.

  --baseline-deploy  (in-file only) used by the baseline deploy, which happens
      BEFORE the baseline-confirmed checkpoint can be recorded: an empty
      baseline-confirmed utc is tolerated. The owner-approved policy hash MUST
      already be recorded and equal the file's hash (missing or mismatched
      hash stops). Everything else (policy complete and approved, any
      recorded utc) is still enforced. Candidate deploy, probe, promotion and results never use it.

Exit: 0 complete; 1 problems; 2 file missing or unreadable (treated as: no
approved policy exists). stdlib only; contacts nothing.
"""
import datetime, hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
MODULE = os.path.dirname(HERE)
KEYS = ("policy_file", "policy_sha256",
        "telemetry_scope_workspace_label", "telemetry_scope_app_role_name",
        "telemetry_scope_release_identity_field",
        "window_rule", "window_minutes_max",
        "minimum_attributed_requests_per_release", "freshness_limit_minutes",
        "decision_owner", "approved_by", "approved_utc", "approval_reference")
IN_KEYS = tuple(k for k in KEYS if k not in ("policy_file", "policy_sha256"))
SECTION_HEADING = re.compile(r"^(#{2,4})\s+Telemetry evidence policy\s*$", re.I)
INT_KEYS = ("window_minutes_max", "minimum_attributed_requests_per_release", "freshness_limit_minutes")
NAME_KEYS = ("decision_owner", "approved_by")
DENY = {"tbd", "tba", "todo", "unassigned", "unknown", "none", "n/a", "na", "null", "nil", "owner",
        "example", "placeholder", "pending", "open", "-", "?", "changeme", "xxx", "name", "your-name",
        "not-set", "notset", "default", "required"}
NOT_A_PERSON = {"copilot", "assistant", "agent", "bot", "ai", "claude", "gpt", "llm", "automation",
                "script", "auto", "system", "model", "demo", "engineer"}
KV = re.compile(r"^([a-z0-9_]+):[ \t]*(.*)$")
UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
M3_POLICY = os.path.normpath(os.path.join(MODULE, "..", "module-03-staging-and-comparing-releases", "validation-policy.md"))


def parse_file(path):
    vals, dup = {}, []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            m = KV.match(line)
            if m:
                if m.group(1) in vals:
                    dup.append(m.group(1))
                vals[m.group(1)] = m.group(2).strip()
    return vals, dup


def parse_section(path):
    """Return (values, duplicate keys, number of '## Telemetry evidence policy' sections).
    Only lines inside the section are read; it ends at the next heading of the same or higher level
    (so a separate '## Post-recovery observation policy' section is never read here)."""
    vals, dup, found, level, inside = {}, [], 0, None, False
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            m = SECTION_HEADING.match(line.strip())
            if m:
                found += 1
                inside, level = True, len(m.group(1))
                continue
            if not inside:
                continue
            h = re.match(r"^(#{1,6})\s", line)
            if h and len(h.group(1)) <= level:
                inside = False
                continue
            s2 = re.sub(r"^[*\-]\s+", "", line.strip()).replace("`", "")
            m2 = KV.match(s2)
            if m2:
                if m2.group(1) in vals:
                    dup.append(m2.group(1))
                vals[m2.group(1)] = m2.group(2).strip()
    return vals, dup, found


def when(s):
    return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ")


def sha256_of(path):
    with open(path, "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


def checkpoint_utc(path, cid):
    """Return the checkpoint utc string, '' if not yet set, None if the record is unreadable or has no such checkpoint."""
    try:
        with open(path, encoding="utf-8") as fh:
            rec = json.load(fh)
        for c in rec["releaseFlow"]["checkpoints"]:
            if c.get("id") == cid:
                return str(c.get("utc") or "")
        return None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def staged_utc_from_record(path):
    return checkpoint_utc(path, "candidate-staged")


def recorded_policy(path):
    """Return (file, sha256) of releaseFlow.policy in the release record, or (None, None)."""
    try:
        with open(path, encoding="utf-8") as fh:
            pol = json.load(fh)["releaseFlow"]["policy"]
        return str(pol.get("file") or ""), str(pol.get("sha256") or "")
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None, None


def check_values(v, now=None, release_record=None, keys=KEYS, addendum=True):
    """Return a list of problems for already-parsed values (empty list = complete).
    addendum=False skips the policy_sha256 binding (in-file form: bound through the release record)."""
    p = []
    for k in keys:
        if k not in v:
            p.append("missing key: %s" % k)
    if p:
        return p
    for k in keys:
        val = v[k]
        if val == "" or re.search(r"[<>]", val):
            p.append("%s is empty or still a placeholder" % k)
        elif val.strip().lower() in DENY:
            p.append("%s is a non-answer (%r); the owner must supply a real value" % (k, val))
    for k in INT_KEYS:
        if not re.match(r"^[1-9][0-9]*$", v[k]):
            p.append("%s must be a whole number of at least 1" % k)
    for k in NAME_KEYS:
        tokens = set(re.split(r"[^a-z0-9]+", v[k].lower()))
        if tokens & NOT_A_PERSON:
            p.append("%s must name a person or accountable role, not an automated or generic actor (%r)" % (k, v[k]))
    if len(v["window_rule"]) < 10:
        p.append("window_rule must describe the window in a sentence")
    if len(v["approval_reference"]) < 3:
        p.append("approval_reference must identify where the approval is recorded")
    # --- addendum form: bound to the real Module 3 policy by hash ---
    if addendum:
        pol = os.path.normpath(os.path.join(MODULE, v["policy_file"]))
        if not os.path.isfile(pol):
            p.append("policy_file does not exist: %s" % v["policy_file"])
        elif not re.match(r"^[0-9a-f]{64}$", v["policy_sha256"]):
            p.append("policy_sha256 must be 64 lowercase hex characters")
        elif sha256_of(pol) != v["policy_sha256"]:
            p.append("policy_sha256 does not equal the SHA-256 of %s now; the approval was given for a different policy" % v["policy_file"])
        # the addendum is only meaningful for the policy whose hash the release record froze
        if not release_record:
            p.append("a release record is REQUIRED for the addendum form (RELEASE_RECORD / --release-record): the base policy hash must equal releaseFlow.policy.sha256")
        else:
            rfile, rsha = recorded_policy(release_record)
            if rfile is None:
                p.append("release record %s is unreadable or has no releaseFlow.policy" % release_record)
            elif not re.match(r"^[0-9a-f]{64}$", rsha):
                p.append("releaseFlow.policy.sha256 in the release record is empty or not 64 hex characters")
            else:
                if os.path.isfile(pol) and sha256_of(pol) != rsha:
                    p.append("base policy %s does not equal releaseFlow.policy.sha256 in the release record (recorded %s..., now %s...): the addendum applies to a different policy than the one recorded" % (v["policy_file"], rsha[:12], sha256_of(pol)[:12]))
                if rfile and os.path.basename(rfile) != os.path.basename(pol):
                    p.append("release record names policy file %r but the addendum is bound to %r" % (rfile, os.path.basename(pol)))
    # --- approval time ---
    approved = None
    if not UTC.match(v["approved_utc"]):
        p.append("approved_utc must look like 2026-01-31T14:05:09Z")
    else:
        try:
            approved = when(v["approved_utc"])
        except ValueError:
            p.append("approved_utc is not a real date and time")
    if approved is not None:
        now_dt = now or datetime.datetime.utcnow()
        if approved > now_dt:
            p.append("approved_utc is in the future")
    if release_record and approved is not None:
        staged = checkpoint_utc(release_record, "candidate-staged")
        if staged is None:
            p.append("release record %s is unreadable or has no candidate-staged checkpoint" % release_record)
        elif staged:
            try:
                if approved > when(staged):
                    p.append("approved_utc (%s) is after candidate-staged (%s): approval must come BEFORE exposure" % (v["approved_utc"], staged))
            except ValueError:
                p.append("candidate-staged utc in the release record is not a valid UTC value: %r" % staged)
    return p


def check_policy(path, now=None, release_record=None):
    """Return (problems, values). Raises OSError when the file cannot be read."""
    v, dup = parse_file(path)
    p = ["duplicate key: %s" % k for k in dup]
    p += check_values(v, now, release_record)
    return p, v


def check_infile_policy(path, release_record, now=None, baseline_deploy=False):
    """In-file form. Return (problems, values). Raises OSError when the file cannot be read."""
    v, dup, found = parse_section(path)
    p = []
    if found == 0:
        return ["no '## Telemetry evidence policy' section in %s: the owner must add and approve it (copy telemetry-evidence-policy-section.template.md) BEFORE Module 3 records the policy hash. Never add it after the hash was recorded." % os.path.basename(path)], v
    if found > 1:
        p.append("more than one '## Telemetry evidence policy' section: exactly one is allowed")
    p += ["duplicate key: %s" % k for k in dup]
    p += check_values(v, now, None, keys=IN_KEYS, addendum=False)
    # --- frozen-hash binding ---
    if not release_record:
        p.append("a release record is REQUIRED for the in-file form (RELEASE_RECORD): the approval can only be tied to the policy hash recorded in it before the baseline was deployed or observed")
        return p, v
    rfile, rsha = recorded_policy(release_record)
    if rfile is None:
        p.append("release record %s is unreadable or has no releaseFlow.policy" % release_record)
        return p, v
    if not re.match(r"^[0-9a-f]{64}$", rsha):
        p.append("releaseFlow.policy.sha256 in the release record is empty or not 64 hex characters: the owner-approved policy's hash must be recorded BEFORE the baseline deploy (and before any exposure); with nothing recorded the policy could change after approval unnoticed")
    elif sha256_of(path) != rsha:
        p.append("policy file changed since its hash was recorded (recorded %s..., now %s...). Never retrofit a policy after its hash was recorded: start a new approved release record, or use a properly described later addendum (not the policy that gated exposure)" % (rsha[:12], sha256_of(path)[:12]))
    if rfile and os.path.basename(rfile) != os.path.basename(path):
        p.append("release record names policy file %r but the gate read %r" % (rfile, os.path.basename(path)))
    base = checkpoint_utc(release_record, "baseline-confirmed")
    if base is None:
        p.append("release record has no baseline-confirmed checkpoint")
    elif not base:
        if not baseline_deploy:
            p.append("baseline-confirmed checkpoint has no UTC: record it from the real baseline observation (after the baseline is confirmed in production) and before the candidate is deployed or exposed")
    elif UTC.match(v.get("approved_utc", "")):
        try:
            if when(v["approved_utc"]) > when(base):
                p.append("approved_utc (%s) is after baseline-confirmed (%s): the owner must approve the policy BEFORE its hash is recorded and before any exposure" % (v["approved_utc"], base))
        except ValueError:
            p.append("baseline-confirmed utc in the release record is not a valid UTC value: %r" % base)
    staged = checkpoint_utc(release_record, "candidate-staged")
    if staged and UTC.match(v.get("approved_utc", "")):
        try:
            if when(v["approved_utc"]) > when(staged):
                p.append("approved_utc (%s) is after candidate-staged (%s)" % (v["approved_utc"], staged))
        except ValueError:
            p.append("candidate-staged utc in the release record is not a valid UTC value: %r" % staged)
    return p, v


def main(argv):
    args, rr, now, i = [], None, None, 0
    template = "--template" in argv
    infile = "--in-file" in argv
    baseline_deploy = "--baseline-deploy" in argv
    while i < len(argv):
        a = argv[i]
        if a == "--release-record" and i + 1 < len(argv):
            rr = argv[i + 1]; i += 2; continue
        if a == "--now" and i + 1 < len(argv):
            now = when(argv[i + 1]); i += 2; continue
        if not a.startswith("--"):
            args.append(a)
        i += 1
    if len(args) != 1:
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 2
    if infile:
        try:
            if template:
                v, dup, found = parse_section(args[0])
                p = ["duplicate key: %s" % k for k in dup] + ["missing key: %s" % k for k in IN_KEYS if k not in v]
                if found != 1:
                    p.append("expected exactly one '## Telemetry evidence policy' section, found %d" % found)
                for x in p:
                    print("PROBLEM:", x)
                print("OK section template has all %d keys" % len(IN_KEYS) if not p else "template problems found")
                return 1 if p else 0
            p, v = check_infile_policy(args[0], rr, now, baseline_deploy)
        except OSError as e:
            print("STOP: no approved telemetry policy: cannot read %s (%s)" % (args[0], e), file=sys.stderr)
            return 2
        for x in p:
            print("PROBLEM:", x)
        if p:
            print("STOP: the in-file telemetry evidence policy is not complete, approved and bound to the recorded policy hash. Do not deploy, expose or promote the candidate.")
            return 1
        print("OK in-file telemetry evidence policy complete (owner: %s; approved %s). policy file sha256 %s equals releaseFlow.policy.sha256" % (v["decision_owner"], v["approved_utc"], sha256_of(args[0])))
        print("Policy source: in-file section of %s, approved no later than baseline-confirmed. This checks completeness and consistency only; it cannot confirm a person approved it." % os.path.basename(args[0]))
        return 0
    try:
        v, dup = parse_file(args[0])
    except OSError as e:
        print("STOP: no approved telemetry policy: cannot read %s (%s)" % (args[0], e), file=sys.stderr)
        return 2
    if template:
        p = ["duplicate key: %s" % k for k in dup] + ["missing key: %s" % k for k in KEYS if k not in v]
        for x in p:
            print("PROBLEM:", x)
        print("OK template has all %d keys" % len(KEYS) if not p else "template problems found")
        return 1 if p else 0
    p = ["duplicate key: %s" % k for k in dup] + check_values(v, now, rr)
    for x in p:
        print("PROBLEM:", x)
    if p:
        print("STOP: the telemetry policy is not complete and approved. Do not deploy, expose or promote the candidate.")
        return 1
    print("OK telemetry policy complete (owner: %s; approved %s). sha256 %s" % (v["decision_owner"], v["approved_utc"], sha256_of(args[0])))
    print("Policy source: ADDENDUM (separate file). It is NOT part of the validation policy hash recorded before the baseline deployment and was not used to gate any earlier exposure; describe it as a later addendum.")
    print("This checks completeness and consistency only; it cannot confirm a person approved it.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
