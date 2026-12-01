import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
FAKE_CLI = r'''
import json
import os
from pathlib import Path
import sys

state_file = Path(os.environ["TEST_STATE"])
state = json.loads(state_file.read_text())
args = sys.argv[1:]
tool = Path(sys.argv[0]).name
scenario = os.environ.get("TEST_SCENARIO", "success")

def save():
    state_file.write_text(json.dumps(state))

if tool == "sleep":
    state["sleeps"].append(int(args[0]))
    save()
elif tool == "az":
    if args[:2] == ["webapp", "show"]:
        print("orders.example.test")
    elif args[:4] == ["webapp", "deployment", "slot", "list"]:
        print("orders-staging.example.test")
    elif args[:3] == ["webapp", "config", "show"]:
        print("DOTNETCORE|10.0")
    elif args[:3] == ["webapp", "traffic-routing", "show"]:
        print(json.dumps([] if not state["allocation"] else [
            {"name": "staging", "reroutePercentage": state["allocation"]}
        ]))
    elif args[:3] == ["webapp", "traffic-routing", "set"]:
        state["allocation"] = 10
        state["sets"] += 1
        save()
    elif args[:3] == ["webapp", "traffic-routing", "clear"]:
        state["clears"] += 1
        if scenario not in ("cleanup-fails", "cleanup-unverified"):
            state["allocation"] = 0
        save()
        if scenario == "cleanup-fails":
            sys.exit(1)
    else:
        raise AssertionError(args)
elif tool == "curl":
    url = args[-1]
    variant = "candidate" if "orders-staging." in url else "baseline"
    if url.endswith("/release/build"):
        print(json.dumps({"release": "orders-" + variant, "rules": variant,
                          "files": {"app.dll": variant + "-hash"}}))
    elif url.endswith("/health/ready"):
        print("200", end="")
    elif url.endswith("/orders/validate"):
        print('{"valid":true}\n200', end="")
    elif url.endswith("/release"):
        if "-w" in args:
            state["samples"] += 1
            state["sampleArgs"].append(args)
            n = state["samples"]
            save()
            if scenario == "transport-error" and n == 5:
                sys.exit(7)
            if scenario == "unknown-marker" and n == 5:
                print("unexpected\n200", end="")
            elif scenario == "success" and n == 31:
                print("orders-candidate\n200", end="")
            else:
                print("orders-baseline\n200", end="")
        else:
            print("orders-" + variant)
    else:
        raise AssertionError(args)
else:
    raise AssertionError(tool)
'''


class RouteTests(unittest.TestCase):
    def run_route(self, scenario="success", **overrides):
        with tempfile.TemporaryDirectory(prefix="orders-route-test-") as temp:
            folder = Path(temp)
            binaries = folder / "bin"
            binaries.mkdir()
            for name in ("az", "curl", "sleep"):
                executable = binaries / name
                executable.write_text(f"#!{sys.executable}\n" + FAKE_CLI)
                executable.chmod(0o755)
            pair = folder / "pair"
            pair.mkdir()
            for variant in ("baseline", "candidate"):
                data = variant.encode()
                (pair / f"orders-{variant}.zip").write_bytes(data)
                (pair / f"orders-{variant}.files.json").write_text(json.dumps({
                    "zipSha256": hashlib.sha256(data).hexdigest(),
                    "files": {"app.dll": variant + "-hash"},
                }))
            (pair / "source-commit.txt").write_text("retained-source\n")
            state_file = folder / "state.json"
            state_file.write_text(json.dumps({
                "allocation": 0, "sets": 0, "clears": 0,
                "samples": 0, "sampleArgs": [], "sleeps": [],
            }))
            env = dict(os.environ, PATH=f"{binaries}{os.pathsep}{os.environ['PATH']}",
                       TEST_STATE=str(state_file), TEST_SCENARIO=scenario,
                       RESOURCE_GROUP="rg-orders-test", APP_NAME="orders-test",
                       APPROVED_TARGET="rg-orders-test/orders-test",
                       PRODUCTION_URL="https://orders.example.test",
                       STAGING_URL="https://orders-staging.example.test",
                       PAIR_DIR=str(pair), EXPECTED_SOURCE="retained-source",
                       CONFIRM_MUTATION="yes")
            env.pop("SAMPLES", None)
            env.pop("PERCENT", None)
            env.update(overrides)
            result = subprocess.run(
                ["bash", str(ROOT / "deploy/deploy.sh"), "route"],
                env=env, text=True, capture_output=True, timeout=30)
            return result, json.loads(state_file.read_text())

    def test_fixed_sample_continues_after_candidate_without_forcing_a_slot(self):
        result, state = self.run_route()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(state["samples"], 100)
        self.assertEqual(state["sleeps"], [30] + [1] * 99)
        self.assertEqual((state["sets"], state["clears"], state["allocation"]), (1, 0, 10))
        for args in state["sampleArgs"]:
            self.assertEqual(args[0], "-q")
            self.assertFalse(any("cookie" in arg.lower() or "x-ms-routing" in arg.lower()
                                 for arg in args))
        self.assertIn("RULE STILL LIVE", result.stdout)
        self.assertIn("SAMPLE_COMPLETED_UTC", result.stdout)

    def test_failed_samples_fail_the_job_and_clear_allocation(self):
        for scenario in ("all-baseline", "transport-error", "unknown-marker"):
            with self.subTest(scenario=scenario):
                result, state = self.run_route(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((state["sets"], state["clears"], state["allocation"]),
                                 (1, 1, 0))
                self.assertIn("ROUTING_CONTAINED_UTC", result.stdout)
                self.assertNotIn("RULE STILL LIVE", result.stdout)

    def test_cleanup_failure_does_not_hide_the_failed_probe(self):
        for scenario in ("cleanup-fails", "cleanup-unverified"):
            with self.subTest(scenario=scenario):
                result, state = self.run_route(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((state["clears"], state["allocation"]), (1, 10))
                self.assertIn("CONTAINMENT REQUIRED", result.stderr)
                self.assertNotIn("ROUTING_CONTAINED_UTC", result.stdout)

    def test_invalid_sample_size_cannot_change_routing(self):
        result, state = self.run_route(SAMPLES="201")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((state["sets"], state["clears"], state["samples"]), (0, 0, 0))


if __name__ == "__main__":
    unittest.main()
