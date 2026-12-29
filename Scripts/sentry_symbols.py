"""Match packaged arm64 images to their dSYMs and upload only those debug IDs."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import uuid
import zipfile

from Scripts.release_version import build_version, public_version

IMAGES = {"MiniTools": "MacOS/MiniTools", "MiniToolsPowerHelper": "MacOS/MiniToolsPowerHelper",
          "omcli": "Helpers/omcli"}
PROJECT = "assassinor/minitools"
CLI_VERSION = "4.9.0"
CLI_SHA256 = "41dc490a0a3334d8d65c3da723f0810938b860d0ea71b5b50232e48ca9c01248"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def debug_id(path):
    output = subprocess.check_output(["dwarfdump", "--uuid", path], text=True)
    match = re.fullmatch(r"UUID: ([0-9a-fA-F-]{36}) \(arm64\) .+", output.strip())
    require(match, "Expected exactly one arm64 image")
    return str(uuid.UUID(match[1]))


def verify_images(binaries, symbols):
    identities = {}
    for name in IMAGES:
        dwarf = symbols / f"{name}.dSYM/Contents/Resources/DWARF/{name}"
        image = debug_id(binaries / name)
        require(image == debug_id(dwarf), f"{name} dSYM mismatch")
        sections = subprocess.check_output(["otool", "-l", dwarf], text=True)
        require(re.search(r"sectname __debug_info\s", sections), f"{name} lacks DWARF debug info")
        require(image not in identities.values(), "Duplicate image UUID")
        identities[name] = image
        print(f"Verified {name} arm64 {image}")
    return identities


def verify_zip(archive, symbols, version, run_number):
    with zipfile.ZipFile(archive) as package, tempfile.TemporaryDirectory() as directory:
        root = "miniTools.app/Contents/"
        entries = package.namelist()
        require(len(entries) == len(set(entries)), "Ambiguous ZIP")
        info = plistlib.loads(package.read(root + "Info.plist"))
        require(info["CFBundleIdentifier"] == "com.omzcj.minitools" and
                public_version(info["CFBundleShortVersionString"]) == version and
                info["CFBundleVersion"] == build_version(version, run_number), "Unexpected app version or build")
        require(not any(key.lower().startswith("sentry") for key in info), "Bundled Sentry settings")
        require(not any(".dSYM/" in name for name in entries), "Bundled debug symbols")
        for name, path in IMAGES.items():
            (Path(directory) / name).write_bytes(package.read(root + path))
        return verify_images(Path(directory), symbols)


def upload(symbols, identities, token):
    if not token:
        print("Sentry symbol upload disabled")
        return
    with tempfile.TemporaryDirectory() as directory:
        tool = Path(directory) / "sentry"
        url = f"https://github.com/getsentry/toolkit/releases/download/cli@{CLI_VERSION}/sentry-darwin-arm64"
        env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": directory, "CI": "true"}
        subprocess.run(["/usr/bin/curl", "-qfsSL", "--proto", "=https", "--retry", "3",
                        "--max-time", "120", url, "-o", tool], env=env, cwd=directory, check=True)
        require(hashlib.sha256(tool.read_bytes()).hexdigest() == CLI_SHA256, "Unexpected Sentry CLI")
        tool.chmod(0o700)
        args = [tool, "debug-file", "upload", PROJECT]
        for name in IMAGES:
            args += [str((symbols / (name + ".dSYM")).resolve())]
        for image in identities.values():
            args += ["--id", image]
        env["SENTRY_AUTH_TOKEN"] = token
        result = subprocess.run(args + ["--type", "dsym", "--require-all", "--wait"],
                                cwd=directory, env=env, capture_output=True, timeout=420)
        require(result.returncode == 0, f"Sentry debug file upload failed ({result.returncode})")
        print(f"Sentry processed {len(identities)} debug IDs")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--symbols", type=Path, required=True)
    parser.add_argument("--archive", type=Path, required=True)
    args = parser.parse_args()
    token = os.environ.pop("SENTRY_AUTH_TOKEN", None)
    identities = verify_zip(args.archive, args.symbols, os.environ["VERSION"], os.environ["GITHUB_RUN_NUMBER"])
    (args.symbols / "debug-ids.json").write_text(json.dumps(identities, sort_keys=True) + "\n")
    upload(args.symbols, identities, token)


if __name__ == "__main__":
    main()
