"""Build the FlashGram device package for Xcode Cloud or GitHub Actions."""

import argparse
import json
import os
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
FIXTURE_BUNDLE_ID = 'com.local.telegram'
FIXTURE_TEAM_ID = 'C67CF9S4VU'
APP_ROOT = 'Payload/Telegram.app/'
APP_INFO_PLIST = APP_ROOT + 'Info.plist'
# The extensions of a package with widgets (//Telegram:sideloadWidgets), by the end of their bundle identifiers.
EXTENSIONS = {'.Widget': 'com.apple.widgetkit-extension', '.Share': 'com.apple.share-services'}


def build_configuration(env, template):
    api_id = env.get('TELEGRAM_API_ID', '').strip()
    api_hash = env.get('TELEGRAM_API_HASH', '').strip()
    if (not re.fullmatch(r'[1-9][0-9]{0,9}', api_id) or int(api_id) > 2**31 - 1
            or not re.fullmatch(r'[0-9a-fA-F]{32}', api_hash)):
        raise ValueError('Set TELEGRAM_API_ID and TELEGRAM_API_HASH in the workflow environment.')
    bundle_id = env.get('PRODUCT_BUNDLE_IDENTIFIER', FIXTURE_BUNDLE_ID)
    if not re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', bundle_id):
        raise ValueError('The FlashGram Xcode target must use a valid product bundle identifier.')
    return dict(template, api_id=api_id, api_hash=api_hash, bundle_id=bundle_id, team_id=FIXTURE_TEAM_ID)


def verify_ipa(ipa, bundle_id):
    with zipfile.ZipFile(ipa) as archive:
        info = plistlib.loads(archive.read(APP_INFO_PLIST))
        if (info.get('CFBundleIdentifier') != bundle_id or info.get('CFBundleExecutable') != 'Telegram'
                or info.get('FlashGramSideload') is not True):
            raise ValueError('Bazel did not produce the expected FlashGram sideload package.')
        files = {item.filename for item in archive.infolist() if item.file_size and not item.is_dir()}
        for path, label in (
            ('Telegram', 'iOS executable'),
            ('Frameworks/GGDeviceInstaller.framework/GGDeviceInstaller', 'device installer'),
            ('Frameworks/GGXrayCore.framework/GGXrayCore', 'VPN framework'),
        ):
            if APP_ROOT + path not in files:
                raise ValueError('The FlashGram package is missing its {}.'.format(label))


def validate_build_number(build_number):
    if not re.fullmatch(r'[1-9][0-9]*', build_number):
        raise ValueError('The FlashGram build number must be a positive integer.')


def package_ipa(ipa, destination, env, build_number, *, include_widgets=False):
    """Set per-run metadata on an unsigned copy of the cached sideload build."""
    validate_build_number(build_number)
    if ipa.resolve() == destination.resolve():
        raise ValueError('The packaged IPA must be separate from the cached build.')
    configuration = build_configuration(env, {})
    verify_ipa(ipa, configuration['bundle_id'])
    with zipfile.ZipFile(ipa) as unsigned:
        names = unsigned.namelist()
        extension_plists = [name for name in names if name.startswith(APP_ROOT + 'PlugIns/') and name.endswith('.appex/Info.plist')]
        if APP_ROOT + '_CodeSignature/CodeResources' in names or any(
                name.startswith(APP_ROOT + 'PlugIns/') and name.endswith('_CodeSignature/CodeResources') for name in names):
            raise ValueError('Packaging expects an unsigned FlashGram sideload app.')
        if names.count(APP_INFO_PLIST) != 1:
            raise ValueError('The FlashGram package must contain exactly one app Info.plist.')
        expected = {configuration['bundle_id'] + suffix: point for suffix, point in EXTENSIONS.items()} if include_widgets else {}
        if len(extension_plists) != len(expected):
            raise ValueError('The IPA has an unexpected number of extensions.')
        extensions = {}
        for path in extension_plists:
            extension = plistlib.loads(unsigned.read(path))
            point = expected.pop(extension.get('CFBundleIdentifier'), None)
            if point is None or extension.get('NSExtension', {}).get('NSExtensionPointIdentifier') != point:
                raise ValueError('The optional extensions must be the FlashGram widgets and the Share extension.')
            extension['CFBundleVersion'] = build_number
            extensions[path] = extension
        info = plistlib.loads(unsigned.read(APP_INFO_PLIST))

    metadata = {
        'CFBundleVersion': build_number,
        'FlashGramTelegramAPIID': int(configuration['api_id']),
        'FlashGramTelegramAPIHash': configuration['api_hash'],
    }
    info.update(metadata)

    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.flashgram-package-', dir=destination.parent) as work:
        work = Path(work).resolve()
        plists = {APP_INFO_PLIST: info, **extensions}
        for path, value in plists.items():
            updated_plist = work / path
            updated_plist.parent.mkdir(parents=True, exist_ok=True)
            updated_plist.write_bytes(plistlib.dumps(value, fmt=plistlib.FMT_BINARY))

        updated_ipa = work / 'FlashGram.ipa'
        shutil.copyfile(ipa, updated_ipa)
        # Replace the plist without decompressing or rebuilding the executable and resources.
        subprocess.run(['/usr/bin/zip', '-q', str(updated_ipa), *plists], cwd=work, check=True)
        verify_ipa(updated_ipa, configuration['bundle_id'])
        with zipfile.ZipFile(updated_ipa) as package:
            packaged_info = plistlib.loads(package.read(APP_INFO_PLIST))
            if package.namelist().count(APP_INFO_PLIST) != 1 or any(
                    packaged_info.get(key) != value for key, value in metadata.items()):
                raise ValueError('Could not write FlashGram package metadata.')
        updated_ipa.replace(destination)


