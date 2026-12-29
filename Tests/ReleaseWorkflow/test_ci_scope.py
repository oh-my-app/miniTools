"""Offline policy checks. No runner state, Actions tokens or network required."""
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
        for path in ("Package.swift", "Package.resolved", "Scripts/sentry_probe.py", "install.sh",
                     "Sources/OmcliLauncher/Cache.swift", "Tests/Launcher/check_exec.py",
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


class MainlineTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(GITHUB_EVENT_NAME="push", GITHUB_REPOSITORY=policy.REPOSITORY,
                        GITHUB_REF="refs/heads/master", BASE_SHA="base", GITHUB_SHA="new")
        repo = dict(full_name=policy.REPOSITORY)
        self.pr = dict(number=141, merged_at="merged", merge_commit_sha="new",
                       head=dict(repo=repo, ref="feature", sha="pr"), base=dict(repo=repo, sha="base", ref="master"))
        success = dict(status="completed", conclusion="success")
        self.run = dict(success, id=52, head_sha="pr", event="pull_request", head_branch="feature",
                        path=".github/workflows/ci.yml", run_attempt=2, repository=repo, head_repository=repo)
        self.job = dict(success, name="Build and test", run_id=52, run_attempt=2, head_sha="pr", labels=["macos-26"],
                        steps=[dict(success, name=name) for name in (
                            "Check out repository", "Verify tree tree for PR 141", "Validate source and run the selected suite",
                            "Match all three arm64 test executables to their symbols")])

    def plan(self, path="Package.swift", tree="tree"):
        data = [[self.pr], {"tree": {"sha": tree}}, {"workflow_runs": [self.run]}, {"jobs": [self.job]}]
        with patch.object(policy, "api", side_effect=data), patch.object(
                policy, "git", side_effect=[b"new", b"new base", path.encode() + b"\0", b"tree"]):
            return policy.plan(self.env)

    def test_same_repository_squash_requires_exact_tested_tree_and_complete_attempt(self):
        self.assertEqual(self.plan(), "reuse")
        self.assertEqual(self.plan(tree="other"), "probe")
        for obj, overrides in (
            (self.pr, dict(merged_at=None)), (self.pr, dict(merge_commit_sha="other")),
            (self.pr["base"], dict(sha="other")), (self.pr["head"], dict(repo=dict(full_name="fork"))),
            (self.run, dict(event="push")), (self.run, dict(head_repository=dict(full_name="fork"))),
            (self.run, dict(head_sha="other")), (self.run, dict(conclusion="cancelled")),
            (self.run, dict(path=".github/workflows/other.yml")), (self.job, dict(labels=["ubuntu-latest"])),
            (self.job, dict(run_attempt=1)), (self.job, dict(head_sha="other")),
            (self.job["steps"][1], dict(name="Verify tree other for PR 141")),
            (self.job["steps"][1], dict(name="Verify tree tree for PR 42")),
            (self.job["steps"][2], dict(conclusion="skipped")), (self.job["steps"][3], dict(conclusion="skipped")),
        ):
            with self.subTest(overrides=overrides), patch.dict(obj, overrides):
                self.assertEqual(self.plan(), "probe")

    def test_policy_changes_cannot_attest_themselves_and_swift_without_probe_still_tests(self):
        for path in policy.POLICY:
            self.assertNotEqual(self.plan(path), "reuse")
        self.job["steps"].pop()
        self.assertEqual(self.plan("Sources/MiniTools/Foo.swift"), "reuse")
        self.job["steps"].pop()
        self.assertEqual(self.plan("Sources/MiniTools/Foo.swift"), "swift")

    def test_missing_or_inaccessible_evidence_runs_the_full_suite(self):
        for error in (KeyError(), IndexError(), subprocess.TimeoutExpired("gh", 15),
                      subprocess.CalledProcessError(1, "gh")):
            with patch.object(policy, "git", side_effect=[b"new", b"new base", b"Package.swift\0"]), \
                    patch.object(policy, "api", side_effect=error):
                self.assertEqual(policy.plan(self.env), "probe")
