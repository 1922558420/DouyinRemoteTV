"""Validate platform and entry point inside a packaged tvOS application."""
import plistlib
import sys
from zipfile import ZipFile

prefix = 'Payload/DouyinRemoteTV.app/'
with ZipFile(sys.argv[1]) as package:
    assert package.testzip() is None
    metadata = plistlib.loads(package.read(prefix + 'Info.plist'))
    assert metadata['CFBundleSupportedPlatforms'] == ['AppleTVOS']
    assert metadata['UIDeviceFamily'] == [3]
    assert metadata['MinimumOSVersion'] == '16.0'
    entry = package.getinfo(prefix + metadata['CFBundleExecutable'])
    assert entry.file_size > 0 and (entry.external_attr >> 16) & 0o111
    assert b'/Users/' not in package.read(entry), 'Remove local paths before distributing the IPA'
    assert package.getinfo(prefix + 'Assets.car').file_size > 0
    assert not any(s.endswith('.mobileprovision') or '_CodeSignature/' in s for s in package.namelist())
    print(metadata['CFBundleDisplayName'], metadata['CFBundleShortVersionString'], 'tvOS', metadata['MinimumOSVersion'])
