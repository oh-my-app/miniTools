"""Exercise the public script against synthetic ZIPs, mocked HTTPS and temporary roots only."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = (ROOT / 'install.sh').read_text()
APP = 'miniTools.app/Contents/'
FRAMEWORK = APP + 'Frameworks/Sparkle.framework/'
VERSION = '261229.2'
NAME = f'miniTools-{VERSION}.zip'

# No environment switch in the distributed installer can bypass verification or
# redirect installation. Replace only its entry point in this test process.
HARNESS = SCRIPT[:SCRIPT.index('\nmain() {')] + r'''
app="$HOME/Applications/miniTools.app"
launcher="$app/Contents/Helpers/omcli"
link="$HOME/.local/bin/omcli"
install_lock="$HOME/Applications/.lock"
work=$(mktemp -d "$HOME/Applications/.work.XXXXXXXX")
committed=0
locked=0
trap cleanup EXIT
curl() {
    local url=${!#} dst='' headers=''
    while (($#)); do
        case "$1" in
            -o) dst=$2 ; shift ;;
            --dump-header) headers=$2 ; shift ;;
            -L|--location) exit 42 ;;
        esac
        shift
    done
    case "$url" in
        "$releases/latest")
            printf 'HTTP/2 %s\r\nlocation: %s/tag/v%s\r\n\r\n' "${STATUS:-302}" "$releases" "${LATEST:-261229.2}" > "$headers" ;;
        "$releases/download/v261229.2/"*)
            printf 'HTTP/2 302\r\nlocation: %sdef-12?file=%s\r\n\r\n' "${REDIRECT:-$assets}" "${url##*/}" > "$headers" ;;
        "$assets"*)
            printf 'HTTP/2 200\r\n\r\n' > "$headers"
            cp "$HOME/${url##*=}" "$dst" ;;
        *) exit 43 ;;
    esac
}
file() { echo 'Mach-O 64-bit executable arm64'; }
codesign() {
    [[ "$*" != *'--sign'* ]]
    if [[ "$*" == *'-R='* ]]; then
        [[ "$*" == *"$team"* && "$*" == *'certificate leaf'* && "$*" == *"$bundle"* ]] || exit 44
    fi
    [[ ${REJECT:-} != signature ]]
}
spctl() { echo "source=${VERDICT:-Notarized Developer ID}" >&2; }
cask_managed() { [[ ${REJECT:-} == cask ]]; }
if [[ $(uname -s) != Darwin ]]; then
    stat() { if [[ "$2" == '%Lp' ]]; then command stat -c '%a' "$3"; else command stat -c '%d:%i' "$3"; fi; }
    plist() { python3 -c 'import sys,plistlib,json;p=open(sys.argv[1],"rb").read();print((json.loads(p) if p.startswith(b"{") else plistlib.loads(p))[sys.argv[2]])' "$@"; }
fi
ln() {
    if [[ ${REJECT:-} == link && $2 == "$launcher" ]]; then return 1; fi
    command ln "$@"
}
mv() {
    if [[ ${REJECT:-} == race && $1 == -n && $2 == "$work/miniTools.app" ]]; then
        mkdir "$app"
        printf 'concurrent' > "$app/keep"
    fi
    command mv "$@"
}
download
unpack "$archive" "$work"
verify_app "$work/miniTools.app" "$version"
install_app
'''


class InstallerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.app = self.home / 'Applications/miniTools.app'
        self.app.parent.mkdir()
        self.link = self.home / '.local/bin/omcli'
        self.payload = self.home / NAME
        self.fixture()

    def fixture(self, extra=None, launcher=True):
        info = dict(CFBundleIdentifier='com.omzcj.minitools', CFBundleShortVersionString=VERSION + '.0',
                    CFBundleVersion='20261229.2.97')
        with zipfile.ZipFile(self.payload, 'w') as z:
            def add(path, mode, data):
                item = zipfile.ZipInfo(path)
                item.external_attr = mode << 16
                z.writestr(item, data)
            add(APP + 'Info.plist', stat.S_IFREG | 0o644, plistlib.dumps(info))
            for path in ['MacOS/MiniTools', 'MacOS/MiniToolsPowerHelper'] + (['Helpers/omcli'] if launcher else []):
                add(APP + path, stat.S_IFREG | 0o755, b'fixture')
            add(FRAMEWORK + 'Versions/B/', stat.S_IFDIR | 0o755, b'')
            add(FRAMEWORK + 'Versions/Current', stat.S_IFLNK | 0o755, b'B')
            if extra:
                add(*extra)
        sha = hashlib.sha256(self.payload.read_bytes()).hexdigest()
        (self.home / (NAME + '.sha256')).write_text(f'{sha}  {NAME}\n')
        (self.home / 'release-manifest.json').write_text(json.dumps(dict(
            asset=NAME, sha256=sha, stable_tag='v' + VERSION, version=VERSION, product='miniTools')))

    def install(self, success=False, **env):
        result = subprocess.run(['/bin/bash', '-c', HARNESS], cwd=self.home, capture_output=True, text=True,
                                env=dict(HOME=str(self.home), PATH='/usr/bin:/bin', **env), timeout=20)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        self.assertFalse(list(self.app.parent.glob('.work.*')))
        self.assertFalse((self.app.parent / '.lock').exists())
        return result.stderr

    def test_repeat_and_sparkle_replacement_keep_stable_link(self):
        self.install(True)
        self.assertEqual(os.readlink(self.link), str(self.app / 'Contents/Helpers/omcli'))
        link_inode = self.link.lstat().st_ino
        self.install(True)
        self.assertEqual(self.link.lstat().st_ino, link_inode)
        self.assertEqual(self.link.read_bytes(), b'fixture')
        self.assertFalse((self.home / '.local/share').exists())

    def test_unknown_command_or_link_and_symlinked_parent_are_preserved(self):
        self.link.parent.mkdir(parents=True)
        self.link.write_text('unrelated')
        self.install()
        self.assertEqual(self.link.read_text(), 'unrelated')
        self.link.unlink()
        self.link.symlink_to('other')
        self.install()
        self.assertEqual(os.readlink(self.link), 'other')
        self.link.unlink()
        self.link.parent.rmdir()
        self.link.parent.symlink_to(self.home)
        self.install()
        self.assertFalse((self.home / 'omcli').is_symlink())
        self.assertFalse(self.app.exists())

    def test_bad_sources_content_and_signature_never_replace_app(self):
        self.install(True)
        saved = self.app.stat().st_ino
        self.install(LATEST='261229.2-beta.1')
        self.install(STATUS='0302')
        self.install(REDIRECT='https://example.invalid/')
        self.install(VERDICT='Developer ID')
        self.install(REJECT='signature')
        self.assertIn('Homebrew manages', self.install(REJECT='cask'))
        self.fixture(launcher=False)
        self.assertIn('does not include', self.install())
        self.payload.write_bytes(b'corrupt')
        self.assertIn('checksum', self.install())
        self.assertEqual(self.app.stat().st_ino, saved)

    def test_traversal_duplicates_and_unsafe_links_are_rejected(self):
        for extra in [(APP + '../escape', stat.S_IFREG, b'x'), ('/tmp/escape', stat.S_IFREG, b'x'),
                      (APP + 'info.plist', stat.S_IFREG, b'x'), (APP + 'evil', stat.S_IFLNK, b'..'),
                      (FRAMEWORK + 'Resources', stat.S_IFLNK, b'../../escape'),
                      (FRAMEWORK + 'Versions/Current/file', stat.S_IFREG, b'x')]:
            with self.subTest(extra=extra):
                self.fixture(extra=extra)
                self.install()
                self.assertFalse(self.app.exists())

    def test_failed_link_rolls_back_and_unsafe_destination_is_ignored(self):
        self.install(REJECT='race')
        self.assertEqual((self.app / 'keep').read_text(), 'concurrent')
        self.assertEqual(list(self.app.iterdir()), [self.app / 'keep'])
        (self.app / 'keep').unlink()
        self.app.rmdir()
        self.install(True)
        self.link.unlink()
        previous = self.app.stat().st_ino
        self.install(REJECT='link')
        self.assertEqual(self.app.stat().st_ino, previous)
        other = self.app.with_name('other.app')
        self.app.rename(other)
        self.app.symlink_to(other)
        self.install()
        self.assertTrue(self.app.is_symlink())
        self.assertEqual(other.stat().st_ino, previous)

    def test_release_runs_installer_verification_on_final_zip(self):
        script = (ROOT / 'Scripts/notarize-release.sh').read_text()
        self.assertGreater(script.index('install.sh" --verify-archive'), script.rindex('ditto -c'))
        self.assertIn('com.omzcj.minitools.omcli', (ROOT / 'Scripts/assemble-app.sh').read_text())
        self.assertNotIn('sudo ', SCRIPT)
        self.assertNotIn('brew install', SCRIPT)
        self.assertNotIn('xcrun', SCRIPT)
        self.assertIn('install.sh', (ROOT / 'Scripts/ci-check.sh').read_text())


if __name__ == '__main__':
    unittest.main()
