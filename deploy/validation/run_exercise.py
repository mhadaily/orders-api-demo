#!/usr/bin/env python3
"""Run the two isolated Module 4 exercise apps on localhost and send a small, fixed request set.

For each of baseline and candidate (built by build_exercise.py) this starts the app on 127.0.0.1,
waits for the TCP port, then sends in order: 2 x GET /health/ready, 3 x POST /orders/validate with
the USD fixture, 3 x POST /orders/validate with the EUR fixture (8 requests per release, 16 total,
the startup wait is a TCP connect, not an HTTP request). It records the
actual HTTP status and body of every request, then stops the app with SIGINT so telemetry flushes.

Telemetry is sent ONLY if APPLICATIONINSIGHTS_CONNECTION_STRING is already in this process's
environment (the guide shows how to set it without printing it). Otherwise the exercise runs
offline and nothing leaves the machine. Nothing is written except the results file; the apps write
no orders. Never deploy these builds.
"""
import argparse, json, os, signal, socket, subprocess, sys, time, urllib.error, urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SETS = [("GET", "/health/ready", None)] * 2 + [("POST", "/orders/validate", "usd")] * 3 + \
       [("POST", "/orders/validate", "eur")] * 3


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def call(base, method, path, body):
    data = body.encode() if body else None
    req = urllib.request.Request(base + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"} if data else {})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--exercise-dir", required=True, help="output folder of build_exercise.py")
    ap.add_argument("--out", required=True, help="results JSON to create (refuses to overwrite)")
    ap.add_argument("--run-id", required=True, help="label stored in the results file, e.g. m4-20261202")
    ap.add_argument("--port", type=int, default=5188)
    a = ap.parse_args()
    ex, out = Path(a.exercise_dir).resolve(), Path(a.out).resolve()
    if out.exists():
        print(f"STOP: {out} exists", file=sys.stderr)
        return 2
    bodies = {"usd": (ROOT / "deploy/order-validation-request.json").read_text(),
              "eur": (ROOT / "deploy/order-validation-request-eur.json").read_text()}
    manifest = json.loads((ex / "exercise-manifest.json").read_text())
    result = {"runId": a.run_id, "telemetryEnabled": bool(os.environ.get("APPLICATIONINSIGHTS_CONNECTION_STRING")),
              "sourceCommit": manifest["sourceCommit"], "releases": {}}
    for i, variant in enumerate(["baseline", "candidate"]):
        art = manifest["artifacts"][variant]
        port = a.port + i
        base = f"http://127.0.0.1:{port}"
        env = dict(os.environ, ASPNETCORE_URLS=base)
        env.pop("TELEMETRY_OMIT_RELEASE_IDENTITY", None)
        proc = subprocess.Popen(["dotnet", "Orders.Api.dll"], cwd=ex / variant, env=env,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            for _ in range(60):
                try:  # TCP connect only: no HTTP request, so no extra telemetry record
                    socket.create_connection(("127.0.0.1", port), timeout=1).close()
                    break
                except OSError:
                    time.sleep(0.5)
            else:
                raise RuntimeError(f"{variant} never became ready")
            time.sleep(2)
            start, rows = now(), []
            for method, path, kind in SETS:
                t = now()
                status, text = call(base, method, path, bodies[kind] if kind else None)
                rows.append({"at": t, "method": method, "path": path, "currency": kind and kind.upper(),
                             "status": status, "body": text})
                time.sleep(0.4)
            end = now()
        finally:
            proc.send_signal(signal.SIGINT)
            try:
                proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill()
        result["releases"][variant] = {"releaseId": art["release"],                                        "buildProperties": art["buildProperties"], "files": art["files"],
                                       "requestsStartedUtc": start, "requestsEndedUtc": end, "requests": rows}
        time.sleep(1)
    out.write_text(json.dumps(result, indent=2) + "\n")
    for v, r in result["releases"].items():
        print(v, r["releaseId"], [(x["path"], x["currency"], x["status"]) for x in r["requests"]])
    return 0


if __name__ == "__main__":
    sys.exit(main())
