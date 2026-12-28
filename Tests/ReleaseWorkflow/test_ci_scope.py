"""Offline policy checks. No runner state, Actions tokens or network required."""
from datetime import datetime, timezone
import plistlib
import subprocess
import unittest
from unittest.mock import patch

from Scripts import ci_scope as policy


class ChangeScopeTests(unittest.TestCase):
    def test_only_known_portable_changes_use_linux(self):
        portable = {"DISTRIBUTION.md", "Gemfile.lock", "docs/engineering.md",
                    "Tests/ReleaseWorkflow/test_release_gates.py"}
        self.assertEqual(policy.scope(portable), "portable")
        for path in ("Sources/MiniTools/Foo.swift", "Tests/MiniToolsTests/Test.swift", "Support/Info.plist",
                     ".github/workflows/codeql.yml", "Scripts/ci_scope.py", "unknown", "docs/a.md\nx.swift"):
            self.assertEqual(policy.scope(portable | {path}), "swift")
        for path in ("Package.swift", "Package.resolved", "Scripts/sentry_probe.py",
                     "Sources/MiniTools/Shared/Diagnostics/DeviceMonitoringFile.swift"):
            self.assertEqual(policy.scope(portable | {path}), "probe")
        self.assertEqual(policy.scope(set()), "probe")

    def test_pr_merge_parents_are_bound_to_the_event_and_renames_keep_both_paths(self):
        env = dict(GITHUB_EVENT_NAME="pull_request", GITHUB_SHA="merge", BASE_SHA="base", PR_HEAD_SHA="pr")
        for parents, diff, mode in [
            (b"merge base pr", b"README.md\0", "portable"),
            (b"merge base pr", b"README.md\0Sources/app.swift\0", "swift"),
            (b"merge base pr", b"README.md\0docs/a.md\nx.swift\0", "swift"),
            (b"merge other pr", b"README.md\0", "probe"),
            (b"merge base other", b"README.md\0", "probe"),
            (b"merge", b"README.md\0", "probe"),
        ]:
            with self.subTest(parents=parents, diff=diff), patch.object(
                    policy, "git", side_effect=[b"merge", parents, diff]) as git:
                self.assertEqual(policy.plan(env), mode)
                if git.call_count == 3:
                    self.assertIn("--no-renames", git.call_args.args)
                    self.assertIn("-z", git.call_args.args)

    def test_push_requires_the_event_base_and_manual_never_reuses(self):
        env = dict(GITHUB_EVENT_NAME="push", GITHUB_SHA="new", BASE_SHA="old")
        with patch.object(policy, "git", side_effect=[b"new", b"new old", b"README.md\0"]):
            self.assertEqual(policy.plan(env), "portable")
        with patch.object(policy, "git", side_effect=[b"new", b"new intermediate"]):
            self.assertEqual(policy.plan(env), "probe")
        with patch.object(policy, "git", return_value=b"new"), patch.object(policy, "api") as api:
            self.assertEqual(policy.plan(dict(env, GITHUB_EVENT_NAME="workflow_dispatch")), "probe")
            api.assert_not_called()

    def test_exemption_requires_exact_version_only_replacement(self):
        old = dict(CFBundleShortVersionString="2026.12.28.1", CFBundleVersion="1")
        new = dict(old, CFBundleShortVersionString="2026.12.28.2")
        for modified, mode, accept in [(new, b"100644", True), (new, b"120000", False),
                                       (dict(new, CFBundleVersion="2"), b"100644", False),
                                       (dict(new, SentryEnvironment="test"), b"100644", False)]:
            values = [b"head prior", b"Support/Info.plist\0", b"100644 blob sha", mode + b" blob sha",
                      plistlib.dumps(old), plistlib.dumps(modified)]
            with patch.object(policy, "git", side_effect=values):
                self.assertEqual(policy.same_inputs("prior", "head"), accept)
        for paths in (b".github/workflows/codeql.yml\0", b"Support/Info.plist\0Package.resolved\0"):
            with patch.object(policy, "git", side_effect=[b"head prior", paths]):
                self.assertFalse(policy.same_inputs("prior", "head"))


