#!/usr/bin/env bash
# With no arguments, validate the complete checkout (including release candidates).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

portable_checks() {
    git diff --check
    if git rev-parse --verify --quiet 'HEAD^' >/dev/null; then
        git diff --check HEAD^ HEAD
    fi
    python3 - <<'PY'
from pathlib import Path
import plistlib

for path in Path("Support").glob("*.plist"):
    info = plistlib.loads(path.read_bytes())
    if any(key.lower().startswith("sentry") for key in info):
        raise SystemExit(f"Sentry runtime configuration must not be present in {path}")
PY
    python3 Scripts/release_version.py source
    for script in install.sh Scripts/*.sh; do
        bash -n "$script"
    done
    for script in Gemfile fastlane/{Fastfile,Appfile,Matchfile} fastlane/*.rb; do
        ruby -c "$script"
    done
    python3 -m unittest discover -s Tests/ReleaseWorkflow
}

platform_checks() {
    swift --version
    xcodebuild -version
    plutil -lint Support/*.plist
}

case "${1:-full}" in
    portable) portable_checks ;;
    platform) platform_checks ;;
    full) portable_checks; platform_checks; swift test ;;
    probe)
        python3 Tests/ReleaseWorkflow/test_install.py
        # Reuse the three test executables for unsigned UUID checks.
        args=(-c release --triple arm64-apple-macosx26.0 -Xswiftc -g)
        swift test "${args[@]}"
        bash Scripts/check-sparkle-tools.sh .build
        python3 -m Scripts.sentry_probe "${args[@]}"
        ;;
    *) echo "Unknown validation mode" >&2; exit 2 ;;
esac
