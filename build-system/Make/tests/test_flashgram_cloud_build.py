import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import FlashGramCloudBuild as cloud


class FlashGramCloudBuildTests(unittest.TestCase):
    def test_cloud_build_uses_validated_telegram_configuration(self):
        settings = {'PRODUCT_BUNDLE_IDENTIFIER': 'org.example.flashgram', 'TELEGRAM_API_ID': '12345', 'TELEGRAM_API_HASH': 'a' * 32}
        config = cloud.build_configuration(settings, {'enable_siri': False})
        self.assertEqual(config['bundle_id'], 'org.example.flashgram')
        self.assertEqual(config['team_id'], cloud.FIXTURE_TEAM_ID)
        self.assertFalse(config['enable_siri'])
        for key in settings:
            with self.subTest(key=key), self.assertRaises(ValueError):
                cloud.build_configuration(dict(settings, **{key: 'invalid\nvalue'}), {})

    def test_compile_scheme_requires_a_device_action(self):
        with patch.object(cloud.platform, 'machine', return_value='arm64'):
            with self.assertRaisesRegex(ValueError, 'generic iOS device'):
                cloud.build({'SDK_NAME': 'iphonesimulator27.1'})
            with self.assertRaisesRegex(ValueError, 'Select the Build action'):
                cloud.build({'CI_XCODEBUILD_ACTION': 'archive'})

    def test_device_build_passes_configuration_and_keeps_api_credentials_out_of_child_environment(self):
        environment = {'TELEGRAM_API_ID': '12345', 'TELEGRAM_API_HASH': 'a' * 32, 'DEVELOPER_DIR': '/example/Xcode'}
        with patch.object(cloud.platform, 'machine', return_value='arm64'), patch.object(cloud.subprocess, 'run') as run:
            ipa, bundle_id = cloud.compile_ipa(environment, '3740', 'release_arm64')
        self.assertEqual(ipa.name, 'Telegram.ipa')
        self.assertEqual(bundle_id, cloud.FIXTURE_BUNDLE_ID)
        command = run.call_args.args[0]
        self.assertIn('--configuration=release_arm64', command)
        self.assertIn('--sideload', command)
        self.assertIn('--compileOnly', command)
        self.assertNotIn('--continueOnError', command)
        self.assertNotIn('--cacheDir', command)
        child_environment = run.call_args.kwargs['env']
        self.assertNotIn('TELEGRAM_API_ID', child_environment)
        self.assertNotIn('TELEGRAM_API_HASH', child_environment)
        self.assertEqual(child_environment['DEVELOPER_DIR'], '/example/Xcode')

    def test_device_build_can_cache_results_while_reporting_independent_errors(self):
        environment = {'TELEGRAM_API_ID': '12345', 'TELEGRAM_API_HASH': 'a' * 32}
        with tempfile.TemporaryDirectory() as work:
            cache_dir = Path(work) / 'Bazel disk cache'
            with patch.object(cloud.platform, 'machine', return_value='arm64'), patch.object(cloud.subprocess, 'run') as run:
                cloud.compile_ipa(environment, '3740', 'debug_arm64', keep_going=True, cache_dir=cache_dir)
        command = run.call_args.args[0]
        self.assertEqual(command[3:6], ('--cacheDir', str(cache_dir.resolve()), 'build'))
        self.assertIn('--continueOnError', command)

    @unittest.skipUnless(shutil.which('zip'), 'requires the ZIP updater')
    def test_packages_the_cached_ipa_without_compiling_or_mutating_it(self):
        credentials = {'TELEGRAM_API_ID': '12345', 'TELEGRAM_API_HASH': 'a' * 32}
        fixture_info = {
            'CFBundleIdentifier': cloud.FIXTURE_BUNDLE_ID,
            'CFBundleExecutable': 'Telegram',
            'CFBundleVersion': '1',
            'FlashGramSideload': True,
        }
        with tempfile.TemporaryDirectory() as work:
            ipa = Path(work) / 'Telegram.ipa'
            output = Path(work) / 'products' / 'FlashGram.ipa'
            with zipfile.ZipFile(ipa, 'w', compression=zipfile.ZIP_DEFLATED) as fixture:
                fixture.writestr(cloud.APP_INFO_PLIST, plistlib.dumps(fixture_info))
                executable = zipfile.ZipInfo(cloud.APP_ROOT + 'Telegram')
                executable.create_system = 3
                executable.external_attr = 0o100755 << 16
                fixture.writestr(executable, b'fixture executable', compress_type=zipfile.ZIP_DEFLATED)
                for name in ('GGDeviceInstaller', 'GGXrayCore'):
                    fixture.writestr(f'{cloud.APP_ROOT}Frameworks/{name}.framework/{name}', b'fixture framework')
            original_bytes = ipa.read_bytes()

            with patch.object(cloud, 'compile_ipa', side_effect=AssertionError('unexpected compilation')):
                cloud.package_ipa(ipa, output, credentials, '3740')
            self.assertEqual(ipa.read_bytes(), original_bytes)
            with zipfile.ZipFile(output) as package:
                info = plistlib.loads(package.read(cloud.APP_INFO_PLIST))
                self.assertEqual(info, dict(fixture_info, CFBundleVersion='3740', FlashGramTelegramAPIID=12345,
                                            FlashGramTelegramAPIHash='a' * 32))
                self.assertEqual(package.namelist().count(cloud.APP_INFO_PLIST), 1)
                self.assertEqual(package.getinfo(executable.filename).external_attr, executable.external_attr)
                self.assertEqual(package.read(executable.filename), b'fixture executable')

            with zipfile.ZipFile(ipa, 'a') as signed:
                signed.writestr(cloud.APP_ROOT + '_CodeSignature/CodeResources', b'fixture signature')
            previous = output.read_bytes()
            with self.assertRaisesRegex(ValueError, 'expects an unsigned'):
                cloud.package_ipa(ipa, output, credentials, '3741')
            self.assertEqual(output.read_bytes(), previous)

    @unittest.skipUnless(shutil.which('zip'), 'requires the ZIP updater')
    def test_optional_widget_package_updates_both_bundle_versions(self):
        credentials = {'TELEGRAM_API_ID': '12345', 'TELEGRAM_API_HASH': 'a' * 32}
        with tempfile.TemporaryDirectory() as work:
            ipa = Path(work) / 'Telegram.ipa'
            output = Path(work) / 'FlashGram.ipa'
            widget_plist = cloud.APP_ROOT + 'PlugIns/Widget.appex/Info.plist'
            share_plist = cloud.APP_ROOT + 'PlugIns/Share.appex/Info.plist'
            with zipfile.ZipFile(ipa, 'w') as archive:
                archive.writestr(cloud.APP_INFO_PLIST, plistlib.dumps({
                    'CFBundleIdentifier': cloud.FIXTURE_BUNDLE_ID,
                    'CFBundleExecutable': 'Telegram',
                    'CFBundleVersion': '1',
                    'FlashGramSideload': True,
                }))
                archive.writestr(widget_plist, plistlib.dumps({
                    'CFBundleIdentifier': cloud.FIXTURE_BUNDLE_ID + '.Widget',
                    'CFBundleVersion': '1',
                    'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.widgetkit-extension'},
                }))
                archive.writestr(share_plist, plistlib.dumps({
                    'CFBundleIdentifier': cloud.FIXTURE_BUNDLE_ID + '.Share',
                    'CFBundleVersion': '1',
                    'NSExtension': {'NSExtensionPointIdentifier': 'com.apple.share-services'},
                }))
                archive.writestr(cloud.APP_ROOT + 'Telegram', b'fixture')
                for name in ('GGDeviceInstaller', 'GGXrayCore'):
                    archive.writestr(f'{cloud.APP_ROOT}Frameworks/{name}.framework/{name}', b'fixture')
            with self.assertRaisesRegex(ValueError, 'unexpected number of extensions'):
                cloud.package_ipa(ipa, output, credentials, '3740')
            original = ipa.read_bytes()
            cloud.package_ipa(ipa, output, credentials, '3740', include_widgets=True)
            self.assertEqual(ipa.read_bytes(), original)
            with zipfile.ZipFile(output) as archive:
                for path in (widget_plist, share_plist, cloud.APP_INFO_PLIST):
                    self.assertEqual(plistlib.loads(archive.read(path))['CFBundleVersion'], '3740')
        with patch.object(cloud.platform, 'machine', return_value='arm64'), patch.object(cloud.subprocess, 'run') as run:
            cloud.compile_ipa(credentials, '3740', 'debug_arm64', include_widgets=True)
        self.assertIn('--sideloadWidgets', run.call_args.args[0])

    @unittest.skipUnless(shutil.which('ditto'), 'requires the macOS ZIP extractor')
    def test_stages_actual_bazel_bundle_and_preserves_a_previous_build_on_failure(self):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            contents = root / 'contents'
            app = contents / 'Payload' / 'Telegram.app'
            app.mkdir(parents=True)
            with (app / 'Info.plist').open('wb') as output:
                plistlib.dump({
                    'CFBundleIdentifier': 'org.example.flashgram',
                    'CFBundleExecutable': 'Telegram',
                    'FlashGramSideload': True,
                }, output)
            (app / 'Telegram').write_bytes(b'test executable')
            os.chmod(app / 'Telegram', 0o755)
            for name in ('GGDeviceInstaller', 'GGXrayCore'):
                framework = app / 'Frameworks' / (name + '.framework')
                framework.mkdir(parents=True)
                (framework / name).write_bytes(b'test framework')
            ipa = root / 'Telegram.ipa'
            destination = root / 'products' / 'FlashGram.app'
            subprocess.run(['ditto', '-c', '-k', str(contents), str(ipa)], check=True)
            cloud.stage_app(ipa, destination, 'org.example.flashgram')
            self.assertEqual((destination / 'Telegram').read_bytes(), b'test executable')

            (app / 'Frameworks' / 'GGXrayCore.framework' / 'GGXrayCore').unlink()
            ipa.unlink()
            subprocess.run(['ditto', '-c', '-k', str(contents), str(ipa)], check=True)
            with self.assertRaisesRegex(ValueError, 'missing its VPN framework'):
                cloud.stage_app(ipa, destination, 'org.example.flashgram')
            self.assertTrue((destination / 'Frameworks' / 'GGXrayCore.framework' / 'GGXrayCore').is_file())
