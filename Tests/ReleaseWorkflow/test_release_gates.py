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
        self.assertEqual(prepare["steps"][1]["env"]["VERSION_SCHEME"], "compact")
        feed = next(step["run"] for step in jobs["package"]["steps"] if "generate_appcast" in step.get("run", ""))
        self.assertLess(feed.index("generate_appcast"), feed.index("release_version.py feeds"))
        self.assertIn('for feed in dist/appcast.xml dist/appcast-beta.xml', feed)
        self.assertIn('sign_update" --ed-key-file - --verify "$feed"', feed)
        self.assertIn('sign_update" --ed-key-file - --verify "dist/miniTools-$VERSION.zip"', feed)
        for job in ["test", "security", "package", "beta", "promote"]:
            self.assertEqual(jobs[job]["if"], "needs.prepare.outputs.candidate != ''")
        for job in ["test", "security", "package"]:
            self.assertEqual(jobs[job]["steps"][0]["with"]["ref"], "${{ needs.prepare.outputs.candidate }}")
        self.assertEqual(jobs["security"]["strategy"]["matrix"]["language"], ["actions", "ruby"])
        scan = jobs["security"]["steps"][-1]["with"]
        self.assertEqual(scan["sha"], "${{ needs.prepare.outputs.candidate }}")
        self.assertEqual(scan["ref"], "refs/heads/release/auto-${{ github.run_id }}")
        self.assertEqual(jobs["promote"]["needs"], ["prepare", "test", "security", "beta"])

    def test_required_pr_check_defaults_to_macos_and_uses_the_base_policy(self):
        ci, codeql = workflow("ci"), workflow("codeql")
        self.assertIsNone(ci["on"]["pull_request"])
        self.assertIn("pull_request", codeql["on"])
        self.assertEqual(ci["on"]["push"]["branches"], ["master"])
        self.assertEqual(ci["permissions"], {"contents": "read"})
        select = ci["jobs"]["scope"]
        self.assertEqual(select["runs-on"], "ubuntu-latest")
        self.assertFalse(select["steps"][0]["with"]["persist-credentials"])
        policy = select["steps"][1]["run"]
        self.assertIn('git show "$BASE_SHA:Scripts/ci_scope.py"', policy)
        self.assertIn('python3 -I "$RUNNER_TEMP/policy.py"', policy)
        self.assertEqual(select["steps"][-1]["run"], "bash Scripts/ci-check.sh portable")
        pr = ci["jobs"]["test"]
        self.assertEqual(pr["name"], "Build and test")
        self.assertEqual(pr["if"], "${{ !cancelled() }}")
        self.assertEqual(pr["needs"], "scope")
        self.assertIn("needs.scope.result != 'success'", pr["runs-on"])
        self.assertIn("needs.scope.outputs.mode == 'portable'", pr["runs-on"])
        self.assertIn("github.event_name == 'push' && needs.scope.outputs.mode == 'reuse'", pr["runs-on"])
        self.assertIn("'ubuntu-latest' || 'macos-26'", pr["runs-on"])
        self.assertIn('test "$RESULT" = success', pr["steps"][0]["run"])
        self.assertIn("HEAD^{tree}", pr["steps"][2]["run"])
        self.assertIn("bash Scripts/ci-check.sh probe", pr["steps"][3]["run"])
        probe = pr["steps"][4]["run"]
        self.assertEqual([s for s in probe.splitlines() if "swift build" in s],
                         [s for s in probe.splitlines() if "--show-bin-path" in s])
        self.assertIn("MiniTools MiniToolsPowerHelper", probe)

    def test_only_scheduled_and_manual_runs_trace_swift_and_candidates_always_test(self):
        codeql = workflow("codeql")
        self.assertIn("master", codeql["on"]["push"]["branches"])
        self.assertIn("workflow_dispatch", codeql["on"])
        self.assertIn("schedule", codeql["on"])
        self.assertNotIn("if", codeql["jobs"]["analyze"])
        self.assertEqual(codeql["jobs"]["analyze"]["strategy"]["matrix"]["language"], ["actions", "ruby"])
        self.assertNotIn("scope", codeql["jobs"])
        swift = codeql["jobs"]["analyze-swift"]
        self.assertEqual(swift["if"], "github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'")
        self.assertEqual(swift["runs-on"], "macos-26")
        self.assertEqual(swift["steps"][2]["with"]["build-mode"], "manual")
        self.assertEqual(swift["steps"][3]["run"], "swift test")
        self.assertEqual(swift["steps"][4]["with"]["category"], "/language:swift")
        candidate = workflow("beta")["jobs"]["test"]
        self.assertEqual(candidate["runs-on"], "macos-26")
        self.assertEqual(candidate["steps"][1]["run"].splitlines()[-1], "bash Scripts/ci-check.sh")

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
