"""Choose portable checks, Swift tests, or Swift tests with the SDK probe."""
from datetime import datetime, timedelta, timezone
import json
import os
import plistlib
import re
import subprocess


REPOSITORY = "oh-my-brew/miniTools"
PLIST = "Support/Info.plist"
PORTABLE = {
    "AGENTS.md", "DISTRIBUTION.md", "LICENSE", "README.md", "THIRD_PARTY_NOTICES.md",
    "Gemfile", "Gemfile.lock", ".github/dependabot.yml", ".github/workflows/release-request.yml",
}
PROBE = {
    "Package.swift", "Package.resolved", "Scripts/ci-check.sh", ".github/workflows/ci.yml",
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
                                                       "Scripts/sentry_")) for p in paths):
        return "probe"
    return "swift"


def same_inputs(previous, head):
    if previous == head:
        return True
    # The default release coordinator changes only the display version. Verify
    # the exact replacement, including the file mode, rather than trusting a tag.
    if git("rev-list", "-1", "--parents", head).decode().split() != [head, previous]:
        return False
    if changed(previous, head) != {PLIST}:
        return False
    for commit in (previous, head):
        if not git("ls-tree", commit, "--", PLIST).startswith(b"100644 blob "):
            return False
    original = git("show", f"{previous}:{PLIST}")
    before = plistlib.loads(original)
    after = git("show", f"{head}:{PLIST}")
    version = plistlib.loads(after)["CFBundleShortVersionString"]
    if (not re.fullmatch(r"[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[1-9][0-9]*", version)
            or version == before["CFBundleShortVersionString"]
            or plistlib.dumps(before, sort_keys=False) != original):
        return False
    datetime.strptime(version.rsplit(".", 1)[0], "%Y.%m.%d")
    before["CFBundleShortVersionString"] = version
    return plistlib.dumps(before, sort_keys=False) == after


def api(path):
    return json.loads(subprocess.check_output(
        ["gh", "api", f"repos/{REPOSITORY}/{path}"], timeout=15, stderr=subprocess.DEVNULL))


def success(record):
    return record["status"] == "completed" and record["conclusion"] == "success"


def timestamp(value):
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def complete_build(job_id, head):
    # The analysis API does not report file coverage. Keep logs in memory only.
    log = subprocess.check_output(
        ["gh", "api", f"repos/{REPOSITORY}/actions/jobs/{job_id}/logs"],
        timeout=45, stderr=subprocess.DEVNULL)
    count = git("ls-tree", "-rz", "--name-only", head).count(b".swift\0")
    return (count > 0 and f"CodeQL scanned {count} out of {count} Swift files".encode() in log
            and re.search(rb"Test Suite 'All tests' passed[^\n]*\n[^\n]*Executed [1-9][0-9]* tests, with 0 failures",
                          log) is not None)


def recent_scan(head, now):
    # Only the latest mainline push can supply evidence. Never chain skips or
    # accept a PR check, an artifact, or a green workflow with a skipped Mac.
    run = api("actions/workflows/codeql.yml/runs?branch=master&event=push&per_page=1")["workflow_runs"][0]
    sha, run_id, attempt = run["head_sha"], run["id"], run["run_attempt"]
    if not (success(run) and run["path"] == ".github/workflows/codeql.yml" and run["event"] == "push"
            and run["head_branch"] == "master" and run["repository"]["full_name"] == REPOSITORY
            and run["head_repository"]["full_name"] == REPOSITORY
            and now - timedelta(hours=12) <= timestamp(run["created_at"]) <= now
            and same_inputs(sha, head)):
        return False
    jobs = api(f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")["jobs"]
    job, = [j for j in jobs if j["name"] == "Analyze (swift)"]
    if not (success(job) and job["run_id"] == run_id and job["run_attempt"] == attempt
            and job["head_branch"] == "master" and job["head_sha"] == sha and job["labels"] == ["macos-26"]):
        return False
    steps = {step["name"]: step for step in job["steps"]}
    if not all(success(steps[name]) for name in (
            "Check out repository", "Initialize CodeQL", "Build and test under Swift CodeQL",
            "Perform CodeQL analysis")):
        return False
    analysis = steps["Perform CodeQL analysis"]
    scans = api("code-scanning/analyses?ref=refs%2Fheads%2Fmaster&tool_name=CodeQL&per_page=20")
    if any(s["ref"] == "refs/heads/master" and s["commit_sha"] == sha and s["tool"]["name"] == "CodeQL"
           and s["analysis_key"] == ".github/workflows/codeql.yml:analyze-swift"
           and s["category"] == "/language:swift" and s["rules_count"] > 0
           and s["error"] == "" and s["warning"] == ""
           and timestamp(analysis["started_at"]) <= timestamp(s["created_at"])
           <= timestamp(analysis["completed_at"]) <= now for s in scans) and complete_build(job["id"], head):
        print(f"Reusing Swift analysis from master push {run_id}, attempt {attempt}, commit {sha}")
        return True
    return False


def select(env):
    event, head = env["GITHUB_EVENT_NAME"], env["GITHUB_SHA"]
    if git("rev-parse", "HEAD").decode().strip() != head:
        return "probe"
    if event == "schedule":
        if (env["GITHUB_REPOSITORY"] == REPOSITORY and env["GITHUB_REF"] == "refs/heads/master"
                and recent_scan(head, datetime.now(timezone.utc))):
            return "reuse"
    elif event in ("pull_request", "push"):
        base = env["BASE_SHA"]
        parents = git("rev-list", "-1", "--parents", head).decode().split()[1:]
        if event == "pull_request" and parents == [base, env["PR_HEAD_SHA"]]:
            return scope(changed(base, head))
        if event == "push" and parents[:1] == [base]:
            return scope(changed(base, head))
    return "probe"


def plan(env):
    try:
        return select(env)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, TypeError, plistlib.InvalidFileException):
        print("Incomplete evidence, requesting full macOS validation")
        return "probe"


if __name__ == "__main__":
    mode = plan(os.environ)
    print(f"Validation scope: {mode}")
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"mode={mode}", file=output)
