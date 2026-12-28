"""Translate the reserved public version to Apple and Sparkle metadata."""
from datetime import datetime
import os
from pathlib import Path
import plistlib
import re
import sys
import xml.etree.ElementTree as ET


SPARKLE = 'http://www.andymatuschak.org/xml-namespaces/sparkle'
REPO = 'https://github.com/oh-my-brew/miniTools/releases/download'


def validate(version):
    if not re.fullmatch(r'[0-9]{6}\.[1-9][0-9]*', version):
        raise ValueError('Expected yyMMdd.x with a positive unpadded serial')
    datetime.strptime('20' + version[:6], '%Y%m%d')
    return version


def public_version(short_version):
    if not short_version.endswith('.0'):
        raise ValueError('Expected Apple version yyMMdd.x.0')
    return validate(short_version[:-2])


def source_version():
    path = Path(__file__).resolve().parents[1] / 'Support/Info.plist'
    return public_version(plistlib.loads(path.read_bytes())['CFBundleShortVersionString'])


def build_version(version, run_number):
    if not re.fullmatch('[1-9][0-9]*', run_number):
        raise ValueError('Expected a positive run number')
    return f'20{validate(version)}.{run_number}'


def prepare_feeds(directory, version, run_number, run_id):
    """Keep Sparkle's enclosure signature and platform requirements. Sign both XML files afterwards."""
    build = build_version(version, run_number)
    if not re.fullmatch('[1-9][0-9]*', run_id):
        raise ValueError('Invalid Beta run ID')
    archive = directory / f'miniTools-{version}.zip'
    ET.register_namespace('sparkle', SPARKLE)
    ns = '{' + SPARKLE + '}'
    # Parsing deliberately discards the generator's obsolete document signature comment.
    feed = ET.parse(directory / 'appcast.xml')
    item, = feed.findall('channel/item')
    enclosure, = item.findall('enclosure')
    title, = item.findall('title')
    display, = item.findall(ns + 'shortVersionString')
    internal, = item.findall(ns + 'version')
    if (internal.text != build or display.text != version + '.0'
            or enclosure.get('url') != f'{REPO}/v{version}/{archive.name}'
            or enclosure.get('length') != str(archive.stat().st_size)
            or not enclosure.get(ns + 'edSignature')):
        raise ValueError('Generated feed does not match the signed archive')
    title.text = display.text = version
    feed.write(directory / 'appcast.xml', encoding='utf-8', xml_declaration=True)
    enclosure.set('url', f'{REPO}/v{version}-beta.{run_id}/{archive.name}')
    feed.write(directory / 'appcast-beta.xml', encoding='utf-8', xml_declaration=True)
    return enclosure.get(ns + 'edSignature')


if __name__ == '__main__':
    if sys.argv[1:] == ['feeds']:
        print(prepare_feeds(Path('dist'), os.environ['VERSION'], os.environ['GITHUB_RUN_NUMBER'],
                            os.environ['GITHUB_RUN_ID']))
    elif sys.argv[1:] == ['source']:
        print(source_version())
    else:
        _, version, build = sys.argv
        if source_version() != version or build != build_version(version, os.environ['GITHUB_RUN_NUMBER']):
            raise SystemExit('Release does not match the candidate plist and workflow run')
