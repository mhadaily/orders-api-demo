import argparse
from contextlib import redirect_stderr
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "deploy/validation"))
import run_query  # noqa: E402

QUERIES = ["validation-records", "validation-operations", "validation-comparison", "validation-insufficient"]
CRIT = json.loads((ROOT / "deploy/validation/criteria.illustrative.json").read_text())


class ValidationExerciseTests(unittest.TestCase):
    def args(self, **kw):
        base = dict(start="2026-01-01T00:00:00Z", end="2026-01-01T01:00:00Z", release=["a"], identity_key=None)
        base.update(kw)
        return argparse.Namespace(**base)

    def test_every_query_renders_without_placeholders(self):
        for q in QUERIES:
            text = run_query.render(q, self.args(), CRIT["criteria"])
            self.assertNotRegex(text, r"<[A-Z_]+>")
            self.assertIn('dynamic(["a"])', text)

    def test_identity_key_override_reaches_query(self):
        text = run_query.render("validation-comparison", self.args(identity_key="buildSha"), CRIT["criteria"])
        self.assertIn('IdentityKey = "buildSha"', text)

    def test_invalid_windows_fail_before_rendering_or_querying_azure(self):
        windows = [
            ("", "2026-01-01T01:00:00Z", "START or END is empty"),
            ("2026-01-01T00:00:00Z", "", "START or END is empty"),
            ("not-a-time", "2026-01-01T01:00:00Z", "UTC timestamps"),
            ("2026-01-01T00:00:00", "2026-01-01T01:00:00Z", "UTC timezone"),
            ("2026-01-01T00:00:00+01:00", "2026-01-01T01:00:00Z", "UTC timezone"),
            ("2026-01-01T01:00:00Z", "2026-01-01T00:00:00Z", "earlier than"),
            ("2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z", "earlier than"),
        ]
        for start, end, message in windows:
            with self.subTest(start=start, end=end):
                argv = ["run_query.py", "validation-operations", "--start", start, "--end", end, "--print-query"]
                stderr = io.StringIO()
                with patch.object(sys, "argv", argv), redirect_stderr(stderr), \
                        patch.object(run_query, "render") as render, \
                        patch.object(run_query.subprocess, "run") as azure:
                    with self.assertRaises(SystemExit) as result:
                        run_query.main()
                self.assertEqual(result.exception.code, 2)
                self.assertIn(message, stderr.getvalue())
                render.assert_not_called()
                azure.assert_not_called()

    def test_comparison_classifies_insufficient_before_red(self):
        text = (ROOT / "deploy/validation/templates/validation-comparison.kql").read_text()
        self.assertLess(text.index('InsufficientReasons != "", "INSUFFICIENT"'), text.index('"RED"'))
        for reason in ["missing-identity", "thin-readiness", "thin-USD", "thin-EUR", "not-fully-sampled", "stale"]:
            self.assertIn(reason, text)

    def test_criteria_are_labelled_illustrative_not_owner_policy(self):
        self.assertIn("ILLUSTRATIVE", CRIT["status"])
        self.assertIn("NOT the owner-approved production policy", CRIT["notice"])

    @unittest.skipUnless((ROOT / "deploy/queries/request-comparison.kql").exists(), "original query is not on this branch")
    def test_original_comparison_query_preserved(self):
        self.assertIn("<WINDOW_START_UTC>", (ROOT / "deploy/queries/request-comparison.kql").read_text())

    def test_eur_fixture_differs_only_in_id_and_currency(self):
        usd = json.loads((ROOT / "deploy/order-validation-request.json").read_text())
        eur = json.loads((ROOT / "deploy/order-validation-request-eur.json").read_text())
        for d in (usd, eur):
            d.pop("orderId"); d.pop("currency")
        self.assertEqual(usd, eur)

    @unittest.skipUnless(os.environ.get("EXERCISE_DIR"), "set EXERCISE_DIR to a build_exercise.py output to run the offline smoke")
    def test_offline_exercise_baseline_accepts_eur_candidate_rejects(self):
        env = {k: v for k, v in os.environ.items() if k != "APPLICATIONINSIGHTS_CONNECTION_STRING"}
        with tempfile.TemporaryDirectory() as t:
            out = Path(t) / "r.json"
            subprocess.run([sys.executable, str(ROOT / "deploy/validation/run_exercise.py"), "--exercise-dir",
                            os.environ["EXERCISE_DIR"], "--out", str(out), "--run-id", "test", "--port", "5290"],
                           check=True, env=env, capture_output=True)
            r = json.loads(out.read_text())
        self.assertFalse(r["telemetryEnabled"])
        eur = lambda rel: [x["status"] for x in r["releases"][rel]["requests"] if x["currency"] == "EUR"]
        ready = lambda rel: [x["status"] for x in r["releases"][rel]["requests"] if x["path"] == "/health/ready"]
        self.assertEqual(eur("baseline"), [200] * 3)
        self.assertEqual(eur("candidate"), [422] * 3)
        self.assertEqual(ready("candidate"), [200] * 2)


if __name__ == "__main__":
    unittest.main()