def stage_app(ipa, destination, bundle_id):
    verify_ipa(ipa, bundle_id)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.flashgram-', dir=destination.parent) as work:
        subprocess.run(['/usr/bin/ditto', '-x', '-k', str(ipa), work], check=True)
        app = Path(work) / 'Payload' / 'Telegram.app'
        executable = app / 'Telegram'
        if not executable.is_file() or not os.access(executable, os.X_OK):
            raise ValueError('The extracted FlashGram executable is missing or not executable.')
        if destination.exists():
            destination.rename(Path(work) / 'previous.app')
        try:
            app.rename(destination)
        except OSError:
            previous = Path(work) / 'previous.app'
            if previous.exists():
                previous.rename(destination)
            raise


def build(env):
    if env.get('ACTION') == 'install' or env.get('CI_XCODEBUILD_ACTION') == 'archive':
        raise ValueError('Select the Build action for FlashGram Compile.')
    if platform.machine() != 'arm64' or not env.get('SDK_NAME', '').startswith('iphoneos'):
        raise ValueError('FlashGram Compile requires Apple silicon and the generic iOS device destination.')
    destination = Path(env['TARGET_BUILD_DIR']) / env['FULL_PRODUCT_NAME']
    if env['FULL_PRODUCT_NAME'] != 'FlashGram.app' or not destination.is_absolute():
        raise ValueError('The FlashGram Xcode target output path is invalid.')
    build_number = env.get('CI_BUILD_NUMBER') or env.get('CURRENT_PROJECT_VERSION') or '1'
    ipa, bundle_id = compile_ipa(env, build_number, 'debug_arm64')
    stage_app(ipa, destination, bundle_id)
    print('Built {}'.format(destination))


