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
    state["azCalls"].append(args)
    save()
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
    elif args[:4] == ["webapp", "deployment", "slot", "swap"]:
        state["swaps"] += 1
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
    state["httpCalls"].append(args)
    save()
    url = args[-1]
    variant = "candidate" if "orders-staging." in url else "baseline"
    pinned = any("x-ms-routing-name=self" in a for a in args)
    # Live-rule simulation: an unpinned, non-sampling request to the production host is served by staging.
    if (os.environ.get("TEST_LIVE_RULE_SERVES_CANDIDATE") == "1" and state["allocation"]
            and "orders-staging." not in url and not pinned
            and not (url.endswith("/release") and "-w" in args)):
        variant = "candidate"
    if os.environ.get("TEST_STAGING_BASELINE") == "1" and "orders-staging." in url:
        variant = "baseline"
    if os.environ.get("TEST_AFTER_SWAP") == "1":
        variant = "baseline" if "orders-staging." in url else "candidate"
    if os.environ.get("TEST_ROLLBACK") == "1":
        # before the swap: production = candidate, staging = baseline (the state a rollback needs); the swap exchanges them
        staging_host = "orders-staging." in url
        variant = ("candidate" if staging_host else "baseline") if state["swaps"] else ("baseline" if staging_host else "candidate")
    if url.endswith("/release/build"):
        if scenario == "wrong-build":
            variant = "baseline" if variant == "candidate" else "candidate"
        print(json.dumps({"release": "orders-" + variant, "rules": variant,
                          "files": {"app.dll": variant + "-hash"}}))
    elif url.endswith("/health/ready"):
        print("200", end="")
    elif url.endswith("/orders/validate"):
        if scenario == "business-timeout":
            sys.exit(28)
        print('{"valid":false}\n422' if scenario == "business-rejected"
              else '{"valid":true}\n200', end="")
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
    def run_route(self, scenario="success", command="route", allocation=None, ownership=None, **overrides):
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
                "allocation": (10 if scenario == "active-route" else 0) if allocation is None else allocation,
                "sets": 0, "swaps": 0, "clears": 0, "azCalls": [], "httpCalls": [],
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
            # a fresh hook inherits no variables: nothing about ownership unless evidence is supplied
            for name in ("ROUTE_SET_BY_THIS_RUN", "ROUTE_OWNERSHIP_FILE", "BUILD_BUILDID"):
                env.pop(name, None)
            if ownership:
                evidence = folder / "orders-route-ownership" / "route-ownership.json"
                env.update(BUILD_BUILDID="77", ROUTE_OWNERSHIP_FILE=str(evidence))
                if ownership != "missing":
                    evidence.parent.mkdir()
                    doc = {"schema": "orders-route-ownership.v1", "runId": "77",
                           "target": "rg-orders-test/orders-test", "percent": 10, "utc": "x"}
                    if ownership == "wrong-run":
                        doc["runId"] = "76"
                    elif ownership == "wrong-target":
                        doc["target"] = "rg-other/orders-test"
                    elif ownership == "wrong-schema":
                        doc["schema"] = "other"
                    evidence.write_text("{not json" if ownership == "malformed" else json.dumps(doc))
            env.update(overrides)
            result = subprocess.run(
                ["bash", str(ROOT / "deploy/deploy.sh"), command],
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
            self.assertEqual(args[args.index("--max-time") + 1], "10")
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

    def test_post_swap_validation_is_read_only_without_mutation_permissions(self):
        result, state = self.run_route(
            command="validate-production", TEST_AFTER_SWAP="1",
            APPROVED_TARGET="", CONFIRM_MUTATION="", POLL_TRIES="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("validate: HTTP 200", result.stdout)
        self.assertIn("staging (retained baseline) identity/build verified", result.stdout)
        self.assertIn("PRODUCTION_VERIFIED_UTC=", result.stdout)
        self.assertEqual((state["sets"], state["clears"], state["samples"]), (0, 0, 0))
        allowed = {("webapp", "show"), ("webapp", "deployment", "slot", "list"),
                   ("webapp", "traffic-routing", "show")}
        self.assertTrue(all(any(tuple(call[:len(prefix)]) == prefix for prefix in allowed)
                            for call in state["azCalls"]))
        for args in state["httpCalls"]:
            self.assertEqual(args[args.index("--max-time") + 1], "30")

    def test_post_swap_validation_fails_closed_without_changing_slots_or_routes(self):
        for scenario in ("business-timeout", "business-rejected", "wrong-build",
                         "active-route"):
            with self.subTest(scenario=scenario):
                result, state = self.run_route(
                    scenario, command="validate-production", TEST_AFTER_SWAP="1",
                    APPROVED_TARGET="", CONFIRM_MUTATION="", POLL_TRIES="1")
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("PRODUCTION_VERIFIED_UTC=", result.stdout)
                self.assertEqual((state["sets"], state["clears"]), (0, 0))
                if scenario == "business-timeout":
                    self.assertIn("https://orders.example.test/orders/validate", result.stderr)
                    self.assertIn("curl exit 28; 30-second limit", result.stderr)
                    self.assertIn("do not blindly retry", result.stderr)


    # ---- hook-sized commands -------------------------------------------------
    def mutations(self, state):
        return (state["sets"], state["clears"], state["swaps"], state["samples"])

    def test_preflight_commands_are_read_only_without_confirmation(self):
        for command, extra in (("check-route", {}),
                               ("check-promote", {"TEST_STAGING_BASELINE": ""}),
                               ("check-stage", {"TEST_STAGING_BASELINE": "1"})):
            with self.subTest(command=command):
                result, state = self.run_route(command=command, CONFIRM_MUTATION="", **extra)
                if command == "check-stage":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("STAGE_PREFLIGHT_OK_UTC", result.stdout)
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(self.mutations(state), (0, 0, 0, 0))
                self.assertFalse(any(c[:2] in (["webapp", "deploy"], ["webapp", "stop"])
                                     for c in state["azCalls"]))

    def test_check_stage_refuses_an_existing_candidate_and_check_route_an_active_rule(self):
        result, state = self.run_route(command="check-stage")  # staging already reports the candidate
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing to redeploy", result.stderr)
        result, state = self.run_route(command="check-route", allocation=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.mutations(state), (0, 0, 0, 0))

    def test_expose_only_sets_the_rule_and_does_not_sample(self):
        result, state = self.run_route(command="expose")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((state["sets"], state["clears"], state["samples"], state["sleeps"], state["allocation"]),
                         (1, 0, 0, [], 10))
        self.assertIn("ROUTE_CONFIGURED_UTC", result.stdout)

    def test_expose_refuses_a_preexisting_rule_and_never_clears_it(self):
        for command in ("expose", "route"):
            result, state = self.run_route(command=command, allocation=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.mutations(state), (0, 0, 0, 0))
            self.assertEqual(state["allocation"], 10)

    def test_expose_requires_confirmation_and_target(self):
        for overrides in ({"CONFIRM_MUTATION": ""}, {"APPROVED_TARGET": "other/app"}):
            result, state = self.run_route(command="expose", **overrides)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.mutations(state), (0, 0, 0, 0))

    def test_sample_observes_an_existing_rule_without_setting_one(self):
        result, state = self.run_route(command="sample", allocation=10, ownership="valid")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((state["sets"], state["clears"], state["samples"]), (0, 0, 100))
        self.assertEqual(state["sleeps"], [30] + [1] * 99)
        self.assertIn("RULE STILL LIVE", result.stdout)

    def test_sample_failure_clears_only_with_valid_current_run_evidence(self):
        result, state = self.run_route("all-baseline", command="sample", allocation=10,
                                       ownership="valid")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((state["clears"], state["allocation"]), (1, 0))
        self.assertIn("ROUTING_CONTAINED_UTC", result.stdout)

    def test_fresh_sample_hook_without_valid_evidence_never_clears(self):
        # no inherited variables; evidence absent, missing, from another run/target, malformed or wrong schema
        for ownership in (None, "missing", "wrong-run", "wrong-target", "malformed", "wrong-schema"):
            with self.subTest(ownership=ownership):
                result, state = self.run_route("all-baseline", command="sample", allocation=10,
                                               ownership=ownership,
                                               CONFIRM_MUTATION="", APPROVED_TARGET="")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((state["clears"], state["allocation"]), (0, 10))
                self.assertIn("ROUTING NOT CHANGED", result.stderr)
                self.assertIn("No valid ownership evidence", result.stdout)

    def test_old_ambient_variable_no_longer_grants_cleanup(self):
        result, state = self.run_route("all-baseline", command="sample", allocation=10,
                                       ROUTE_SET_BY_THIS_RUN="yes")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((state["clears"], state["allocation"]), (0, 10))

    def test_expose_writes_evidence_that_a_fresh_sample_hook_can_use(self):
        with tempfile.TemporaryDirectory(prefix="orders-ownership-") as outer:
            evidence = str(Path(outer) / "handoff" / "route-ownership.json")
            result, state = self.run_route(command="expose", BUILD_BUILDID="77",
                                           ROUTE_OWNERSHIP_FILE=evidence)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("ROUTE_OWNERSHIP_RECORDED", result.stdout)
            doc = json.loads(Path(evidence).read_text())
            self.assertEqual((doc["runId"], doc["target"], doc["percent"]),
                             ("77", "rg-orders-test/orders-test", 10))
            # a different, fresh process: only the downloaded file crosses the hook boundary
            result, state = self.run_route("all-baseline", command="sample", allocation=10,
                                           BUILD_BUILDID="77", ROUTE_OWNERSHIP_FILE=evidence)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual((state["clears"], state["allocation"]), (1, 0))
            result, state = self.run_route("all-baseline", command="sample", allocation=10,
                                           BUILD_BUILDID="78", ROUTE_OWNERSHIP_FILE=evidence)
            self.assertEqual((state["clears"], state["allocation"]), (0, 10))

    def test_expose_failure_before_the_rule_writes_no_evidence(self):
        with tempfile.TemporaryDirectory(prefix="orders-ownership-") as outer:
            evidence = Path(outer) / "route-ownership.json"
            result, state = self.run_route(command="expose", allocation=10, BUILD_BUILDID="77",
                                           ROUTE_OWNERSHIP_FILE=str(evidence))
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(evidence.exists())
            self.assertEqual((state["sets"], state["clears"], state["allocation"]), (0, 0, 10))

    def test_sample_without_a_rule_fails_without_clearing(self):
        result, state = self.run_route(command="sample", allocation=0, ownership="valid")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state["samples"], 0)

    def test_sample_cleanup_failure_keeps_the_failure(self):
        result, state = self.run_route("cleanup-fails", command="sample", allocation=10,
                                       ownership="valid")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((state["clears"], state["allocation"]), (1, 10))
        self.assertIn("CONTAINMENT REQUIRED", result.stderr)

    def test_promote_swaps_only_and_clear_routing_is_a_separate_command(self):
        result, state = self.run_route(command="promote", allocation=10,
                                       LIVE_RULE_REVIEWED="yes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((state["swaps"], state["clears"], state["allocation"]), (1, 0, 10))
        self.assertIn("PROMOTED_UTC", result.stdout)
        result, state = self.run_route(command="clear-routing", allocation=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((state["swaps"], state["clears"], state["allocation"]), (0, 1, 0))
        result, state = self.run_route(command="clear-routing", allocation=10, CONFIRM_MUTATION="")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state["clears"], 0)

    def live_rule(self, command, scenario="active-route", **kw):
        return self.run_route(scenario, command=command, LIVE_RULE_REVIEWED="yes",
                              TEST_LIVE_RULE_SERVES_CANDIDATE="1", **kw)

    def test_production_guards_are_pinned_to_the_production_slot_under_a_live_rule(self):
        for command in ("check-promote", "promote"):
            result, state = self.live_rule(command)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            prod = [c for c in state["httpCalls"] if c[-1].startswith("https://orders.example.test")]
            self.assertTrue(prod)
            for call in prod:
                self.assertIn("Cookie: x-ms-routing-name=self", call, call)
            stg = [c for c in state["httpCalls"] if "orders-staging." in c[-1]]
            self.assertTrue(stg)
            for call in stg:
                self.assertFalse(any("x-ms-routing-name" in a for a in call), call)
        self.assertEqual(state["swaps"], 1)

    def test_direct_probe_still_rejects_actual_candidate_or_wrong_build_in_production(self):
        # production slot genuinely running the candidate (after a swap): the pinned probe must refuse
        result, state = self.live_rule("check-promote", TEST_AFTER_SWAP="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state["swaps"], 0)
        result, state = self.live_rule("promote", scenario="wrong-build")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state["swaps"], 0)

    def test_sample_preflight_is_pinned_but_the_samples_stay_unbiased(self):
        result, state = self.run_route("success", command="sample", allocation=10,
                                       TEST_LIVE_RULE_SERVES_CANDIDATE="1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(state["samples"], 100)
        for call in state["sampleArgs"]:
            self.assertFalse(any("x-ms-routing-name" in a or a in ("-b", "-c", "--cookie", "--cookie-jar") for a in call), call)
        pre = [c for c in state["httpCalls"] if c[-1] == "https://orders.example.test/release" and "-w" not in c]
        self.assertTrue(pre)
        for call in pre:
            self.assertIn("Cookie: x-ms-routing-name=self", call)

    def test_promote_still_needs_review_of_a_live_rule(self):
        result, state = self.run_route(command="promote", allocation=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state["swaps"], 0)

    def test_report_state_is_read_only_and_never_rolls_back(self):
        result, state = self.run_route(command="report-state", allocation=10,
                                       CONFIRM_MUTATION="", APPROVED_TARGET="")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("nothing was retried, rolled back or cleared", result.stdout)
        self.assertIn("routing state code: 1", result.stdout)
        self.assertEqual(self.mutations(state), (0, 0, 0, 0))

    def test_verify_production_compatibility_still_clears_then_validates(self):
        result, state = self.run_route(command="verify-production", allocation=10,
                                       TEST_AFTER_SWAP="1", POLL_TRIES="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((state["clears"], state["swaps"]), (1, 0))
        self.assertIn("PRODUCTION_VERIFIED_UTC=", result.stdout)

    # ---- pipeline layout (text checks; no pipeline is run) ---------------------
    def hooks(self, relative):
        import re
        text = (ROOT / relative).read_text()
        found, current = {}, None
        for line in text.splitlines():
            m = re.match(r"^\s+(preDeploy|deploy|routeTraffic|postRouteTraffic|on):\s*$", line)
            if m:
                current = m.group(1)
                found.setdefault(current, "")
            if current:
                found[current] += line + "\n"
        return text, found

    def test_stage_pipeline_has_separate_hooks_and_no_traffic_hooks(self):
        text, hooks = self.hooks("ci/orders-stage.pipeline.yml")
        self.assertEqual(set(hooks), {"preDeploy", "deploy", "on"})
        self.assertIn("check-stage", hooks["preDeploy"])
        self.assertNotIn("CONFIRM_MUTATION", hooks["preDeploy"])
        self.assertIn("CONFIRM_MUTATION=yes bash deploy/deploy.sh stage", hooks["deploy"])
        self.assertNotIn("traffic-routing", text)

    def test_promote_pipeline_splits_duties_and_keeps_reviewer(self):
        text, _ = self.hooks("ci/orders-promote.pipeline.yml")
        for command in ("check-route", "expose", "sample", "check-promote", "promote",
                        "clear-routing", "validate-production", "report-state"):
            self.assertIn("deploy.sh " + command, text)
        for old in ("deploy.sh route", "deploy.sh verify-production"):
            self.assertNotIn(old, text)
        _, hooks = self.hooks("ci/orders-promote.pipeline.yml")
        self.assertIn("deploy.sh validate-staging", hooks["deploy"])
        self.assertNotIn("az webapp deploy", text)
        self.assertNotIn("CONFIRM_MUTATION", hooks["deploy"])
        self.assertNotIn("setvariable", text)
        self.assertNotIn("ROUTE_SET_BY_THIS_RUN", text)
        self.assertIn("PublishPipelineArtifact@1", text)
        self.assertIn("artifactName: orders-route-ownership", text)
        self.assertIn("buildType: current", text)
        self.assertIn("ManualValidation@1", text)
        self.assertIn("allowApproversToApproveTheirOwnRuns: false", text)
        self.assertEqual(text.count("environment: gmb-orders-production"), 2)
        self.assertNotIn("expose && sample", text)
        # every hook rechecks out the code and downloads for itself
        import re
        for hook in re.split(r"\n\s+(?=(?:preDeploy|routeTraffic|postRouteTraffic):\n)", text)[1:]:
            self.assertIn("orders-release-inputs.steps.yml", hook.split("\n            on:")[0].split("\n  - stage:")[0])


if __name__ == "__main__":
    unittest.main()
