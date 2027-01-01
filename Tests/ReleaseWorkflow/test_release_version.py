"""Version and appcast fixtures use no signing credentials or installed application."""
from pathlib import Path
import tempfile
import unittest
import xml.etree.ElementTree as ET

from Scripts import release_version as versions


class CompactReleaseTests(unittest.TestCase):
    def test_only_real_dates_positive_serials_and_padded_apple_versions(self):
        self.assertEqual(versions.public_version('280229.101.0'), '280229.101')
        self.assertEqual(versions.build_version('261229.1', '93'), '20261229.1.93')
        for invalid in ['260229.1.0', '261229.01.0', '261229.0.0', '261229.1.1', '261229.1', '2026.12.28.2']:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                versions.public_version(invalid)
        for number in ['0', '01', '', '1.2']:
            with self.assertRaises(ValueError):
                versions.build_version('261229.1', number)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.zip = self.root / 'miniTools-261229.1.zip'
        self.zip.write_bytes(b'abc')
        self.feed = self.root / 'appcast.xml'
        self.xml = f'''<rss xmlns:sparkle="{versions.SPARKLE}"><channel><title>miniTools</title><item>
<title>261229.1.0</title><sparkle:version>20261229.1.93</sparkle:version>
<sparkle:shortVersionString>261229.1.0</sparkle:shortVersionString>
<sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
<sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
<enclosure url="{versions.REPO}/v261229.1/{self.zip.name}" length="3" sparkle:edSignature="signature"/>
</item></channel></rss><!-- sparkle-signatures: obsolete -->'''

    def test_both_feeds_are_ready_to_sign_with_one_archive_signature(self):
        self.feed.write_text(self.xml)
        self.assertEqual(versions.prepare_feeds(self.root, '261229.1', '93', '555'), 'signature')
        ns = '{' + versions.SPARKLE + '}'
        for path, tag in [(self.feed, 'v261229.1'), (self.root / 'appcast-beta.xml', 'v261229.1-beta.555')]:
            self.assertNotIn('obsolete', path.read_text())
            item = ET.parse(path).find('channel/item')
            self.assertEqual(item.findtext('title'), '261229.1')
            self.assertEqual(item.findtext(ns + 'shortVersionString'), '261229.1')
            self.assertEqual(item.findtext(ns + 'version'), '20261229.1.93')
            self.assertEqual(item.findtext(ns + 'minimumSystemVersion'), '26.0')
            self.assertEqual(item.findtext(ns + 'hardwareRequirements'), 'arm64')
            self.assertEqual(item.find('enclosure').get('url'), f'{versions.REPO}/{tag}/{self.zip.name}')
            self.assertEqual(item.find('enclosure').get(ns + 'edSignature'), 'signature')
        self.assertEqual(self.zip.read_bytes(), b'abc')

    def test_foreign_or_inconsistent_feed_fails_before_signing(self):
        for old, new in [('20261229.1.93', '20261228.2.92'), ('261229.1.0', '261229.2.0'),
                         ('v261229.1/', 'v261229.2/'), ('length="3"', 'length="4"'), ('"signature"', '""')]:
            self.feed.write_text(self.xml.replace(old, new))
            with self.subTest(field=old), self.assertRaises(ValueError):
                versions.prepare_feeds(self.root, '261229.1', '93', '555')

    def test_both_feeds_preserve_the_sparkle_bundle_identifier(self):
        identifier = '<sparkle:bundleIdentifier>com.omzcj.minitools</sparkle:bundleIdentifier>'
        self.feed.write_text(self.xml.replace('<item>', identifier + '<item>'))
        versions.prepare_feeds(self.root, '261229.1', '93', '555')
        for feed in (self.feed, self.root / 'appcast-beta.xml'):
            self.assertEqual(ET.parse(feed).findtext(f'channel/{{{versions.SPARKLE}}}bundleIdentifier'),
                             'com.omzcj.minitools')
