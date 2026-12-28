"""Overlay only the approved candidate inputs on the workflow's trusted checkout."""
import json
import os
import plistlib
import re
import subprocess


def git(*args):
    return subprocess.check_output(["git", *args])


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def stage(meta, base, candidate):
    require(meta["base"] == base and meta["candidate"] == candidate
            and all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (base, candidate, meta["tree"])),
            "Invalid release identity")
    require(git("rev-parse", "HEAD").decode().strip() == base and
            git("rev-parse", candidate + "^{tree}").decode().strip() == meta["tree"],
            "Unexpected checkout or candidate tree")
    plist = "Support/Info.plist"
    expected = plistlib.loads(git("show", f"{base}:{plist}"))
    expected["CFBundleShortVersionString"] = meta["version"] + ".0"
    require(plistlib.loads(git("show", f"{candidate}:{plist}")) == expected,
            "Unexpected candidate application configuration")

    # Check both modes before restoring anything, including deletions and type changes.
    diff = git("diff", "--raw", "-z", "--no-renames", "--ignore-submodules=none",
               base, candidate, "--").split(b"\0")
    paths = []
    require(len(diff) % 2 == 1 and not diff[-1], "Incomplete candidate diff")
    for header, name in zip(diff[0:-1:2], diff[1::2]):
        path = name.decode()
        modes = header[1:].split()[:2]
        require(all(mode in (b"000000", b"100644") for mode in modes)
                and (path == plist or re.fullmatch(
                    r"(?:Sources|Tests/MiniToolsTests)/(?:[A-Za-z0-9_]+/)*[A-Za-z0-9_+]+\.swift"
                    r"|(?:docs/)?[A-Za-z0-9_-]+\.md", path)), "Protected build input changed")
        paths.append(path)
    if paths:
        git("restore", "--source=" + candidate, "--staged", "--worktree", "--", *paths)
    require(git("write-tree").decode().strip() == meta["tree"], "Staged tree differs from candidate")
    git("diff", "--quiet", "--")


if __name__ == "__main__":
    stage(json.loads(os.environ["RELEASE_JSON"]), os.environ["GITHUB_SHA"], os.environ["CANDIDATE_COMMIT"])
