#!/usr/bin/env python3
"""Check captures/captures.manifest.json and PNG files (offline).

pending   -> the PNG must NOT exist (an undocumented image is not evidence)
captured  -> PNG exists, is a real PNG >= minimum size, matches recorded sha256,
             and carries complete metadata.
Exit: 0 consistent; 1 problems; 2 unreadable manifest; 3 pending and --require-complete.
Cannot judge whether an image is genuine. Never generates images. stdlib only.
"""
import hashlib, json, os, re, struct, sys

HERE = os.path.dirname(os.path.abspath(__file__))
CAP = os.path.join(os.path.dirname(HERE), "captures")
MODULE = "module-03-staging-and-comparing-releases"
EXPECTED = ("production-baseline-marker.png", "staging-slot-list.png", "staging-candidate-validation.png",
            "routing-sample-counts.png", "swap-result-markers.png", "pinned-client-check.png")
META = ("capturedOn", "capturedBy", "evidenceKind", "sourceReference", "sha256", "width", "height")


def png_size(path):
    with open(path, "rb") as f:
        h = f.read(24)
    if h[:8] != b"\x89PNG\r\n\x1a\n" or h[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", h[16:24])


def main(argv):
    req = "--require-complete" in argv
    try:
        m = json.load(open(os.path.join(CAP, "captures.manifest.json")))
    except (OSError, ValueError) as e:
        print("cannot read manifest:", e, file=sys.stderr)
        return 2
    p, pending = [], 0
    if m.get("module") != MODULE:
        p.append("manifest module mismatch")
    caps = m.get("captures", [])
    if tuple(c.get("file") for c in caps) != EXPECTED:
        p.append("manifest must list exactly %s" % (EXPECTED,))
    mind = m.get("minimumDimensions", {})
    for c in caps:
        f = c.get("file", "?")
        path = os.path.join(CAP, f)
        st = c.get("status")
        if st == "pending":
            pending += 1
            if os.path.exists(path):
                p.append("%s: status pending but a file exists (document it or remove it)" % f)
        elif st == "captured":
            cap = c.get("capture", {})
            for k in META:
                if not cap.get(k):
                    p.append("%s: capture.%s missing" % (f, k))
            if not os.path.exists(path):
                p.append("%s: captured but file missing" % f)
                continue
            sz = png_size(path)
            if not sz:
                p.append("%s: not a PNG" % f)
                continue
            if sz[0] < mind.get("width", 0) or sz[1] < mind.get("height", 0):
                p.append("%s: smaller than minimum dimensions" % f)
            if hashlib.sha256(open(path, "rb").read()).hexdigest() != cap.get("sha256"):
                p.append("%s: sha256 mismatch" % f)
            if not re.match(r"^\d{4}-\d{2}-\d{2}$", str(cap.get("capturedOn", ""))):
                p.append("%s: capturedOn must be YYYY-MM-DD" % f)
        else:
            p.append("%s: status must be pending or captured" % f)
    for x in p:
        print("PROBLEM:", x)
    if p:
        return 1
    if pending and req:
        print("%d capture(s) still pending" % pending)
        return 3
    print("OK (%d pending, %d captured)" % (pending, len(caps) - pending))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
