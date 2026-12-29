"""Exercise release metadata with real local Git objects, never signing or publishing."""
import os
import json
import plistlib
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / 'fastlane/release_metadata.rb'
FASTFILE = ROOT / 'fastlane/Fastfile'


class ReleaseMetadataTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='minitools metadata ')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / 'source'
        self.repo.mkdir()
        self.env = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM='1')
        self.git(self.repo, 'init', '-q')
        self.commit('source')
        self.parent = self.git(self.repo, 'rev-parse', 'HEAD').stdout.strip()
        self.commit('candidate')
        self.candidate = self.git(self.repo, 'rev-parse', 'HEAD').stdout.strip()

    def git(self, repo, *args, check=True):
        return subprocess.run(['git', '-c', 'user.name=Metadata Tests',
                               '-c', 'user.email=tests@example.invalid',
                               '-c', 'core.hooksPath=/dev/null', '-C', str(repo), *args],
                              env=self.env, text=True, capture_output=True, check=check)

    def commit(self, message):
        self.git(self.repo, 'commit', '-q', '--no-gpg-sign', '--allow-empty', '-m', message)

    def shallow_clone(self):
        clone = self.root / 'shallow clone'
        self.git(self.root, 'clone', '-q', '--depth=1', self.repo.as_uri(), str(clone))
        self.assertEqual(self.git(clone, 'rev-parse', '--is-shallow-repository').stdout.strip(), 'true')
        self.assertNotEqual(self.git(clone, 'rev-parse', '--verify', 'HEAD^', check=False).returncode, 0)
        self.assertNotEqual(self.git(clone, 'cat-file', '-e', self.parent, check=False).returncode, 0)
        return clone

    def metadata(self, repo, sha):
        return subprocess.run(['ruby', '-r', str(HELPER), '-e',
                               'print MiniToolsReleaseMetadata.source_commit(root: ARGV[0], candidate_commit: ARGV[1])',
                               str(repo), sha], env=self.env, text=True, capture_output=True)

    def test_full_checkout_reports_exact_parent(self):
        result = self.metadata(self.repo, self.candidate)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, self.parent)

    def test_depth_one_checkout_works_without_parent_object(self):
        result = self.metadata(self.shallow_clone(), self.candidate)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, self.parent)

    def test_mismatched_checkout_is_rejected(self):
        result = self.metadata(self.repo, self.parent)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Checkout does not match', result.stderr)

    def stage_inputs(self, change=None, wrong_tree=False):
        info = self.repo / 'Support/Info.plist'
        info.parent.mkdir()
        values = dict(CFBundleIdentifier='test', CFBundleShortVersionString='261228.1.0')
        info.write_bytes(plistlib.dumps(values))
        sources = self.repo / 'Sources'
        sources.mkdir()
        (sources / 'Old.swift').write_text('old')
        self.git(self.repo, 'add', '.')
        self.commit('trusted base')
        base = self.git(self.repo, 'rev-parse', 'HEAD').stdout.strip()
        values['CFBundleShortVersionString'] = '261229.2.0'
        info.write_bytes(plistlib.dumps(values))
        (sources / 'Old.swift').unlink()
        (sources / 'New.swift').write_text('new')
        if change:
            change(self.repo)
        self.git(self.repo, 'add', '.')
        self.commit('reserved candidate')
        candidate = self.git(self.repo, 'rev-parse', 'HEAD').stdout.strip()
        tree = self.git(self.repo, 'rev-parse', 'HEAD^{tree}').stdout.strip()
        self.git(self.repo, 'switch', '--detach', base)
        self.release = dict(base=base, candidate=candidate, source=self.parent, version='261229.2',
                            tree='0' * 40 if wrong_tree else tree)
        return subprocess.run(['python3', '-I', str(ROOT / 'Scripts/stage_release_inputs.py')],
                              cwd=self.repo, capture_output=True, text=True,
                              env=dict(self.env, GITHUB_SHA=base, CANDIDATE_COMMIT=candidate,
                                       RELEASE_JSON=json.dumps(self.release)))

    def test_signing_tree_uses_trusted_head_and_exact_candidate_inputs(self):
        staged = self.stage_inputs()
        self.assertEqual(staged.returncode, 0, staged.stderr)
        self.assertEqual(self.git(self.repo, 'rev-parse', 'HEAD').stdout.strip(), self.release['base'])
        self.assertEqual(self.git(self.repo, 'write-tree').stdout.strip(), self.release['tree'])
        self.assertFalse((self.repo / 'Sources/Old.swift').exists())
        source = self.repo / 'Sources/New.swift'
        self.assertEqual(source.read_text(), 'new')
        code = 'print MiniToolsReleaseMetadata.source_commit(root: ARGV[0], candidate_commit: ARGV[1], metadata: ARGV[2])'
        args = ['ruby', '-r', str(HELPER), '-e', code, str(self.repo),
                self.release['candidate'], json.dumps(self.release)]
        result = subprocess.run(args, env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, self.parent)
        source.write_text('changed after staging')
        self.assertNotEqual(subprocess.run(args, env=self.env, capture_output=True).returncode, 0)

    def test_build_script_change_never_reaches_signing_workspace(self):
        staged = self.stage_inputs(lambda root: (root / 'Package.swift').write_text('untrusted'))
        self.assertIn('Protected build input', staged.stderr)
        self.assertFalse((self.repo / 'Package.swift').exists())
        self.assertEqual(self.git(self.repo, 'status', '--porcelain').stdout, '')

    def test_link_with_swift_extension_cannot_be_staged(self):
        staged = self.stage_inputs(lambda root: (root / 'Sources/Link.swift').symlink_to('../Package.swift'))
        self.assertIn('Protected build input', staged.stderr)
        self.assertFalse((self.repo / 'Sources/Link.swift').is_symlink())

    def test_candidate_cannot_change_info_beyond_reserved_version(self):
        staged = self.stage_inputs(lambda root: (root / 'Support/Info.plist').write_bytes(plistlib.dumps(
            dict(CFBundleShortVersionString='261229.2.0', CFBundleIdentifier='other'))))
        self.assertIn('Unexpected candidate application configuration', staged.stderr)

    def test_candidate_tree_mismatch_fails_before_staging(self):
        staged = self.stage_inputs(wrong_tree=True)
        self.assertIn('Unexpected checkout or candidate tree', staged.stderr)
        self.assertEqual(self.git(self.repo, 'status', '--porcelain').stdout, '')

    def test_signing_consumes_precompiled_images_without_invoking_swift(self):
        scripts = self.repo / 'Scripts'
        scripts.mkdir()
        support = self.repo / 'Support'
        support.mkdir()
        (support / 'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleShortVersionString='261229.2.0')))
        for name in ('release_version.py', 'build-release-app.sh'):
            shutil.copyfile(ROOT / 'Scripts' / name, scripts / name)
        tools = self.root / 'tools'
        tools.mkdir()
        for path, command in [
            (tools / 'swift', '''test -z "${CODE_SIGN_IDENTITY:-}" || exit 5
echo "$*" >> swift-calls
if [[ "$*" == *--show-bin-path ]]; then echo "$PWD/.build/release-arm64/bin"; fi'''),
            (tools / 'lipo', 'echo arm64'),
            (tools / 'dsymutil', 'exit 0'),
            (scripts / 'assemble-app.sh', '''test "$1" = "$PWD/.build/release-arm64/bin/MiniTools"
test "$MINITOOLS_POWER_HELPER_PATH" = "$PWD/.build/release-arm64/bin/MiniToolsPowerHelper"
test "$MINITOOLS_OMCLI_PATH" = "$PWD/.build/release-arm64/bin/omcli"
test "$APP_BUILD" = "20261229.2.97"'''),
        ]:
            path.write_text('#!/usr/bin/env bash\nset -eu\n' + command + '\n')
            path.chmod(0o755)
        env_file = self.root / 'env'
        env = dict(self.env, GITHUB_RUN_NUMBER='97', GITHUB_ENV=str(env_file),
                   PATH=str(tools) + os.pathsep + self.env['PATH'])
        for key in ('MINITOOLS_USE_COMPILED_IMAGES', 'MINITOOLS_COMPILED_BIN_DIR', 'CODE_SIGN_IDENTITY'):
            env.pop(key, None)
        args = ['bash', str(scripts / 'build-release-app.sh'), '261229.2']
        subprocess.run(args + ['--compile-only'], env=env, check=True, capture_output=True)
        env.update(CODE_SIGN_IDENTITY='fixture', MINITOOLS_USE_COMPILED_IMAGES='1', APP_BUILD='20261229.2.97')
        self.assertNotEqual(subprocess.run(args, env=env, capture_output=True).returncode, 0)
        key, value = env_file.read_text().strip().split('=', 1)
        self.assertEqual(key, 'MINITOOLS_COMPILED_BIN_DIR')
        env[key] = value
        subprocess.run(args, env=env, check=True, capture_output=True)
        self.assertEqual(len((self.repo / 'swift-calls').read_text().splitlines()), 2)

    def test_non_exact_candidate_is_rejected(self):
        result = self.metadata(self.repo, 'HEAD')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('exact SHA', result.stderr)

    def test_root_commit_is_rejected(self):
        self.git(self.repo, 'checkout', '-q', '--detach', self.parent)
        result = self.metadata(self.repo, self.parent)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('exactly one parent', result.stderr)

    def test_merge_commit_is_rejected(self):
        tree = self.git(self.repo, 'rev-parse', 'HEAD^{tree}').stdout.strip()
        merge = self.git(self.repo, 'commit-tree', tree, '-p', self.candidate,
                         '-p', self.parent, '-m', 'merge').stdout.strip()
        self.git(self.repo, 'checkout', '-q', '--detach', merge)
        result = self.metadata(self.repo, merge)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('exactly one parent', result.stderr)

    def test_fastfile_notes_generation_with_shallow_checkout(self):
        clone = self.shallow_clone()
        # Stub only Fastlane orchestration: no imports, credentials, builds or releases.
        code = '''
def import_from_git(**options); end
def default_platform(*args); end
def platform(*args); end
def shared_macos_developer_id(**options); puts options[:package_command], options[:notarize_command]; end
load ARGV[0]
define_singleton_method(:mini_tools_release_context) do |channel:|
  [ARGV[1], "261229.1", "v261229.1-beta.5"]
end
ENV["GITHUB_SHA"] = ARGV[2]
ENV["GITHUB_RUN_NUMBER"] = "93"
ENV.delete("CANDIDATE_COMMIT")
ENV.delete("RELEASE_JSON")
ENV["RUNNER_TEMP"] = ARGV[1]
mini_tools_package(channel: :beta, publish: false)
print File.read(File.join(ARGV[1], "miniTools-beta-release-notes.md"))
'''
        result = subprocess.run(['ruby', '-e', code, str(FASTFILE), str(clone), self.candidate],
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f'Source commit: {self.parent}', result.stdout)
        self.assertIn(f'Candidate commit: {self.candidate}', result.stdout)
        self.assertIn('Candidate tag: v261229.1-beta.5', result.stdout)
        self.assertIn('APP_BUILD=20261229.1.93 Scripts/package-release.sh 261229.1', result.stdout)
        self.assertIn('APP_BUILD=20261229.1.93 Scripts/notarize-release.sh 261229.1', result.stdout)

    def test_compact_anchor_is_not_the_original_source(self):
        source = 'a' * 40
        for sha in [self.candidate, self.parent]:
            metadata = json.dumps(dict(candidate=sha, source=source))
            code = 'print MiniToolsReleaseMetadata.source_commit(root: ARGV[0], candidate_commit: ARGV[1], metadata: ARGV[2])'
            result = subprocess.run(['ruby', '-r', str(HELPER), '-e', code, str(self.repo), self.candidate, metadata],
                                    env=self.env, text=True, capture_output=True)
            self.assertEqual(result.returncode == 0, sha == self.candidate)
            if sha == self.candidate:
                self.assertEqual(result.stdout, source)

    def test_fastfile_uses_run_id_for_beta_and_rejects_different_reservations(self):
        code = '''
def import_from_git(**options); end
def default_platform(*args); end
def platform(*args); end
def sh(*args, **options); "261229.1"; end
module UI
  def self.user_error!(message); raise message; end
end
load ARGV[0]
puts mini_tools_release_context(channel: :stable).last
puts mini_tools_release_context(channel: :beta).last
'''
        for version in ['261229.1', '261229.2']:
            result = subprocess.run(['ruby', '-e', code, str(FASTFILE)], capture_output=True, text=True,
                                    env=dict(self.env, VERSION=version, GITHUB_RUN_ID='555', GITHUB_RUN_NUMBER='93'))
            self.assertEqual(result.returncode == 0, version == '261229.1', result.stderr)
            if version == '261229.1':
                self.assertEqual(result.stdout.splitlines(), ['v261229.1', 'v261229.1-beta.555'])


if __name__ == '__main__':
    unittest.main()
