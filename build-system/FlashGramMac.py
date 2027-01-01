#!/usr/bin/env python3
"""Pack FlashGram for a Mac with Apple silicon from the iPhone build.

    python3 build-system/FlashGramMac.py bazel-bin/Telegram/Telegram.ipa build-output/mac/FlashGram.app [--dmg]

An iPhone binary and a Mac Catalyst binary have the same processor and the same calling convention, and macOS keeps the iOS
frameworks for Catalyst in /System/iOSSupport. So the program of the iPhone is marked as a Catalyst one, gets an Info.plist and
an icon of a Mac app and a local signature. Everything else is the very same code: a feature that a Mac does not have is left
out in the app itself (`GGCore.isMac`).

The signature is ad hoc by default: the app runs on the Mac it was packed on. macOS asks for the camera, the microphone and
folders again after an update, since such a signature has no stable identity, and may ask whether to open the changed app. `--identity "Apple Development: …"` signs with a
certificate from the keychain instead.
"""

import argparse
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / 'Telegram/Telegram-iOS/FlashGramAppIcon.xcassets/AppIconLLC.appiconset/FlashGram.png'
MINIMUM_IOS = '15.0'
MINIMUM_MACOS = '12.0'
PLATFORM_IOS = 2
LC_BUILD_VERSION = 0x32
# Extensions, the watch app and what the App Store adds have no place in a local Mac app.
DROPPED = ('PlugIns', 'Extensions', 'Watch', '_CodeSignature', 'SC_Info', 'embedded.mobileprovision')
# The Signing Manager installs apps on the iPhone it runs on.
DROPPED_FRAMEWORKS = ('GGDeviceInstaller.framework',)
# Keys that describe an iPhone app or the build of one.
DROPPED_KEYS = ('UIRequiredDeviceCapabilities', 'MinimumOSVersion', 'LSRequiresIPhoneOS', 'NSSupportsLiveActivities',
                'UIDeviceFamily~ipad', 'DTPlatformName', 'DTPlatformVersion', 'DTPlatformBuild', 'DTSDKName', 'DTSDKBuild',
                'UISupportsDocumentBrowser', 'NSBonjourServices', 'NSLocalNetworkUsageDescription')

# The sandbox is what makes this safe. On an iPhone an app has a home folder of its own, and FlashGram treats Documents and the
# temporary folder in it as its own: it writes there, and clearing the cache deletes what it finds. Without the sandbox these
# would be the user's real folders.
ENTITLEMENTS = (
    'com.apple.security.app-sandbox',
    'com.apple.security.network.client',
    'com.apple.security.network.server',
    'com.apple.security.files.user-selected.read-write',
    'com.apple.security.files.downloads.read-write',
    'com.apple.security.device.audio-input',
    'com.apple.security.device.microphone',
    'com.apple.security.device.camera',
    'com.apple.security.personal-information.location',
    'com.apple.security.personal-information.addressbook',
    # Formula 1 adds the sessions the user picks.
    'com.apple.security.personal-information.calendars',
    'com.apple.security.personal-information.photos-library',
    'com.apple.security.print',
)


class PackError(Exception):
    pass


def run(*command):
    result = subprocess.run([str(part) for part in command], capture_output=True, text=True)
    if result.returncode != 0:
        raise PackError('{} failed: {}'.format(command[0], (result.stderr or result.stdout).strip()))
    return result.stdout


def build_version(path):
    """(platform, sdk) of a 64-bit Mach-O file, or None for any other file."""
    with open(path, 'rb') as source:
        header = source.read(32)
        if len(header) < 32 or header[:4] != b'\xcf\xfa\xed\xfe':
            return None
        count, size = struct.unpack('<2I', header[16:24])
        commands = source.read(size)
    offset = 0
    for _ in range(count):
        command, length = struct.unpack_from('<2I', commands, offset)
        if command == LC_BUILD_VERSION:
            platform, _, sdk = struct.unpack_from('<3I', commands, offset + 8)
            return platform, '{}.{}'.format(sdk >> 16, (sdk >> 8) & 0xff)
        offset += length
    raise PackError('{} does not say what platform it was built for.'.format(path))


def retag(path):
    """Mark one Mach-O file as Mac Catalyst. Returns whether it is one."""
    version = build_version(path)
    if version is None:
        return False
    platform, sdk = version
    if platform == PLATFORM_IOS:
        output = path.with_name(path.name + '.maccatalyst')
        run('xcrun', 'vtool', '-set-build-version', 'maccatalyst', MINIMUM_IOS, sdk, '-replace', '-output', output, path)
        output.chmod(0o755)
        output.replace(path)
    return True


def mac_info(info):
    info = {key: value for key, value in info.items() if key not in DROPPED_KEYS}
    info.update({
        'CFBundleDisplayName': 'FlashGram',
        'CFBundleName': 'FlashGram',
        'CFBundleIconFile': 'FlashGram.icns',
        'CFBundleSupportedPlatforms': ['MacOSX'],
        'LSMinimumSystemVersion': MINIMUM_MACOS,
        'LSApplicationCategoryType': 'public.app-category.social-networking',
        # The iPad layout: a list of chats beside the chat in a wide window, and the iPhone's in a narrow one.
        'UIDeviceFamily': [2],
        'UIRequiresFullScreen': False,
        'NSHighResolutionCapable': True,
        'FlashGramMac': True,
    })
    # Telegram's own Mac app may be installed too, and it owns these.
    info['CFBundleURLTypes'] = [
        entry for entry in info.get('CFBundleURLTypes', []) if 'flashgram' in entry.get('CFBundleURLSchemes', [])]
    return info


