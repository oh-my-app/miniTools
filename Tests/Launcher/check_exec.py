"""Run only the freshly built launcher and a local stand-in for the Go executable."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile


with tempfile.TemporaryDirectory() as directory:
    home = Path(directory)
    cache = home / ".local/share/omcli"
    launcher = home / "omcli"
    launcher.symlink_to(Path(sys.argv[1]).resolve(strict=True))
    current = cache / "current"
    for tag in ("261229.3", "261229.3-beta.55"):
        release = cache / "releases" / tag
        (release / "bin").mkdir(parents=True)
        (release / "VERSION").write_text("261229.3\n")
        (release / ".release-tag").write_text(f"v{tag}\n")
        executable = release / "bin/omcli"
        executable.write_text("""#!/bin/sh
if [ "$1" = signal ]; then kill -TERM $$; fi
printf '%s\\n' "$$" "$@"
printf 'fixture\\n' >&2
exit 37
""")
        executable.chmod(0o700)
        current.unlink(missing_ok=True)
        current.symlink_to(f"releases/{tag}")
        args = ["a b", "--", "", "$HOME", "*", "中文"]
        env = {"HOME": directory, "PATH": "/usr/bin:/bin"}
        with subprocess.Popen([launcher, *args], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                              text=True) as child:
            stdout, stderr = child.communicate(timeout=5)
            if (child.returncode, stdout.splitlines(), stderr) != (37, [str(child.pid), *args], "fixture\n"):
                raise SystemExit("Launcher did not preserve PID, arguments, streams or exit status")
        child = subprocess.run([launcher, "signal"], env=env, capture_output=True, timeout=5)
        if child.returncode != -signal.SIGTERM:
            raise SystemExit("Launcher did not propagate termination")
    print("Verified stable and Beta offline exec, PID, arguments, streams, exit code and signal")