def compile_ipa(env, build_number, configuration_name, *, keep_going=False, cache_dir=None, include_widgets=False, include_carplay_audio=False,
                override_xcode=False):
    if platform.machine() != 'arm64':
        raise ValueError('The FlashGram device build requires an Apple silicon runner.')
    with (ROOT / 'build-system' / 'flashgram-configuration.example.json').open() as source:
        configuration = build_configuration(env, json.load(source))
    validate_build_number(build_number)

    # Keep Xcode's selected SDK, but avoid the build phase's linker paths leaking into host tools.
    environment = dict(env)
    for key in ('SDKROOT', 'TOOLCHAINS', 'DYLD_FRAMEWORK_PATH', 'DYLD_LIBRARY_PATH', 'TELEGRAM_API_ID', 'TELEGRAM_API_HASH'):
        environment.pop(key, None)
    environment['PATH'] = environment.get('PATH', os.defpath) + ':/opt/homebrew/bin'

    def run(*command, **overrides):
        subprocess.run(command, cwd=ROOT, env=dict(environment, **overrides), check=True)

    with tempfile.TemporaryDirectory(prefix='flashgram-compile-') as scratch:
        work = Path(scratch)
        config_path = work / 'configuration.json'
        with open(config_path, 'w', opener=lambda path, flags: os.open(path, flags, 0o600)) as output:
            json.dump(configuration, output)
        fixtures = ROOT / 'build-system' / 'fake-codesigning'
        if configuration['bundle_id'] != FIXTURE_BUNDLE_ID:
            local_fixtures = work / 'fixtures'
            shutil.copytree(fixtures / 'profiles', local_fixtures / 'profiles')
            run(sys.executable, 'build-system/Make/RetargetFakeProfiles.py', '--profiles', str(local_fixtures / 'profiles'),
                '--certs', str(fixtures / 'certs'), '--to-id', configuration['bundle_id'])
            fixtures = local_fixtures

        run('build-system/FlashGramBuild.sh', GG_PATCHES_ONLY='1')
        run('FlashGram/Features/Vless/Core/build-core.sh')
        command = [sys.executable, '-u', 'build-system/Make/Make.py']
        if override_xcode:
            command.append('--overrideXcodeVersion')
        if cache_dir is not None:
            command.extend(['--cacheDir', str(cache_dir.resolve())])
        command.extend(['build', '--sideload', '--compileOnly', '--configurationPath', str(config_path),
                        '--codesigningInformationPath', str(fixtures), '--configuration=' + configuration_name,
                        '--buildNumber=' + build_number])
        if include_widgets:
            command.append('--sideloadWidgets')
        if include_carplay_audio:
            command.append('--carplayAudio')
        if keep_going:
            command.append('--continueOnError')
        run(*command)
    return ROOT / 'bazel-bin' / 'Telegram' / 'Telegram.ipa', configuration['bundle_id']


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    output = parser.add_mutually_exclusive_group()
    output.add_argument('--ipa-output', type=Path, help='Copy the build to this IPA path instead of staging an Xcode product.')
    output.add_argument('--verify-only', action='store_true', help='Build and verify the IPA in Bazel output without copying it.')
    parser.add_argument('--package-from', type=Path, help='Package an existing unsigned IPA without running Bazel. Requires --ipa-output.')
    parser.add_argument('--build-number', default='1')
    parser.add_argument('--configuration', choices=('debug_arm64', 'release_arm64'), default='debug_arm64')
    parser.add_argument('--keep-going', action='store_true', help='Continue after an error to report independent build failures.')
    parser.add_argument('--include-widgets', action='store_true', help='Build or package the optional extensions: the widgets and «Share → FlashGram».')
    parser.add_argument('--include-carplay-audio', action='store_true',
                        help='Request the CarPlay audio entitlement for an Apple-approved signing profile.')
    parser.add_argument('--override-xcode-version', action='store_true', help='Build with the selected Xcode instead of the one in versions.json.')
    parser.add_argument('--cache-dir', type=Path, help='Directory for Bazel to reuse successful build outputs.')
    arguments = parser.parse_args()
    device_build = arguments.verify_only or arguments.ipa_output is not None
    if arguments.package_from is not None:
        if arguments.ipa_output is None:
            parser.error('--package-from requires --ipa-output.')
        if arguments.cache_dir is not None or arguments.keep_going:
            parser.error('--package-from does not run Bazel and cannot use --cache-dir or --keep-going.')
    if not device_build:
        if arguments.keep_going:
            parser.error('--keep-going requires --ipa-output or --verify-only.')
        if arguments.cache_dir is not None:
            parser.error('--cache-dir requires --ipa-output or --verify-only.')
    try:
        if arguments.package_from is not None:
            package_ipa(arguments.package_from, arguments.ipa_output, os.environ, arguments.build_number, include_widgets=arguments.include_widgets)
            print('Packaged {}'.format(arguments.ipa_output))
        elif not device_build:
            build(os.environ)
        else:
            ipa, bundle_id = compile_ipa(os.environ, arguments.build_number, arguments.configuration,
                                         keep_going=arguments.keep_going, cache_dir=arguments.cache_dir, include_widgets=arguments.include_widgets,
                                         include_carplay_audio=arguments.include_carplay_audio,
                                         override_xcode=arguments.override_xcode_version)
            verify_ipa(ipa, bundle_id)
            destination = arguments.ipa_output
            if destination is not None:
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ipa, destination)
            print('Built {}'.format(destination or ipa))
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit('FlashGram Compile: {}'.format(error))