def make_icon(destination):
    """A Mac icon has a margin around it, which the Dock does not add."""
    with tempfile.TemporaryDirectory() as work:
        iconset = Path(work) / 'FlashGram.iconset'
        iconset.mkdir()
        draw = Path(work) / 'draw'
        run('xcrun', 'swiftc', '-O', ROOT / 'build-system/FlashGramMacIcon.swift', '-o', draw)
        for points in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                name = 'icon_{0}x{0}{1}.png'.format(points, '@2x' if scale == 2 else '')
                run(draw, ICON, iconset / name, points * scale)
        run('iconutil', '-c', 'icns', '-o', destination, iconset)


def sign(path, identity, entitlements=None):
    command = ['codesign', '--force', '--sign', identity, '--timestamp=none']
    if entitlements is not None:
        command += ['--entitlements', entitlements]
    run(*command, path)


def pack(ipa, destination, identity='-', *, with_icon=True):
    if destination.suffix != '.app':
        raise PackError('The result must be named *.app.')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.flashgram-mac-', dir=destination.parent) as work:
        work = Path(work)
        with zipfile.ZipFile(ipa) as archive:
            if 'Payload/Telegram.app/Info.plist' not in archive.namelist():
                raise PackError('{} is not an iPhone build of FlashGram.'.format(ipa))
        run('/usr/bin/ditto', '-x', '-k', ipa, work)
        app = work / 'Payload/Telegram.app'
        for name in DROPPED:
            path = app / name
            if path.is_dir():
                shutil.rmtree(path)
            elif path.exists():
                path.unlink()
        for name in DROPPED_FRAMEWORKS:
            shutil.rmtree(app / 'Frameworks' / name, ignore_errors=True)

        plist = app / 'Info.plist'
        info = mac_info(plistlib.loads(plist.read_bytes()))
        plist.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        if with_icon:
            make_icon(app / 'FlashGram.icns')

        binaries = [path for path in app.rglob('*') if path.is_file() and not path.is_symlink() and retag(path)]
        executable = app / info['CFBundleExecutable']
        if executable not in binaries:
            raise PackError('The app has no executable.')
        for framework in (app / 'Frameworks').glob('*.framework'):
            path = framework / 'Info.plist'
            values = plistlib.loads(path.read_bytes())
            values = {key: value for key, value in values.items() if key not in DROPPED_KEYS}
            values['CFBundleSupportedPlatforms'] = ['MacOSX']
            path.write_bytes(plistlib.dumps(values, fmt=plistlib.FMT_BINARY))

        # From the inside out: the signature of a bundle covers the signatures in it.
        frameworks = {path for path in app.rglob('*.framework') if path.is_dir()}
        for path in sorted(binaries, key=lambda path: -len(path.parts)):
            if path != executable and path.parent not in frameworks:
                sign(path, identity)
        for path in sorted(frameworks, key=lambda path: -len(path.parts)):
            sign(path, identity)
        entitlements = work / 'FlashGram.entitlements'
        entitlements.write_bytes(plistlib.dumps({key: True for key in ENTITLEMENTS}))
        sign(app, identity, entitlements)
        run('codesign', '--verify', '--deep', '--strict', app)

        previous = work / 'previous.app'
        if destination.exists():
            destination.rename(previous)
        try:
            app.rename(destination)
        except OSError:
            if previous.exists():
                previous.rename(destination)
            raise


def make_dmg(app, destination):
    with tempfile.TemporaryDirectory(prefix='.flashgram-dmg-', dir=destination.parent) as work:
        folder = Path(work) / 'FlashGram'
        folder.mkdir()
        run('/usr/bin/ditto', app, folder / app.name)
        (folder / 'Applications').symlink_to('/Applications')
        run('hdiutil', 'create', '-quiet', '-ov', '-volname', 'FlashGram', '-srcfolder', folder, '-format', 'ULFO', destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('ipa', type=Path)
    parser.add_argument('app', type=Path)
    parser.add_argument('--identity', default='-', help='A code signing identity of the keychain. Ad hoc by default.')
    parser.add_argument('--dmg', action='store_true', help='Also make a disk image next to the app.')
    arguments = parser.parse_args()
    try:
        pack(arguments.ipa.absolute(), arguments.app.absolute(), arguments.identity)
        print('Packed {}'.format(arguments.app))
        if arguments.dmg:
            image = arguments.app.absolute().with_suffix('.dmg')
            make_dmg(arguments.app.absolute(), image)
            print('Packed {}'.format(image))
    except (PackError, OSError, zipfile.BadZipFile, KeyError) as error:
        sys.exit('FlashGramMac: {}'.format(error))


if __name__ == '__main__':
    main()
