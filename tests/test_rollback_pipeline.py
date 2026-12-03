"""Local tests for the manual rollback pipeline (ci/orders-rollback.pipeline.yml) and the deploy.sh commands behind it.

Nothing here contacts Azure or Azure DevOps: az, curl and sleep are fakes (see test_deploy_route.FAKE_CLI) and the YAML is
only parsed and inspected as text/structure. Passing proves the script safeguards and the file's structure, not that
Azure Pipelines accepts or runs the file.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

import test_deploy_route as base

ROOT = base.ROOT
PIPELINE = ROOT / "ci/orders-rollback.pipeline.yml"
GOOD_HEX = "a" * 40
OTHER_HEX = "b" * 40


class RollbackScriptTests(unittest.TestCase):
    def run_deploy(self, command, **overrides):
        env = dict(TEST_ROLLBACK="1", POLL_TRIES="1", POLL_SLEEP="0")
        env.update(overrides)
        return base.RouteTests("run_route").run_route(command=command, **env)

    def test_check_rollback_is_read_only_and_needs_no_approval_or_confirm(self):
        result, state = self.run_deploy("check-rollback", CONFIRM_MUTATION="")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ROLLBACK_PREFLIGHT_OK_UTC", result.stdout)
        self.assertEqual((state["sets"], state["swaps"], state["clears"]), (0, 0, 0))
        self.assertFalse([c for c in state["azCalls"] if c[:2] == ["webapp", "deploy"]])

    def test_check_rollback_refuses_wrong_state_live_rule_and_wrong_target(self):
        cases = {
            "production already baseline": dict(TEST_ROLLBACK="0"),
            "live routing rule": dict(allocation=10),
            "target mismatch": dict(APPROVED_TARGET="rg-other/orders-test"),
            "wrong source": dict(EXPECTED_SOURCE="another-commit"),
        }
        for name, extra in cases.items():
            with self.subTest(name):
                result, state = self.run_deploy("check-rollback", **extra)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("STOP:", result.stderr)
                self.assertEqual((state["sets"], state["swaps"], state["clears"]), (0, 0, 0))

    def test_rollback_swaps_exactly_once_and_verifies_baseline(self):
        result, state = self.run_deploy("rollback", ROLLBACK_APPROVAL="REF-1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((state["swaps"], state["sets"], state["clears"]), (1, 0, 0))
        self.assertIn("ROLLED_BACK_UTC", result.stdout)
        self.assertIn("slot-sticky settings", result.stdout)
        self.assertFalse([c for c in state["azCalls"] if c[:2] == ["webapp", "deploy"]])

    def test_rollback_refusals_swap_nothing(self):
        cases = {
            "no approval reference": dict(),
            "no CONFIRM_MUTATION": dict(ROLLBACK_APPROVAL="REF-1", CONFIRM_MUTATION=""),
            "live routing rule": dict(ROLLBACK_APPROVAL="REF-1", allocation=10),
            "production not candidate": dict(ROLLBACK_APPROVAL="REF-1", TEST_ROLLBACK="0"),
            "target mismatch": dict(ROLLBACK_APPROVAL="REF-1", APPROVED_TARGET="rg-other/orders-test"),
            "wrong source": dict(ROLLBACK_APPROVAL="REF-1", EXPECTED_SOURCE="another-commit"),
        }
        for name, extra in cases.items():
            with self.subTest(name):
                result, state = self.run_deploy("rollback", **extra)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(state["swaps"], 0)

    def test_failed_post_swap_validation_is_not_retried_or_reversed(self):
        result, state = self.run_deploy("rollback", ROLLBACK_APPROVAL="REF-1", TEST_SCENARIO="business-rejected")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(state["swaps"], 1)  # one swap, no second swap, no clear, no automatic recovery
        self.assertEqual(state["clears"], 0)

    def test_verify_rollback_is_read_only_and_needs_no_confirm(self):
        # state after the pipeline's native swap task: production=baseline, staging=candidate (fake models post-swap state)
        result, state = self.run_deploy("verify-rollback", CONFIRM_MUTATION="", TEST_ROLLBACK="0")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("ROLLBACK_VERIFIED_UTC", result.stdout)
        self.assertEqual((state["sets"], state["swaps"], state["clears"]), (0, 0, 0))

    def test_verify_rollback_fails_when_not_rolled_back_or_wrong_target(self):
        for name, extra in {"production still candidate": dict(TEST_ROLLBACK="1"),
                            "target mismatch": dict(TEST_ROLLBACK="0", APPROVED_TARGET="rg-other/orders-test"),
                            "live rule": dict(TEST_ROLLBACK="0", allocation=10)}.items():
            with self.subTest(name):
                result, state = self.run_deploy("verify-rollback", **extra)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual((state["sets"], state["swaps"], state["clears"]), (0, 0, 0))


class PipelineHelperScriptTests(unittest.TestCase):
    def run_inputs(self, **overrides):
        env = {"PATH": os.environ["PATH"], "MODE": "preview", "BUILD_SOURCEVERSION": GOOD_HEX,
               "CONTROL_SOURCE_COMMIT": GOOD_HEX, "RELEASE_SOURCE_COMMIT": OTHER_HEX}
        env.update(overrides)
        return subprocess.run(["bash", str(ROOT / "ci/check-rollback-inputs.sh")], env=env,
                              text=True, capture_output=True, timeout=30)

    def test_inputs_accepts_pinned_preview_and_execute(self):
        self.assertEqual(self.run_inputs().returncode, 0)
        ok = self.run_inputs(MODE="execute", REVIEW_APPROVERS="a@example.test", ROLLBACK_APPROVAL_REF="INC-1234")
        self.assertEqual(ok.returncode, 0, ok.stderr)

    def test_inputs_refuses_unpinned_or_incomplete(self):
        cases = {
            "wrong checkout": dict(BUILD_SOURCEVERSION=OTHER_HEX),
            "short control commit": dict(CONTROL_SOURCE_COMMIT="main"),
            "empty release commit": dict(RELEASE_SOURCE_COMMIT=""),
            "branch name as release commit": dict(RELEASE_SOURCE_COMMIT="main"),
            "bad mode": dict(MODE="auto"),
            "execute without approvers": dict(MODE="execute", ROLLBACK_APPROVAL_REF="INC-1234"),
            "execute without reference": dict(MODE="execute", REVIEW_APPROVERS="a@example.test"),
            "reference with shell characters": dict(MODE="execute", REVIEW_APPROVERS="a@example.test",
                                                   ROLLBACK_APPROVAL_REF="x; rm -rf /"),
        }
        for name, extra in cases.items():
            with self.subTest(name):
                self.assertNotEqual(self.run_inputs(**extra).returncode, 0)

    def run_identity(self, want, have="11111111-2222-3333-4444-555555555555"):
        with tempfile.TemporaryDirectory() as temp:
            az = Path(temp) / "az"
            az.write_text(f"#!/usr/bin/env bash\n[ \"$1 $2\" = 'account show' ] || exit 9\necho {have}\n")
            az.chmod(0o755)
            env = {"PATH": f"{temp}{os.pathsep}{os.environ['PATH']}"}
            if want is not None:
                env["EXPECTED_SUBSCRIPTION_ID"] = want
            return subprocess.run(["bash", str(ROOT / "ci/check-owner-subscription.sh")], env=env,
                                  text=True, capture_output=True, timeout=30)

    def test_identity_gate_matches_without_printing_ids(self):
        owner = "11111111-2222-3333-4444-555555555555"
        for want in (owner, owner.upper()):
            result = self.run_identity(want)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("matches the owner record", result.stdout)
            self.assertNotIn(owner, result.stdout + result.stderr)

    def test_identity_gate_fails_closed(self):
        for want in (None, "", "$(OWNER_SUBSCRIPTION_ID)", "99999999-2222-3333-4444-555555555555"):
            with self.subTest(want=want):
                result = self.run_identity(want)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("no resource was read", result.stderr)


class RollbackPipelineStructureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        raw = PIPELINE.read_text()
        cls.raw = raw
        # structure checks ignore the explanatory comment block; comment-only lines are removed
        cls.text = "\n".join(l for l in raw.splitlines() if not l.lstrip().startswith("#")) + "\n"

    def test_yaml_parses_with_expected_shape(self):
        yaml = self.import_yaml()
        doc = yaml.safe_load(self.text)
        self.assertEqual(doc["trigger"], "none")
        self.assertEqual(doc["pr"], "none")
        params = {p["name"]: p for p in doc["parameters"]}
        self.assertEqual(params["mode"]["default"], "preview")
        self.assertEqual(params["mode"]["values"], ["preview", "execute"])
        self.assertNotIn("default", params["releaseSourceCommit"])  # artifact source has no default
        self.assertNotIn("default", params["controlSourceCommit"])
        self.assertNotIn("default", params["buildRun"])
        stages = doc["stages"]
        self.assertEqual(stages[0]["stage"], "Preflight")
        gated = stages[1]
        self.assertEqual(list(gated), ["${{ if eq(parameters.mode, 'execute') }}"])
        names = [s["stage"] for s in gated["${{ if eq(parameters.mode, 'execute') }}"]]
        self.assertEqual(names, ["ReviewRollback", "Rollback"])
        self.assertEqual(gated["${{ if eq(parameters.mode, 'execute') }}"][1]["condition"],
                         "and(succeeded(), eq('disabled', 'enabled'))")
        self.assertEqual(len(stages), 2)

    @staticmethod
    def import_yaml():
        try:
            import yaml
        except ImportError:
            raise unittest.SkipTest("PyYAML not installed")
        return yaml

    def test_preflight_cannot_mutate_and_mutation_is_only_in_execute_stage(self):
        pre, rest = self.text.split("  - stage: Preflight", 1)[1].split("  - ${{ if eq(parameters.mode, 'execute') }}:", 1)
        for forbidden in ("CONFIRM_MUTATION", "deploy.sh rollback", "ROLLBACK_APPROVAL:", "rollbackApproval:", "traffic-routing",
                          "az webapp", "slot swap", "environment:"):
            self.assertNotIn(forbidden, pre)
        self.assertEqual(len(re.findall(r"deploy\.sh rollback\b", self.text)), 0)  # no script swap in the pipeline
        self.assertEqual(len(re.findall(r"CONFIRM_MUTATION", self.text)), 0)
        self.assertEqual(len(re.findall(r"Action: Swap Slots", self.text)), 1)
        self.assertEqual(len(re.findall(r"AzureAppServiceManage@0", self.text)), 1)
        self.assertEqual(self.text.count("environment: gmb-orders-production"), 1)
        deploy_hook = rest.split("              deploy:\n", 1)[1].split("              on:\n", 1)[0]
        for want in ("AzureAppServiceManage@0", "Action: Swap Slots", "SourceSlot: staging", "SwapWithProduction: true",
                     "WebAppName: ${{ parameters.appName }}", "ResourceGroupName: ${{ parameters.resourceGroup }}"):
            self.assertIn(want, deploy_hook)
        for forbidden in ("TargetSlot", "PreserveVnet", "retryCountOnTaskFailure", "continueOnError"):
            self.assertNotIn(forbidden, deploy_hook)
        # order inside the deploy hook: final check, then swap, then read-only verify
        a = deploy_hook.index("deploy.sh check-rollback")
        b = deploy_hook.index("AzureAppServiceManage@0")
        c = deploy_hook.index("deploy.sh verify-rollback")
        self.assertLess(a, b)
        self.assertLess(b, c)
        pre_hook = rest.split("              preDeploy:\n", 1)[1].split("              deploy:\n", 1)[0]
        self.assertIn("check-rollback", pre_hook)
        self.assertNotIn("AzureAppServiceManage", pre_hook)

    def test_no_automatic_recovery_or_retry(self):
        on_block = self.text.split("              on:\n", 1)[1]
        for forbidden in ("deploy.sh rollback", "CONFIRM_MUTATION", "clear-routing", "traffic-routing",
                          "retryCountOnTaskFailure", "seed-baseline", "promote"):
            self.assertNotIn(forbidden, on_block)
        self.assertNotIn("retryCountOnTaskFailure", self.text)
        self.assertNotIn("continueOnError", self.text)
        self.assertEqual(self.text.count("report-state"), 3)
        self.assertIn("Do NOT rerun", self.text)

    def test_human_gate_and_honest_limits(self):
        self.assertIn("ManualValidation@1", self.text)
        self.assertIn("allowApproversToApproveTheirOwnRuns: false", self.text)
        self.assertIn("onTimeout: reject", self.text)
        self.assertIn("neither it nor the approver list proves independent approval", self.raw)
        self.assertIn("Not yet run on Azure Pipelines", self.raw)
        self.assertIn("THE SEQUENCE ON SCREEN", self.raw)
        for step in ("Check 3", "Check 4", "Re-check 3", "Re-check 4"):
            self.assertIn(step, self.text)

    def test_every_hook_and_job_checks_out_and_pins_the_artifact(self):
        self.assertEqual(len(re.findall(r"template: orders-release-inputs\.steps\.yml", self.text)), 5)
        for hook in ("preDeploy:", "deploy:", "failure:", "success:"):
            self.assertIn("orders-release-inputs.steps.yml", self.text.split("              " + hook if hook in ("preDeploy:", "deploy:") else "                " + hook, 1)[1][:300])
        # artifact selection is a specific run id, never "latest"
        inputs = (ROOT / "ci/orders-release-inputs.steps.yml").read_text()
        self.assertIn("buildVersionToDownload: specific", inputs)
        self.assertNotIn("latest", inputs)

    def test_template_calls_supply_all_required_parameters(self):
        yaml = self.import_yaml()
        doc = yaml.safe_load((ROOT / "ci/orders-rollback-step.yml").read_text())
        required = {p["name"] for p in doc["parameters"] if "default" not in p}
        calls = re.split(r"- template: orders-rollback-step\.yml\n\s+parameters:\n", self.text)[1:]
        self.assertEqual(len(calls), 9)
        for call in calls:
            keys = set()
            for line in call.splitlines():
                m = re.match(r"^\s+(\w+): ", line)
                if not m:
                    break
                keys.add(m.group(1))
            self.assertLessEqual(required, keys, required - keys)

    def test_step_template_keeps_secrets_out_of_script_text_and_gates_identity_first(self):
        step = (ROOT / "ci/orders-rollback-step.yml").read_text()
        script = step.split("inlineScript: |", 1)[1].split("    env:", 1)[0]
        lines = [l.strip() for l in script.splitlines() if l.strip()]
        self.assertEqual(lines[1], "bash ci/check-owner-subscription.sh")
        self.assertEqual(lines[2], "${{ parameters.script }}")
        self.assertIn("EXPECTED_SUBSCRIPTION_ID: $(OWNER_SUBSCRIPTION_ID)", step)
        self.assertNotIn("rollbackApproval }}", script)
        # parameters that carry user text reach the shell only through env
        for line in self.text.splitlines():
            if "parameters.rollbackApprovalReference" in line:
                self.assertTrue(re.match(r"^\s+(ROLLBACK_APPROVAL_REF|rollbackApproval): |^\s+Production is about|^\s+\S.*Typed reference:", line), line)
        for line in self.text.splitlines():
            if line.strip().startswith("script:"):
                self.assertNotIn("${{", line)  # fixed literals only

    def test_yaml_templates_and_scripts_are_present_and_unmodified_siblings_untouched(self):
        for name in ("orders-rollback-step.yml", "check-rollback-inputs.sh", "check-owner-subscription.sh"):
            self.assertTrue((ROOT / "ci" / name).exists())
        self.assertNotIn("ROLLBACK_APPROVAL", (ROOT / "ci/orders-deploy-step.yml").read_text())


if __name__ == "__main__":
    unittest.main()
