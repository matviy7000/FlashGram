"""Tests of runner orchestration only. No Xcode, Bazel, simulator or app runs here."""

import ast
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

from test_whisper_build_recipe import rule_attributes


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('macbook_acceptance', ROOT / 'build-system/Make/MacBookAcceptance.py')
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)


class MacBookAcceptanceTests(unittest.TestCase):
    def setUp(self):
        parent = Path(os.environ['LOCALAPPDATA']) / 'Temp/opencode' if os.name == 'nt' else None
        self.scratch = tempfile.TemporaryDirectory(dir=parent, prefix='macbook-runner-tests-')
        self.addCleanup(self.scratch.cleanup)
        self.output = Path(self.scratch.name)
        self.config = self.output / 'private.json'
        self.config.write_text(json.dumps({'bundle_id': 'com.local.telegram', 'api_hash': 'secret-fixture'}), encoding='utf-8')
        self.signing = self.output / 'signing'
        for name in ('profiles', 'certs'):
            (self.signing / name).mkdir(parents=True)

    def args(self, *extra):
        return runner.argument_parser().parse_args([
            '--configurationPath', str(self.config),
            '--codesigningInformationPath', str(self.signing), '--buildNumber', '42',
        ] + list(extra))

    def validate_on_mac(self, args):
        with mock.patch.object(runner.sys, 'platform', 'darwin'), mock.patch.object(runner.platform, 'machine', return_value='arm64'):
            runner.validate_inputs(args)

    def test_non_mac_and_intel_are_rejected_before_native_work(self):
        for host, machine in [('win32', 'AMD64'), ('linux', 'aarch64'), ('darwin', 'x86_64')]:
            with self.subTest(host=host), mock.patch.object(runner.sys, 'platform', host), mock.patch.object(runner.platform, 'machine', return_value=machine), mock.patch.object(runner.subprocess, 'run') as run:
                with self.assertRaisesRegex(ValueError, 'Apple Silicon Mac'):
                    runner.validate_inputs(self.args())
                run.assert_not_called()

    def test_external_private_configuration_is_not_copied_or_logged(self):
        before = self.config.read_bytes()
        self.validate_on_mac(self.args())
        self.assertEqual(self.config.read_bytes(), before)
        self.assertNotIn('secret-fixture', str(runner.build_plan(self.args(), self.output)))

    def test_wrong_bundle_id_is_rejected_without_echoing_configuration(self):
        self.config.write_text(json.dumps({'bundle_id': 'wrong', 'api_hash': 'secret-fixture'}), encoding='utf-8')
        with self.assertRaisesRegex(ValueError, 'com.local.telegram') as failure:
            self.validate_on_mac(self.args())
        self.assertNotIn('secret-fixture', str(failure.exception))

    def test_configuration_inside_repo_must_be_ignored(self):
        with mock.patch.object(runner.sys, 'platform', 'darwin'), mock.patch.object(runner.platform, 'machine', return_value='arm64'), mock.patch.object(runner.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1)):
            with self.assertRaisesRegex(ValueError, 'gitignored'):
                runner.validate_inputs(self.args(), root=self.output)

    def test_missing_local_material_and_git_options_with_local_source_are_rejected(self):
        args = self.args()
        args.codesigningInformationPath = self.output / 'missing'
        with self.assertRaisesRegex(ValueError, 'profiles/ and certs/'):
            self.validate_on_mac(args)
        with self.assertRaisesRegex(ValueError, 'require --gitCodesigningRepository'):
            self.validate_on_mac(self.args('--gitCodesigningUseCurrent'))

    def test_nonpositive_build_numbers_are_rejected(self):
        for number in (0, -1):
            args = self.args()
            args.buildNumber = number
            with self.subTest(number=number), self.assertRaisesRegex(ValueError, 'must be positive'):
                self.validate_on_mac(args)

    def test_invalid_configuration_has_a_generic_error_without_content(self):
        for text in ('not-json-secret', '[]'):
            self.config.write_text(text, encoding='utf-8')
            with self.subTest(text=text), self.assertRaises(ValueError) as failure:
                self.validate_on_mac(self.args())
            self.assertNotIn(text, str(failure.exception))

    def test_xcode_managed_mode_is_simulator_only_not_evidence_of_device_signing(self):
        args = self.args()
        args.codesigningInformationPath = None
        args.xcodeManagedCodesigning = True
        self.validate_on_mac(args)
        global_args, signing_args = runner.make_arguments(args)
        self.assertIn('--xcodeManagedCodesigning', signing_args)
        self.assertNotIn('--codesigningInformationPath', signing_args)
        self.assertNotIn('--gitCodesigningRepository', signing_args)
        self.assertNotIn('--configuration', global_args)
        self.assertNotIn('debug_arm64', str(runner.build_plan(args, self.output)))

    def test_git_source_requires_type_and_local_environment_password(self):
        args = self.args()
        args.codesigningInformationPath = None
        args.gitCodesigningRepository = 'git@example.invalid:signing.git'
        with self.assertRaisesRegex(ValueError, 'gitCodesigningType'):
            self.validate_on_mac(args)
        args.gitCodesigningType = 'development'
        with mock.patch.dict(os.environ, {'TELEGRAM_CODESIGNING_GIT_PASSWORD': ''}):
            with self.assertRaisesRegex(ValueError, 'Set TELEGRAM_CODESIGNING_GIT_PASSWORD'):
                self.validate_on_mac(args)
        with mock.patch.dict(os.environ, {'TELEGRAM_CODESIGNING_GIT_PASSWORD': 'local-secret'}):
            self.validate_on_mac(args)
            self.assertNotIn('local-secret', str(runner.build_plan(args, self.output)))

    def test_all_native_targets_exist_and_ios_suites_are_not_assumed_in_host_suite(self):
        for _, label in runner.NATIVE_TARGETS:
            package, target = label.removeprefix('//').split(':')
            rule = 'test_suite' if target == 'AllTests' else ('swift_test' if target == 'GGSigningCoreTests' else 'ios_unit_test')
            self.assertTrue(rule_attributes(ROOT / package / 'BUILD', rule, target))
        host = rule_attributes(ROOT / 'Tests/AllTests/BUILD', 'test_suite', 'AllTests')
        self.assertIn('//FlashGram/Features/SigningManager:GGSigningCoreTests', ast.literal_eval(host['tests']))
        for _, label in runner.NATIVE_TARGETS[2:]:
            self.assertNotIn(label, ast.literal_eval(host['tests']))

    def test_original_preflight_and_workspace_are_in_real_core_and_app_globs(self):
        # Build-graph coverage only, not Swift compilation or execution evidence.
        package = ROOT / 'FlashGram/Features/SigningManager'
        core = rule_attributes(package / 'BUILD', 'swift_test', 'GGSigningCoreTests')
        app = rule_attributes(package / 'BUILD', 'swift_library', 'GGSigningManager')
        for sources, patterns in [(core['srcs'], ['Sources/Core/*.swift', 'Tests/*.swift']),
                                  (app['srcs'], ['Sources/**/*.swift'])]:
            self.assertIsInstance(sources, ast.Call)
            self.assertIsInstance(sources.func, ast.Name)
            self.assertEqual(sources.func.id, 'glob')
            self.assertEqual(len(sources.args), 1)
            self.assertEqual(sources.keywords, [])
            self.assertEqual(ast.literal_eval(sources.args[0]), patterns)
        expected = ['Sources/Core/GGSigningOriginalEntitlements.swift', 'Sources/Core/GGSigningOriginalPreflight.swift',
                    'Sources/Core/GGSigningOriginalWorkspace.swift',
                    'Sources/Core/GGSigningProfileAssignmentPreflight.swift', 'Sources/Core/GGSigningProfileCompatibility.swift',
                    'Sources/Core/GGSigningEntitlements.swift', 'Tests/GGSigningProfilePreflightTests.swift',
                    'Tests/GGSigningOriginalPreflightTests.swift', 'Tests/GGSigningOriginalWorkspaceTests.swift',
                     'Tests/GGSigningCoreTests.swift', 'Sources/Core/GGSigningStorage.swift',
                      'Sources/Core/GGSigningExpiryPlan.swift', 'Tests/GGSigningExpiryPlanTests.swift',
                       'Sources/Core/GGSigningMachOParser.swift', 'Tests/GGSigningMachOSectionTests.swift',
                       'Sources/Core/GGSigningCodeDirectoryIntegrity.swift', 'Tests/GGSigningCodeDirectoryIntegrityTests.swift',
                        'Sources/Core/GGSigningMachOHashIntegrity.swift', 'Tests/GGSigningMachOHashIntegrityTests.swift',
                        'Sources/Core/GGSigningCMSBinding.swift', 'Sources/Core/GGSigningCMSDER.swift',
                        'Sources/Core/GGSigningCMSHashAgility.swift', 'Tests/GGSigningCMSBindingTests.swift',
                         'Tests/GGSigningCMSGrammarTests.swift', 'Tests/GGSigningSyntheticCMS.swift',
                         'Sources/Core/GGSigningDeveloperCertificatePolicy.swift',
                         'Tests/GGSigningDeveloperCertificatePolicyTests.swift', 'Tests/GGSigningSyntheticDeveloperCertificates.swift',
                         'Sources/Core/GGSigningAppleTrustAssets.swift', 'Sources/Core/GGSigningAppleCertificateTrust.swift',
                         'Tests/GGSigningAppleCertificateTrustTests.swift']
        core_sources = {str(path.relative_to(package)).replace('\\', '/') for pattern in ('Sources/Core/*.swift', 'Tests/*.swift')
                        for path in package.glob(pattern)}
        app_sources = {str(path.relative_to(package)).replace('\\', '/') for path in package.glob('Sources/**/*.swift')}
        self.assertTrue(set(expected) <= core_sources)
        self.assertTrue({path for path in expected if path.startswith('Sources/')} <= app_sources)
        self.assertIn(('signing-core', '//FlashGram/Features/SigningManager:GGSigningCoreTests'), runner.NATIVE_TARGETS)

    def test_reminder_service_and_integration_tests_are_on_app_and_ios_graph(self):
        # This pins source inclusion, not UNUserNotificationCenter behavior.
        package = ROOT / 'FlashGram/Features/SigningManager'
        tests = rule_attributes(package / 'BUILD', 'swift_library', 'GGSigningMaterialsTestsLib')
        self.assertIsInstance(tests['srcs'], ast.Call)
        self.assertEqual(tests['srcs'].func.id, 'glob')
        self.assertEqual(ast.literal_eval(tests['srcs'].args[0]), ['IOSTests/**/*.swift'])
        self.assertEqual(tests['srcs'].keywords, [])
        sources = {str(path.relative_to(package)).replace('\\', '/') for path in package.glob('IOSTests/**/*.swift')}
        self.assertTrue({'IOSTests/GGSigningExpiryRemindersTests.swift', 'IOSTests/GGSigningMaterialsViewModelTests.swift'} <= sources)
        app = rule_attributes(package / 'BUILD', 'swift_library', 'GGSigningManager')
        self.assertEqual(ast.literal_eval(app['srcs'].args[0]), ['Sources/**/*.swift'])
        self.assertTrue((package / 'Sources/UI/GGSigningExpiryReminders.swift').is_file())
        ios = rule_attributes(package / 'BUILD', 'ios_unit_test', 'GGSigningMaterialsTests')
        self.assertIn(':GGSigningMaterialsTestsLib', ast.literal_eval(ios['deps']))
        self.assertIn(('signing-materials-ios', '//FlashGram/Features/SigningManager:GGSigningMaterialsTests'), runner.NATIVE_TARGETS)

    def test_make_flags_are_in_their_supported_positions_and_full_build_is_last(self):
        stages = runner.build_plan(self.args('--overrideXcodeVersion'), self.output)
        for name, target, command in stages:
            if name in dict(runner.NATIVE_TARGETS):
                self.assertLess(command.index('--overrideXcodeVersion'), command.index('test'))
                self.assertGreater(command.index('--configurationPath'), command.index('test'))
                self.assertEqual(command[-2:], ['--target', target])
                self.assertNotIn('--configuration', command)
                self.assertNotIn('--disableProvisioningProfiles', command)
        name, target, command = stages[-1]
        self.assertEqual((name, target), ('telegram-simulator-build', '//Telegram:Telegram'))
        self.assertNotIn('--target', command)
        self.assertIn('--continueOnError', command)
        self.assertEqual(command[command.index('--configuration') + 1], 'debug_sim_arm64')
        self.assertEqual(command[command.index('--outputBuildArtifactsPath') + 1], str(self.output / 'artifacts'))

    def test_paths_with_spaces_remain_single_arguments_and_plan_has_no_install_or_regeneration(self):
        args = self.args()
        args.configurationPath = self.output / 'folder with spaces/private.json'
        stages = runner.build_plan(args, self.output)
        for name, _, command in stages:
            if name in dict(runner.NATIVE_TARGETS):
                self.assertEqual(command[command.index('--configurationPath') + 1], str(args.configurationPath.resolve()))
            self.assertNotIn('install', command)
            self.assertNotIn('uninstall', command)
            self.assertNotIn('erase', command)
        fixture = next(command for name, _, command in stages if name == 'audio-fixtures-cli-only')
        self.assertEqual(fixture[-1], '--check')

    def test_material_fixture_check_is_explicit_and_precedes_native_security_suite(self):
        stages = runner.build_plan(self.args(), self.output)
        names = [name for name, _, _ in stages]
        name = 'signing-material-fixtures-python-only'
        self.assertLess(names.index(name), names.index('signing-materials-ios'))
        target, command = next((target, command) for stage, target, command in stages if stage == name)
        self.assertIsNone(target)
        self.assertEqual(command, [runner.sys.executable, 'FlashGram/Features/SigningManager/IOSTests/Fixtures/generate.py', '--check'])

    def test_cms_fixture_check_is_explicit_and_precedes_native_core_without_regeneration(self):
        stages = runner.build_plan(self.args(), self.output)
        names = [name for name, _, _ in stages]
        name = 'signing-cms-fixtures-python-only'
        self.assertLess(names.index(name), names.index('signing-core'))
        target, command = next((target, command) for stage, target, command in stages if stage == name)
        self.assertIsNone(target)
        self.assertEqual(command, [runner.sys.executable, 'FlashGram/Features/SigningManager/Tests/Fixtures/generate_cms.py', '--check'])

    def test_developer_certificate_fixture_check_precedes_native_core_without_regeneration(self):
        stages = runner.build_plan(self.args(), self.output)
        names = [name for name, _, _ in stages]
        name = 'signing-developer-certificates-python-only'
        self.assertLess(names.index(name), names.index('signing-core'))
        target, command = next((target, command) for stage, target, command in stages if stage == name)
        self.assertIsNone(target)
        self.assertEqual(command, [runner.sys.executable, 'FlashGram/Features/SigningManager/Tests/Fixtures/generate_developer_certificates.py', '--check'])

    def test_apple_trust_asset_check_precedes_native_core_without_network_or_regeneration(self):
        stages = runner.build_plan(self.args(), self.output)
        names = [name for name, _, _ in stages]
        name = 'signing-apple-trust-assets-python-only'
        self.assertLess(names.index(name), names.index('signing-core'))
        target, command = next((target, command) for stage, target, command in stages if stage == name)
        self.assertIsNone(target)
        self.assertEqual(command, [runner.sys.executable, 'FlashGram/Features/SigningManager/Tests/Fixtures/check_apple_trust_assets.py', '--check'])

    def test_failures_continue_and_produce_nonzero_summary_without_command_secrets(self):
        stages = [('one', '//test:one', ['not-a-command', 'secret-argument']),
                  ('two', '//test:two', ['second'])]
        with mock.patch.object(runner.subprocess, 'run', side_effect=[subprocess.CompletedProcess([], 7), subprocess.CompletedProcess([], 0)]) as run:
            self.assertEqual(runner.run_plan(stages, ROOT, self.output), 1)
        self.assertEqual(run.call_count, 2)
        self.assertNotIn('shell', run.call_args.kwargs)
        text = (self.output / 'summary.json').read_text(encoding='utf-8')
        summary = json.loads(text)
        self.assertEqual([r['status'] for r in summary['stages']], ['failed', 'passed'])
        self.assertEqual([r['exit_code'] for r in summary['stages']], [7, 0])
        self.assertNotIn('secret-argument', text)
        self.assertTrue(summary['logs_are_unredacted'])

    def test_success_never_marks_manual_acceptance_as_passed(self):
        with mock.patch.object(runner.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)):
            self.assertEqual(runner.run_plan([('one', None, ['one'])], ROOT, self.output), 0)
        summary = json.loads((self.output / 'summary.json').read_text(encoding='utf-8'))
        self.assertEqual(summary['command_checks'], 'passed')
        self.assertEqual(set(summary['manual_acceptance'].values()), {'not_run'})
        self.assertEqual(summary['manual_acceptance']['system_expiry_reminder_permission_and_delivery'], 'not_run')

    def test_missing_executable_is_a_failure_not_a_skip(self):
        with mock.patch.object(runner.subprocess, 'run', side_effect=FileNotFoundError('missing tool')):
            self.assertEqual(runner.run_plan([('one', None, ['one'])], ROOT, self.output), 1)
        summary = json.loads((self.output / 'summary.json').read_text(encoding='utf-8'))
        self.assertEqual(summary['stages'][0]['status'], 'failed')

    def test_interruption_marks_remaining_steps_not_run_and_returns_130(self):
        with mock.patch.object(runner.subprocess, 'run', side_effect=KeyboardInterrupt) as run:
            self.assertEqual(runner.run_plan([('one', None, ['one']), ('two', None, ['two'])], ROOT, self.output), 130)
        run.assert_called_once()
        summary = json.loads((self.output / 'summary.json').read_text(encoding='utf-8'))
        self.assertEqual([r['status'] for r in summary['stages']], ['interrupted', 'not_run'])


if __name__ == '__main__':
    unittest.main()
