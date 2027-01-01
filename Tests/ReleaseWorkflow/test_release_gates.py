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
    def test_sparkle_tools_come_from_the_locked_build_before_signing(self):
        steps = workflow("beta")["jobs"]["package"]["steps"]
        build = next(s for s in steps if "--compile-only" in s.get("run", ""))
        self.assertLess(build["run"].index("--compile-only"),
                        build["run"].index("bash Scripts/check-sparkle-tools.sh .build/release-arm64"))
        self.assertLess(steps.index(build), next(i for i, s in enumerate(steps) if "secrets." in str(s)))
        feed, = [s for s in steps if "generate_appcast" in s.get("run", "")]
        self.assertEqual(set(feed["env"]), {"SPARKLE_ED_PRIVATE_KEY"})
        self.assertIn('echo "SPARKLE_TOOLS=$tools" >> "$GITHUB_ENV"', build["run"])
        self.assertIn("${SPARKLE_TOOLS:?", feed["run"])
        self.assertNotIn("gh release download", feed["run"])
        self.assertNotIn("sparkle-project/Sparkle", str(steps))

    def test_both_sparkle_tools_must_be_runnable(self):
        script = WORKFLOWS.parents[1] / "Scripts/check-sparkle-tools.sh"
        with tempfile.TemporaryDirectory() as scratch:
            tools = Path(scratch) / "artifacts/sparkle/Sparkle/bin"
            tools.mkdir(parents=True)
            command = ["bash", str(script), scratch]
            for name in ("generate_appcast", "sign_update"):
                self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)
                tool = tools / name
                tool.write_text('#!/bin/sh\ntest "$1" = --help\n')
                tool.chmod(0o755)
            self.assertEqual(subprocess.check_output(command, text=True).strip(), str(tools))
            (tools / "sign_update").write_text("#!/bin/sh\nexit 1\n")
            self.assertNotEqual(subprocess.run(command, capture_output=True).returncode, 0)

    def test_publication_and_signing_workflows_are_distinct(self):
        beta, notarize, sign = map(workflow, ("beta", "release", "signing-rehearsal"))
        self.assertEqual(beta["name"], "Publish Beta and Stable Release")
        self.assertEqual(notarize["name"], "Sign and Notarize (No Publication)")
        self.assertFalse(notarize["jobs"]["release"]["with"]["publish"])
        self.assertEqual(sign["name"], "Developer ID Signing Only (No Notarization or Publication)")
        promote = beta["jobs"]["promote"]
        self.assertEqual(promote["permissions"], {"contents": "write", "pull-requests": "write", "statuses": "write"})
        self.assertTrue(promote["steps"][-2]["run"].endswith("sentry_release.py production"))
        self.assertEqual(promote["steps"][-1]["run"],
                         "python3 .release-automation/scripts/verify_release.py --test-context 'Build and test' --apply")

    def test_manual_signing_rehearsal_has_no_publication_path(self):
        rehearsal = workflow("signing-rehearsal")
        self.assertEqual(set(rehearsal["on"]), {"workflow_dispatch"})
        self.assertEqual(rehearsal["permissions"], {"contents": "read"})
        job, = rehearsal["jobs"].values()
        self.assertIn("github.ref == 'refs/heads/main'", job["if"])
        checkout, ruby, compile_step, sign = job["steps"]
        self.assertFalse(checkout["with"]["persist-credentials"])
        self.assertNotIn("secrets.", str([checkout, ruby, compile_step]))
        self.assertIn("--compile-only", compile_step["run"])
        self.assertEqual(sign["run"].strip().splitlines()[-1], "bundle exec fastlane mac signing_rehearsal")
        self.assertIn("gh api meta", sign["run"])
        self.assertLess(sign["run"].index("unset GH_TOKEN"), sign["run"].index("bundle exec fastlane"))
        self.assertEqual(str(rehearsal).count("secrets."), 2)
        fastfile = (WORKFLOWS.parents[1] / "fastlane/Fastfile").read_text()
        lane = fastfile.split("lane :signing_rehearsal do", 1)[1].split("\n  end", 1)[0]
        self.assertIn("readonly: true", lane)
        self.assertIn("Scripts/package-release.sh", lane)
        for command in ["notarize", "mini_tools_package(", "gh release", "upload-artifact", "fast_beta"]:
            self.assertNotIn(command, lane + str(job))

    def test_only_new_writer_labels_or_exact_dispatch_can_request_a_candidate(self):
        beta = workflow("beta")
        policy = json.loads(beta["env"]["RELEASE_POLICY"])
        self.assertEqual(policy["repository"], "oh-my-app/miniTools")
        self.assertEqual(policy["archive"], "sparkle-zip")
        self.assertEqual(policy["version_file"], "Support/Info.plist")
        self.assertRegex("Sources/MiniTools/Feature+Menu.swift", "^" + policy["allowed_source"] + "$")
        self.assertNotRegex("Package.swift", policy["allowed_source"])
        self.assertFalse((WORKFLOWS / "release-request.yml").exists())
        self.assertEqual(set(beta["on"]), {"pull_request_target", "workflow_dispatch"})
        self.assertEqual(beta["on"]["pull_request_target"], {"types": ["labeled"], "branches": ["main"]})
        self.assertTrue(beta["on"]["workflow_dispatch"]["inputs"]["source_ref"]["required"])
        self.assertNotIn("allow-unsafe-pr-checkout", str(beta))
        prepare = beta["jobs"]["prepare"]
        for check in ["github.repository == 'oh-my-app/miniTools'", "github.event_name == 'workflow_dispatch'",
                      "github.event_name == 'pull_request_target'", "github.event.action == 'labeled'",
                      "github.event.label.name == 'release'", "github.event.repository.default_branch",
                      "pull_request.base.ref == github.event.repository.default_branch",
                      "pull_request.head.repo.full_name == github.repository", "!github.event.pull_request.draft",
                      "!startsWith(github.event.pull_request.head.ref, 'release/auto-')"]:
            self.assertIn(check, prepare["if"])
        checkout, request = prepare["steps"]
        self.assertEqual(checkout["with"]["repository"], "oh-my-app/release-ci")
        self.assertFalse(checkout["with"]["persist-credentials"])
        self.assertEqual(request["env"]["PROTECTED_RELEASE_REQUEST"], "1")
        self.assertEqual(request["run"], "python3 .release-automation/scripts/fast_release.py prepare")

    def test_only_default_branch_prepares_and_empty_candidates_do_nothing(self):
        beta = workflow("beta")
        jobs = beta["jobs"]
        prepare = jobs["prepare"]
        self.assertEqual(prepare["steps"][1]["env"]["CANDIDATE_SKIP_PR_CI"], "1")
        self.assertEqual(prepare["steps"][1]["env"]["VERSION_SCHEME"], "compact")
        feed = next(step["run"] for step in jobs["package"]["steps"] if "generate_appcast" in step.get("run", ""))
        self.assertLess(feed.index("generate_appcast"), feed.index("release_version.py feeds"))
        self.assertIn('for feed in dist/appcast.xml dist/appcast-beta.xml', feed)
        self.assertIn('sign_update" --ed-key-file - --verify "$feed"', feed)
        self.assertIn('sign_update" --ed-key-file - --verify "dist/miniTools-$VERSION.zip"', feed)
        for job in ["test", "security", "package", "beta", "promote"]:
            self.assertEqual(jobs[job]["if"], "needs.prepare.outputs.candidate != ''")
        for job in ["test", "security"]:
            self.assertEqual(jobs[job]["steps"][0]["with"]["ref"], "${{ needs.prepare.outputs.candidate }}")
        self.assertEqual(jobs["security"]["strategy"]["matrix"]["language"], ["actions", "ruby", "python"])
        for job in [jobs["security"], workflow("codeql")["jobs"]["analyze"]]:
            self.assertEqual(job["steps"][-2]["id"], "scan")
            self.assertRegex(job["steps"][-1]["uses"], r"^oh-my-app/release-ci/actions/codeql-gate@[0-9a-f]{40}$")
            self.assertEqual(job["steps"][-1]["with"]["results"], "${{ steps.scan.outputs.sarif-output }}")
        self.assertEqual(jobs["security-status"]["needs"], ["prepare", "security"])
        self.assertEqual(jobs["security-status"]["permissions"], {"statuses": "write"})
        self.assertEqual(workflow("codeql")["jobs"]["required"]["needs"], "analyze")
        scan = jobs["security"]["steps"][-2]["with"]
        self.assertEqual(scan["sha"], "${{ needs.prepare.outputs.candidate }}")
        self.assertEqual(scan["ref"], "refs/heads/release/auto-${{ github.run_id }}")
        self.assertEqual(jobs["promote"]["needs"], ["prepare", "test", "report", "security", "security-status", "beta"])

    def test_tests_and_status_writer_share_no_runner_or_test_outputs(self):
        jobs = workflow("beta")["jobs"]
        test, report = jobs["test"], jobs["report"]
        self.assertEqual(test["permissions"], {"contents": "read"})
        self.assertNotIn("outputs", test)
        self.assertNotIn("secrets.", str(test))
        self.assertNotIn("github.token", str(test))
        self.assertFalse(test["steps"][0]["with"]["persist-credentials"])
        self.assertIn("HEAD^{tree}", test["steps"][1]["run"])
        self.assertEqual(report["needs"], ["prepare", "test"])
        self.assertEqual(report["runs-on"], "ubuntu-latest")
        self.assertEqual(report["permissions"], {"statuses": "write", "pull-requests": "read"})
        self.assertIn("!cancelled()", report["if"])
        self.assertIn("needs.prepare.outputs.candidate != ''", report["if"])
        step, = report["steps"]
        self.assertNotIn("uses", step)
        self.assertEqual(step["env"]["OUTCOME"], "${{ needs.test.result }}")
        self.assertNotIn("needs.test.outputs", str(report))

    def test_only_trusted_inputs_and_signing_job_artifact_reach_publication(self):
        jobs = workflow("beta")["jobs"]
        package = jobs["package"]
        self.assertEqual(package["steps"][0]["with"]["ref"], "${{ github.sha }}")
        self.assertEqual(package["steps"][0]["with"]["fetch-depth"], 0)
        self.assertNotIn("GH_TOKEN", package["env"])
        self.assertNotIn("actions/cache", str(package))
        self.assertNotIn("bundler-cache", str(package))
        steps = package["steps"]
        commands = [s.get("run", "") for s in steps]
        stage = next(i for i, cmd in enumerate(commands) if "stage_release_inputs.py" in cmd)
        compile_step = next(i for i, cmd in enumerate(commands) if "--compile-only" in cmd)
        first_secret = next(i for i, step in enumerate(steps) if "secrets." in str(step))
        self.assertLess(stage, compile_step)
        self.assertLess(compile_step, first_secret)
        self.assertIn("fast_release.py check", commands[first_secret])
        signing = steps[commands.index("bundle exec fastlane fast_beta")]
        self.assertEqual(signing["env"]["MINITOOLS_USE_COMPILED_IMAGES"], "1")
        self.assertNotIn("swift test", str(package))
        self.assertEqual(package["outputs"]["artifact"], "${{ steps.archive.outputs.artifact-id }}")
        archive, = [s for s in steps if s.get("id") == "archive"]
        self.assertTrue(archive["uses"].startswith("actions/upload-artifact@"))
        beta = jobs["beta"]
        self.assertEqual(beta["needs"], ["prepare", "package"])
        download, = [s for s in beta["steps"] if s.get("uses", "").startswith("actions/download-artifact@")]
        self.assertEqual(download["with"]["artifact-ids"], "${{ needs.package.outputs.artifact }}")
        self.assertNotIn("name", download["with"])
        for job in ("prepare", "beta", "promote"):
            for step in jobs[job]["steps"]:
                if step.get("uses", "").startswith("actions/checkout@"):
                    self.assertEqual(step["with"]["repository"], "oh-my-app/release-ci")

    def test_required_pr_check_defaults_to_macos_and_uses_the_base_policy(self):
        ci, codeql = workflow("ci"), workflow("codeql")
        self.assertIsNone(ci["on"]["pull_request"])
        self.assertIn("pull_request", codeql["on"])
        self.assertEqual(ci["on"]["push"]["branches"], ["main"])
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
        self.assertIn("MiniTools MiniToolsPowerHelper omcli", probe)
        self.assertIn('Tests/Launcher/check_exec.py "$archive/Helpers/omcli"', probe)

    def test_only_scheduled_and_manual_runs_trace_swift_and_candidates_always_test(self):
        codeql = workflow("codeql")
        self.assertEqual(codeql["on"]["push"]["branches"], ["main"])
        self.assertIn("workflow_dispatch", codeql["on"])
        self.assertIn("schedule", codeql["on"])
        self.assertNotIn("if", codeql["jobs"]["analyze"])
        self.assertEqual(codeql["jobs"]["analyze"]["strategy"]["matrix"]["language"], ["actions", "ruby", "python"])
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
        report = workflow("beta")["jobs"]["report"]["steps"][0]["run"]
        # Exercise the actual report step with no credentials and no network.
        mocks = r'''
sleep() { :; }
gh() {
    case "$*" in
        *pulls/42*) jq -n --arg sha "$PR_HEAD" --arg branch "$BRANCH" \
            '{state:"open",draft:false,base:{ref:"main"},head:{repo:{full_name:"owner/repo"},ref:$branch,sha:$sha}}' ;;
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
        for pr, branch, outcome, receipt, posted, success in [
            ("head", "release/auto-99", "success", "123", "success", True),
            ("other", "release/auto-99", "success", "123", None, False),
            ("head", "release/auto-98", "success", "123", None, False),
            ("head", "release/auto-99", "failure", "123", "failure", False),
            ("head", "release/auto-99", "success", "456", "success", False),
        ]:
            with self.subTest(pr=pr, branch=branch, outcome=outcome, receipt=receipt), \
                    tempfile.TemporaryDirectory() as directory:
                env = dict(PATH=os.environ["PATH"], GITHUB_SERVER_URL="https://example.invalid",
                           GITHUB_REPOSITORY="owner/repo", GITHUB_RUN_ID="99",
                           RELEASE_JSON='{"pr":42,"candidate":"head","run_id":99}',
                           CANDIDATE="head", PR_HEAD=pr, BRANCH=branch, OUTCOME=outcome, RECEIPT=receipt)
                result = subprocess.run(["bash", "-c", mocks + report], cwd=directory, env=env,
                                        capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode == 0, success, result.stderr)
                posts = Path(directory, "posts")
                if posted:
                    self.assertEqual(len(posts.read_text().splitlines()), 1)
                    self.assertIn(f"state={posted}", posts.read_text())
                else:
                    self.assertFalse(posts.exists())
