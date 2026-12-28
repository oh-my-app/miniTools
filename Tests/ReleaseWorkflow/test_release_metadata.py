"""Exercise release metadata with real local Git objects, never signing or publishing."""
import os
import json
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