class WeeklyScanTests(unittest.TestCase):
    def setUp(self):
        self.now = datetime(2026, 12, 28, 12, 22, tzinfo=timezone.utc)
        success = dict(status="completed", conclusion="success")
        repo = dict(full_name=policy.REPOSITORY)
        self.run = dict(success, id=52, head_sha="head", event="push", head_branch="master",
                        path=".github/workflows/codeql.yml", run_attempt=2, created_at="2026-12-28T08:10:37Z",
                        repository=repo, head_repository=repo)
        self.job = dict(success, id=161, name="Analyze (swift)", run_id=52, run_attempt=2,
                        head_branch="master", head_sha="head", labels=["macos-26"],
                        steps=[dict(success, name=name) for name in (
                            "Check out repository", "Initialize CodeQL", "Build and test under Swift CodeQL",
                            "Perform CodeQL analysis")])
        self.job["steps"][-1].update(started_at="2026-12-28T08:32:37Z", completed_at="2026-12-28T08:34:24Z")
        self.scan = dict(category="/language:swift", ref="refs/heads/master", commit_sha="head",
                         analysis_key=".github/workflows/codeql.yml:analyze-swift", rules_count=27,
                         tool=dict(name="CodeQL"), created_at="2026-12-28T08:34:12Z", error="", warning="")

    def accepted(self):
        data = [{"workflow_runs": [self.run]}, {"jobs": [self.job]}, [self.scan]]
        with patch.object(policy, "api", side_effect=data), patch.object(policy, "complete_build", return_value=True):
            return policy.recent_scan("head", self.now)

    def test_recent_full_push_is_required(self):
        self.assertTrue(self.accepted())
        for obj, overrides in (
            (self.run, dict(event="pull_request")), (self.run, dict(event="schedule")),
            (self.run, dict(head_repository=dict(full_name="other/fork"))),
            (self.run, dict(created_at="2026-12-27T23:00:00Z")), (self.run, dict(head_branch="feature")),
            (self.run, dict(path=".github/workflows/ci.yml")), (self.run, dict(conclusion="cancelled")),
            (self.job, dict(head_sha="other")), (self.job, dict(run_attempt=1)),
            (self.job, dict(conclusion="skipped")), (self.job["steps"][2], dict(conclusion="skipped")),
            (self.scan, dict(rules_count=0)), (self.scan, dict(category="/language:ruby")),
            (self.scan, dict(commit_sha="other")), (self.scan, dict(warning="incomplete")),
            (self.scan, dict(created_at="2026-12-28T07:00:00Z")),
        ):
            with self.subTest(overrides=overrides), patch.dict(obj, overrides):
                self.assertFalse(self.accepted())

    def test_logs_require_real_tests_and_complete_swift_coverage(self):
        for tests, scanned, accepted in [(351, 2, True), (0, 2, False), (351, 1, False)]:
            log = (f"Test Suite 'All tests' passed\nExecuted {tests} tests, with 0 failures\n"
                   f"CodeQL scanned {scanned} out of 2 Swift files")
            with patch.object(policy, "git", return_value=b"Package.swift\0Sources/F.swift\0"), \
                    patch.object(subprocess, "check_output", return_value=log.encode()):
                self.assertEqual(policy.complete_build(161, "head"), accepted)

    def test_missing_or_inaccessible_evidence_runs_the_full_suite(self):
        env = dict(GITHUB_EVENT_NAME="schedule", GITHUB_REPOSITORY=policy.REPOSITORY,
                   GITHUB_REF="refs/heads/master", GITHUB_SHA="head")
        for error in (KeyError(), IndexError(), subprocess.TimeoutExpired("gh", 15),
                      subprocess.CalledProcessError(1, "gh")):
            with patch.object(policy, "git", return_value=b"head"), patch.object(policy, "api", side_effect=error):
                self.assertEqual(policy.plan(env), "probe")
