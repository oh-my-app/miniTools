#!/usr/bin/env bash
# SwiftPM verifies the archive containing both the framework and its release tools.
set -euo pipefail
bin="${1:?Expected SwiftPM scratch directory}/artifacts/sparkle/Sparkle/bin"
for tool in generate_appcast sign_update; do
    if [[ ! -f "$bin/$tool" || ! -x "$bin/$tool" || -L "$bin/$tool" ]]; then
        echo "Missing or invalid Sparkle tool: $bin/$tool" >&2
        exit 1
    fi
    "$bin/$tool" --help >/dev/null
done
printf '%s\n' "$bin"
