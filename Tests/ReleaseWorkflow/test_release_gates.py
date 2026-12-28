"""Exercise the default-branch release boundary without contacting GitHub."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


WORKFLOWS = Path(__file__).resolve().parents[2] / ".github/workflows"


def workflow(name):
    # The runner's Ruby includes a YAML parser. Normalize YAML 1.1's boolean "on".
    script = 'w = YAML.safe_load(File.read(ARGV[0])); w["on"] ||= w.delete(true); print JSON.generate(w)'
    return json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", script, str(WORKFLOWS / (name + ".yml"))], text=True))


class ReleaseGateTests(unittest.TestCase):
    def test_signal_is_unprivileged_and_only_for_ready_labeled_sources(self):
        signal = workflow("release-request")
        self.assertEqual(signal["name"], "Release request")
        self.assertEqual(signal["permissions"], {})
        self.assertEqual(signal["on"], {"pull_request": {
            "types": ["labeled", "synchronize", "ready_for_review"], "branches": ["master"]}})
        self.assertEqual(list(signal["jobs"]), ["request"])
        request = signal["jobs"]["request"]
        self.assertNotIn("permissions", request)
        for check in ["head.repo.full_name == github.repository", "!github.event.pull_request.draft",
                      "!startsWith(github.head_ref, 'release/auto-')", "github.event.label.name == 'release'",
                      "contains(github.event.pull_request.labels.*.name, 'release')"]:
            self.assertIn(check, request["if"])
        self.assertEqual(len(request["steps"]), 1)
        step = request["steps"][0]
        self.assertNotIn("uses", step)
        self.assertNotIn("${{", step["run"])
        self.assertTrue(step["run"].startswith("echo "))

    def test_only_default_branch_prepares_and_empty_candidates_do_nothing(self):
        beta = workflow("beta")
        self.assertEqual(set(beta["on"]), {"workflow_run", "workflow_dispatch"})
        self.assertEqual(beta["on"]["workflow_run"], {"workflows": ["Release request"], "types": ["completed"]})
        jobs = beta["jobs"]
        prepare = jobs["prepare"]
        for check in ["github.event.repository.default_branch", "workflow_run.conclusion == 'success'",
                      "workflow_run.event == 'pull_request'", "workflow_run.path == '.github/workflows/release-request.yml'",
                      "workflow_run.run_attempt == 1", "workflow_run.head_repository.full_name == github.repository"]:
            self.assertIn(check, prepare["if"])
        self.assertEqual(prepare["steps"][0]["with"]["repository"], "oh-my-infra/brew-ci")
        self.assertEqual(prepare["steps"][1]["env"]["CANDIDATE_SKIP_PR_CI"], "1")
        for job in ["test", "security", "package", "beta", "promote"]:
            self.assertEqual(jobs[job]["if"], "needs.prepare.outputs.candidate != ''")
        for job in ["test", "security", "package"]:
            self.assertEqual(jobs[job]["steps"][0]["with"]["ref"], "${{ needs.prepare.outputs.candidate }}")
        self.assertEqual(jobs["security"]["strategy"]["matrix"]["language"], ["actions", "ruby"])
        scan = jobs["security"]["steps"][-1]["with"]
        self.assertEqual(scan["sha"], "${{ needs.prepare.outputs.candidate }}")
        self.assertEqual(scan["ref"], "refs/heads/release/auto-${{ github.run_id }}")
        self.assertEqual(jobs["promote"]["needs"], ["prepare", "test", "security", "beta"])

    def test_pr_has_full_checks_and_mainline_build_is_shared_with_swift_analysis(self):
        ci, codeql = workflow("ci"), workflow("codeql")
        self.assertIn("pull_request", ci["on"])
        self.assertIn("pull_request", codeql["on"])
        self.assertNotIn("push", ci["on"])
        self.assertIn("master", codeql["on"]["push"]["branches"])
        pr = ci["jobs"]["test"]
        self.assertEqual(pr["name"], "Build and test")
        self.assertNotIn("if", pr)
        self.assertNotIn("if", codeql["jobs"]["analyze"])
        swift = codeql["jobs"]["analyze-swift"]
        self.assertEqual(swift["if"], "github.event_name != 'pull_request'")
        self.assertEqual(swift["steps"][1]["with"]["build-mode"], "manual")
        for job in [pr, swift, workflow("beta")["jobs"]["test"]]:
            self.assertEqual(job["runs-on"], "macos-26")
            self.assertEqual(sum("bash Scripts/ci-check.sh" in step.get("run", "") for step in job["steps"]), 1)

    def test_status_requires_exact_pr_checkout_result_and_receipt(self):
        report = workflow("beta")["jobs"]["test"]["steps"][-1]["run"]
        # Exercise the actual report step with no credentials and no network.
        mocks = r'''
git() { echo "$CHECKOUT"; }
sleep() { :; }
gh() {
    case "$*" in
        *pulls/42*) echo "$PR_HEAD" ;;
        *"POST repos/owner/repo/statuses/$CANDIDATE "*)
            printf '%s\n' "$*" >> posts
            echo 123 ;;
        *"commits/$CANDIDATE/status"*)
            jq -n --arg sha "$CANDIDATE" --arg state "$state" --arg url "$target" --argjson id "$RECEIPT" \
                '{sha:$sha, statuses:[{id:$id,context:"Build and test",state:$state,target_url:$url}]}' ;;
        *) return 1 ;;
    esac
}
'''
        for pr, checkout, outcome, receipt, posted, success in [
            ("head", "head", "success", "123", "success", True),
            ("other", "head", "success", "123", None, False),
            ("head", "other", "success", "123", "failure", False),
            ("head", "head", "failure", "123", "failure", False),
            ("head", "head", "success", "456", "success", False),
        ]:
            with self.subTest(pr=pr, checkout=checkout, outcome=outcome, receipt=receipt), \
                    tempfile.TemporaryDirectory() as directory:
                env = dict(PATH=os.environ["PATH"], GITHUB_SERVER_URL="https://example.invalid",
                           GITHUB_REPOSITORY="owner/repo", GITHUB_RUN_ID="99", RELEASE_JSON='{"pr":42}',
                           CANDIDATE="head", PR_HEAD=pr, CHECKOUT=checkout, OUTCOME=outcome, RECEIPT=receipt)
                result = subprocess.run(["bash", "-c", mocks + report], cwd=directory, env=env,
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode == 0, success, result.stderr)
                posts = Path(directory, "posts")
                if posted:
                    self.assertEqual(len(posts.read_text().splitlines()), 1)
                    self.assertIn(f"state={posted}", posts.read_text())
                else:
                    self.assertFalse(posts.exists())
