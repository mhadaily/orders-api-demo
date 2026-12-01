#!/usr/bin/env python3
"""Build the baseline/candidate release pair for the .NET Orders API (local only).

Writes <out>/orders-baseline.zip, orders-candidate.zip and the matching
orders-<name>.files.json manifests (release, zipSha256, files = SHA-256 of the
files /release/build self-reports). Same shape as the course pipeline contract.
Never deletes anything: it refuses if an output file already exists. No network
use beyond what `dotnet restore` needs; no Azure access.
"""
import argparse, hashlib, json, subprocess, sys, tempfile, time, zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FIXED = (2026, 1, 1, 0, 0, 0)


def entry_time(variant):
    """Zip entry time = commit time of HEAD (+2s for the candidate): deterministic, but different
    per commit and per variant. App Service zip deploy skips files whose size and mtime are
    unchanged, so identical times let a same-size candidate DLL silently keep the baseline DLL."""
    try:
        ct = (2 if variant == "candidate" else 0) + int(subprocess.run(["git", "log", "-1", "--format=%ct", "HEAD"], cwd=ROOT, check=True,
                                capture_output=True, text=True).stdout.strip())
        t = time.gmtime(ct)
        return (t.tm_year, t.tm_mon, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec - t.tm_sec % 2)
    except Exception:
        return FIXED
VARIANTS = ("baseline", "candidate")
BUILD_FILES = ["release-marker.txt", "Orders.Api.dll", "Orders.Contracts.dll",
               "Orders.Api.deps.json", "Orders.Api.runtimeconfig.json"]


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", default=str(ROOT / "release-pair"))
    args = ap.parse_args()
    out = Path(args.out).resolve()
    names = [f"orders-{v}{s}" for v in VARIANTS for s in (".zip", ".files.json")]
    existing = [n for n in names if (out / n).exists()]
    if existing:
        print("STOP: already exists, inspect before retry: " + ", ".join(existing), file=sys.stderr)
        return 2
    out.mkdir(parents=True, exist_ok=True)
    project = ROOT / "src/Orders.Api/Orders.Api.csproj"
    for variant in VARIANTS:
        marker = f"orders-{variant}"
        ZIP_TIME = entry_time(variant)
        with tempfile.TemporaryDirectory(prefix="orders-pair-") as tmp:
            stage = Path(tmp)
            props = [f"-p:ReleaseVariant={variant}", "-p:ContinuousIntegrationBuild=true",
                     "-p:DebugType=none", "-p:UseAppHost=false"]
            # Rebuild from scratch so the variant define is always compiled in.
            subprocess.run(["dotnet", "build", str(project), "-c", "Release", "--no-incremental", *props],
                           check=True, cwd=ROOT)
            subprocess.run(["dotnet", "publish", str(project), "-c", "Release", "--no-build", *props,
                            "-o", str(stage)], check=True, cwd=ROOT)
            (stage / "release-marker.txt").write_bytes((marker + "\n").encode())
            files = sorted(p for p in stage.rglob("*") if p.is_file())
            zpath = out / (marker + ".zip")
            with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
                for p in files:
                    info = zipfile.ZipInfo(p.relative_to(stage).as_posix(), date_time=ZIP_TIME)
                    info.compress_type = zipfile.ZIP_DEFLATED
                    info.external_attr = 0o644 << 16
                    z.writestr(info, p.read_bytes())
            manifest = {"release": marker, "zipSha256": sha(zpath.read_bytes()),
                        "files": {n: sha((stage / n).read_bytes()) for n in sorted(BUILD_FILES)}}
            (out / (marker + ".files.json")).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    for n in names:
        if n.endswith(".zip"):
            print(f"{sha((out / n).read_bytes())}  {out / n}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
