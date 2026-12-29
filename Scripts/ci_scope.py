"""Choose portable checks, Swift tests, or Swift tests with the SDK probe."""
import json
import os
import re
import subprocess


REPOSITORY = "oh-my-brew/miniTools"
POLICY = {".github/workflows/ci.yml", "Scripts/ci_scope.py", "Scripts/ci-check.sh"}
PORTABLE = {
    "AGENTS.md", "DISTRIBUTION.md", "LICENSE", "README.md", "THIRD_PARTY_NOTICES.md",
    "Gemfile", "Gemfile.lock", ".github/dependabot.yml",
}
PROBE = {
    "Package.swift", "Package.resolved", "Scripts/ci-check.sh", ".github/workflows/ci.yml", "install.sh",
    "Scripts/assemble-app.sh", "Scripts/build-release-app.sh", "Scripts/notarize-release.sh",
    "Scripts/release_version.py", "Sources/MiniTools/Shared/AppVersion.swift",
    "Sources/MiniTools/App/AppDelegate.swift", "Sources/MiniTools/Shared/Settings/MonitoringSettingsSection.swift",
    "Tests/MiniToolsTests/Shared/DeviceMonitoringFileTests.swift",
    "Tests/MiniToolsTests/Shared/SentryConfigurationTests.swift",
}


def git(*args):
    return subprocess.check_output(["git", *args], timeout=20)


def changed(base, head):
    # NUL separation and both sides of renames, without GitHub's file-list limit.
    paths = git("diff", "--no-renames", "--ignore-submodules=none", "--name-only", "-z", base, head, "--")
    return set(paths.decode().split("\0")) - {""}


def scope(paths):
    if paths and all(p in PORTABLE or re.fullmatch(r"docs/[^/]+\.md|Tests/ReleaseWorkflow/test_\w+\.py", p)
                     for p in paths):
        return "portable"
    if not paths or paths & PROBE or any(p.startswith(("Sources/MiniTools/Shared/Diagnostics/",
                                                       "Sources/OmcliLauncher/", "Sources/CZlib/", "Tests/Launcher/",
                                                       "Scripts/sentry_")) for p in paths):
        return "probe"
    return "swift"


def api(path):
    return json.loads(subprocess.check_output(
        ["gh", "api", f"repos/{REPOSITORY}/{path}"], timeout=15, stderr=subprocess.DEVNULL))


def success(record):
    return record["status"] == "completed" and record["conclusion"] == "success"


def tested_merge(base, head, mode):
    # A successful check name alone does not identify the tested PR merge tree.
    pr, = api(f"commits/{head}/pulls")
    if not (pr["merged_at"] and pr["merge_commit_sha"] == head and pr["base"]["sha"] == base
            and pr["base"]["ref"] == "master" and pr["base"]["repo"]["full_name"] == REPOSITORY
            and pr["head"]["repo"]["full_name"] == REPOSITORY):
        return False
    sha = pr["head"]["sha"]
    tree = git("rev-parse", f"{head}^{{tree}}").decode().strip()
    if api(f"git/commits/{sha}")["tree"]["sha"] != tree:
        return False
    runs = api(f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={sha}&per_page=1")
    run = runs["workflow_runs"][0]
    if not (success(run) and run["event"] == "pull_request" and run["path"] == ".github/workflows/ci.yml"
            and run["repository"]["full_name"] == run["head_repository"]["full_name"] == REPOSITORY
            and run["head_sha"] == sha and run["head_branch"] == pr["head"]["ref"]):
        return False
    run_id, attempt = run["id"], run["run_attempt"]
    jobs = api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    job, = [j for j in jobs if j["name"] == "Build and test"]
    if not (success(job) and job["run_id"] == run_id and job["run_attempt"] == attempt
            and job["head_sha"] == sha and job["labels"] == ["macos-26"]):
        return False
    required = {"Check out repository", f"Verify tree {tree} for PR {pr['number']}",
                "Validate source and run the selected suite"}
    if mode == "probe":
        required.add("Match all three arm64 test executables to their symbols")
    if not required <= {step["name"] for step in job["steps"] if success(step)}:
        return False
    print(f"Verified PR #{pr['number']} CI {run_id} attempt {attempt}, tree {tree}")
    return True


def select(env):
    event, head = env["GITHUB_EVENT_NAME"], env["GITHUB_SHA"]
    if event not in ("pull_request", "push") or git("rev-parse", "HEAD").decode().strip() != head:
        return "probe"
    base = env["BASE_SHA"]
    parents = git("rev-list", "-1", "--parents", head).decode().split()[1:]
    if event == "pull_request" and parents == [base, env["PR_HEAD_SHA"]]:
        return scope(changed(base, head))
    if event == "push" and parents == [base]:
        paths = changed(base, head)
        mode = scope(paths)
        if (mode != "portable" and paths and not paths & POLICY and env["GITHUB_REPOSITORY"] == REPOSITORY
                and env["GITHUB_REF"] == "refs/heads/master" and tested_merge(base, head, mode)):
            return "reuse"
        return mode
    return "probe"


def plan(env):
    try:
        return select(env)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, TypeError):
        print("Incomplete evidence, requesting full macOS validation")
        return "probe"


if __name__ == "__main__":
    mode = plan(os.environ)
    print(f"Validation scope: {mode}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"mode={mode}", file=output)
