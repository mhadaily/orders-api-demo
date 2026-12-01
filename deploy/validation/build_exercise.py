#!/usr/bin/env python3
"""Build the two ISOLATED Module 4 exercise artifacts from the CURRENT checkout (local only).

  baseline  : ReleaseVariant=baseline                       marker m4-exercise-baseline
  candidate : ReleaseVariant=candidate + SeededDefect=true  marker m4-exercise-candidate-seeded-defect

These are NEW controlled artifacts. They are not the Module 3 pair (orders-baseline /
orders-candidate), not retained pair 68 and not defective pair 59. They are never deployed to
Azure by this course; run_exercise.py runs them on localhost. Output: <out>/<name>/ (published
app folder) and <out>/exercise-manifest.json (source commit, dirty flag, SHA-256 of the files
/release/build reports). Refuses to overwrite. No network except `dotnet restore`.
"""
import argparse, hashlib, json, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VARIANTS = {
    "baseline": {"marker": "m4-exercise-baseline", "props": ["-p:ReleaseVariant=baseline"]},
    "candidate": {"marker": "m4-exercise-candidate-seeded-defect",
                  "props": ["-p:ReleaseVariant=candidate", "-p:SeededDefect=true"]},
}
BUILD_FILES = ["release-marker.txt", "Orders.Api.dll", "Orders.Contracts.dll",
               "Orders.Api.deps.json", "Orders.Api.runtimeconfig.json"]


def sha(p: Path) -> str:
    return hashlib.sha256(p.read_bytes()).hexdigest()


def git(*a):
    return subprocess.run(["git", *a], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", required=True)
    out = Path(ap.parse_args().out).resolve()
    if out.exists() and any(out.iterdir()):
        print(f"STOP: {out} is not empty; inspect it or choose a new folder.", file=sys.stderr)
        return 2
    out.mkdir(parents=True, exist_ok=True)
    project = ROOT / "src/Orders.Api/Orders.Api.csproj"
    manifest = {"purpose": "isolated Module 4 exercise artifacts; not the Module 3 release pair",
                "sourceCommit": git("rev-parse", "HEAD"),
                "sourceDirty": bool(git("status", "--porcelain", "--", "src")),
                "artifacts": {}}
    for name, v in VARIANTS.items():
        dest = out / name
        props = [*v["props"], "-p:ContinuousIntegrationBuild=true", "-p:DebugType=none", "-p:UseAppHost=false"]
        subprocess.run(["dotnet", "build", str(project), "-c", "Release", "--no-incremental", *props], check=True, cwd=ROOT)
        subprocess.run(["dotnet", "publish", str(project), "-c", "Release", "--no-build", *props, "-o", str(dest)], check=True, cwd=ROOT)
        (dest / "release-marker.txt").write_bytes((v["marker"] + "\n").encode())
        manifest["artifacts"][name] = {"release": v["marker"], "buildProperties": v["props"],
                                       "files": {n: sha(dest / n) for n in sorted(BUILD_FILES)}}
    (out / "exercise-manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    print(json.dumps(manifest, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
