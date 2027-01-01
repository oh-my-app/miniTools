"""Exercise release gates with synthetic archives and no signing or network access."""
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from Scripts import sentry_probe, sentry_symbols


class SentryReleaseTests(unittest.TestCase):
    def test_deploys_follow_publication_in_the_same_locked_jobs(self):
        workflow = (Path(__file__).resolve().parents[2] / ".github/workflows/beta.yml").read_text()
        self.assertNotIn("getsentry/action-release", workflow)
        self.assertNotIn("SENTRY_DSN", workflow)
        self.assertEqual(workflow.count("ref: a8ff019d899f331c130fa1fde4ecb16e7e62f575"), 4)
        package, following = workflow.split("\n  beta:\n")
        beta, promote = following.split("\n  promote:\n")
        self.assertIn("Scripts.sentry_symbols --archive", package)
        self.assertNotIn("sentry_release.py", package)
        self.assertIn("needs: [prepare, test, report, security, security-status, beta]", promote)
        for job, action, stage in [(beta, "beta", "staging"), (promote, "promote", "production")]:
            self.assertIn("group: product-publication", job)
            self.assertIn("RELEASE_JSON: ${{ needs.prepare.outputs.metadata }}", job)
            self.assertIn("SENTRY_RELEASE: com.omzcj.minitools@${{ needs.prepare.outputs.version }}", job)
            self.assertLess(job.index(f"fast_release.py {action}"), job.index(f"sentry_release.py {stage}"))
            self.assertNotIn("swift build", job)
            self.assertNotIn("if: always()", job)
        self.assertIn('commits/$CANDIDATE/status', package)
        self.assertIn('pulls/$pr', package)

    def test_matching_archive_and_distinct_arm64_symbols_required(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            archive = root / "probe.zip"
            info = dict(CFBundleIdentifier="com.omzcj.minitools", CFBundleShortVersionString="261229.1.0",
                        CFBundleVersion="20261229.1.93")
            with zipfile.ZipFile(archive, "w") as package:
                package.writestr("miniTools.app/Contents/Info.plist", plistlib.dumps(info))
                for path in ("MacOS/MiniTools", "MacOS/MiniToolsPowerHelper", "Helpers/omcli"):
                    package.writestr(f"miniTools.app/Contents/{path}", path)
            with self.assertRaisesRegex(ValueError, "version"):
                sentry_symbols.verify_zip(archive, root, "261229.2", "93")
            with self.assertRaisesRegex(ValueError, "build"):
                sentry_symbols.verify_zip(archive, root, "261229.1", "94")
            with patch.object(sentry_symbols.subprocess, "check_output", return_value="sectname __debug_info\n"):
                with patch.object(sentry_symbols, "debug_id", side_effect=["a", "a", "b", "b", "c", "c"]):
                    ids = sentry_symbols.verify_zip(archive, root, "261229.1", "93")
                    self.assertEqual(ids, {"MiniTools": "a", "MiniToolsPowerHelper": "b", "omcli": "c"})
                with patch.object(sentry_symbols, "debug_id", side_effect=["a", "a", "b", "b", "c", "a"]):
                    with self.assertRaisesRegex(ValueError, "omcli dSYM mismatch"):
                        sentry_symbols.verify_zip(archive, root, "261229.1", "93")
                with patch.object(sentry_symbols, "debug_id", side_effect=["a", "a", "b", "a"]):
                    with self.assertRaisesRegex(ValueError, "PowerHelper dSYM mismatch"):
                        sentry_symbols.verify_zip(archive, root, "261229.1", "93")
                with patch.object(sentry_symbols, "debug_id", return_value="a"):
                    with self.assertRaisesRegex(ValueError, "Duplicate"):
                        sentry_symbols.verify_zip(archive, root, "261229.1", "93")

    def test_missing_credentials_never_download_or_upload(self):
        with patch.object(sentry_symbols.subprocess, "run") as run:
            sentry_symbols.upload(None, {}, None)
            run.assert_not_called()

    def test_unusable_or_universal_symbols_are_rejected(self):
        for output in ("", "UUID: 12345678-abcd-abcd-abcd-123456789012 (x86_64) MiniTools",
                       "UUID: 12345678-abcd-abcd-abcd-123456789012 (arm64) MiniTools\n" * 2):
            with patch.object(sentry_symbols.subprocess, "check_output", return_value=output):
                with self.assertRaises(ValueError):
                    sentry_symbols.debug_id("unused")

    def test_probe_refuses_production_and_private_payloads(self):
        with self.assertRaisesRegex(ValueError, "metadata"):
            sentry_probe.receipt([("event", {"environment": "production"})], "probe")
        with self.assertRaisesRegex(ValueError, "canary"):
            sentry_probe.receipt([("transaction", {"extra": ["PRIVATE_CANARY"]})], "probe")
