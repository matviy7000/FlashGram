#!/usr/bin/env python3
"""Run the full simulator build and the selected native regression suites on a Mac.

This script does not install Telegram. Bazel's iOS runners install test bundles
on simulators; it does not install or update an app on a physical iPhone.
Logs are private, local and UNREDACTED: review them before sharing. A successful
exit means these commands passed, not that device/UI/animation acceptance passed.
"""

import argparse
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]
NATIVE_TARGETS = (
    ('signing-core', '//FlashGram/Features/SigningManager:GGSigningCoreTests'),
    ('host-suite', '//Tests/AllTests:AllTests'),
    ('signing-materials-ios', '//FlashGram/Features/SigningManager:GGSigningMaterialsTests'),
    ('music-ios', '//FlashGram/Features/Music:GGMusicTests'),
    ('media-player-ios', '//submodules/MediaPlayer:UniversalMediaPlayerTests'),
    ('voice-transcription-ios', '//FlashGram/Features/Voice:GGVoiceTranscriptionTests'),
    ('message-templates-ios', '//FlashGram/Features/Messages:GGMessagesComposerTests'),
    ('badge-packages-ios', '//FlashGram/Features/Interface:GGBadgePackageTests'),
    ('postbox-ios', '//submodules/Postbox:PostboxTests'),
)


def argument_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--configurationPath', type=Path, required=True)
    signing = parser.add_mutually_exclusive_group(required=True)
    signing.add_argument('--codesigningInformationPath', type=Path)
    signing.add_argument('--gitCodesigningRepository')
    signing.add_argument('--xcodeManagedCodesigning', action='store_true')
    parser.add_argument('--gitCodesigningType', choices=('development', 'adhoc', 'appstore', 'enterprise'))
    parser.add_argument('--gitCodesigningUseCurrent', action='store_true')
    parser.add_argument('--buildNumber', type=int, required=True)
    parser.add_argument('--cacheDir', type=Path, default=Path.home() / 'telegram-bazel-cache')
    parser.add_argument('--overrideXcodeVersion', action='store_true')
    return parser


def validate_inputs(args, root=ROOT):
    if sys.platform != 'darwin' or platform.machine() != 'arm64':
        raise ValueError('This runner requires an Apple Silicon Mac with full Xcode; no native tests were run.')
    if args.buildNumber <= 0:
        raise ValueError('--buildNumber must be positive.')
    config = args.configurationPath.expanduser().resolve()
    try:
        configuration = json.loads(config.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        raise ValueError('The private build configuration must be a readable JSON file.') from None
    if not isinstance(configuration, dict) or configuration.get('bundle_id') != 'com.local.telegram':
        raise ValueError('The private build configuration must use bundle_id com.local.telegram.')
    try:
        relative = config.relative_to(root.resolve())
    except ValueError:
        relative = None
    if relative is not None:
        ignored = subprocess.run(
            ['git', 'check-ignore', '-q', '--', str(relative)], cwd=root,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        if ignored.returncode != 0:
            raise ValueError('Keep the private build configuration gitignored or outside the repository.')
    if args.codesigningInformationPath is not None:
        source = args.codesigningInformationPath.expanduser().resolve()
        if not all((source / name).is_dir() for name in ('profiles', 'certs')):
            raise ValueError('The local codesigning directory must contain profiles/ and certs/.')
    if args.gitCodesigningRepository:
        if not args.gitCodesigningType:
            raise ValueError('--gitCodesigningType is required for a signing repository.')
        if not os.environ.get('TELEGRAM_CODESIGNING_GIT_PASSWORD'):
            raise ValueError('Set TELEGRAM_CODESIGNING_GIT_PASSWORD locally before running Make.py.')
    elif args.gitCodesigningType or args.gitCodesigningUseCurrent:
        raise ValueError('Git codesigning options require --gitCodesigningRepository.')


def make_arguments(args):
    global_args = [sys.executable, '-u', str(ROOT / 'build-system/Make/Make.py'),
                   '--cacheDir', str(args.cacheDir.expanduser().resolve())]
    if args.overrideXcodeVersion:
        global_args.append('--overrideXcodeVersion')
    signing_args = ['--configurationPath', str(args.configurationPath.expanduser().resolve())]
    if args.codesigningInformationPath is not None:
        signing_args += ['--codesigningInformationPath', str(args.codesigningInformationPath.expanduser().resolve())]
    elif args.gitCodesigningRepository:
        signing_args += ['--gitCodesigningRepository', args.gitCodesigningRepository,
                         '--gitCodesigningType', args.gitCodesigningType]
        if args.gitCodesigningUseCurrent:
            signing_args.append('--gitCodesigningUseCurrent')
    else:
        signing_args.append('--xcodeManagedCodesigning')
    return global_args, signing_args


def build_plan(args, output):
    python = sys.executable
    stages = [
        ('xcode-version', None, ['xcodebuild', '-version']),
        ('swift-version', None, ['xcrun', 'swift', '--version']),
        ('simulator-runtimes', None, ['xcrun', 'simctl', 'list', 'runtimes']),
        ('simulator-device-types', None, ['xcrun', 'simctl', 'list', 'devicetypes']),
        ('source-revision', None, ['git', 'rev-parse', 'HEAD']),
        ('source-status', None, ['git', 'status', '--short']),
        ('diff-whitespace', None, ['git', '-c', 'core.safecrlf=false', 'diff', '--check']),
        ('build-recipe-python', None, [python, '-m', 'unittest', 'discover', '-s', 'build-system/Make/tests', '-v']),
        ('strings-python', None, [python, '-m', 'unittest', 'discover', '-s', 'FlashGram/Strings/tests', '-v']),
        ('strings-strict', None, [python, 'FlashGram/Strings/check.py', '--strict']),
        ('postbox-import-guard', None, [python, 'build-system/Make/PostboxImportCheck.py']),
        ('audio-fixtures-cli-only', None, [python, 'submodules/MediaPlayer/Tests/Fixtures/generate.py', '--check']),
        ('signing-material-fixtures-python-only', None, [python, 'FlashGram/Features/SigningManager/IOSTests/Fixtures/generate.py', '--check']),
        ('signing-cms-fixtures-python-only', None, [python, 'FlashGram/Features/SigningManager/Tests/Fixtures/generate_cms.py', '--check']),
        ('signing-developer-certificates-python-only', None, [python, 'FlashGram/Features/SigningManager/Tests/Fixtures/generate_developer_certificates.py', '--check']),
        ('signing-apple-trust-assets-python-only', None, [python, 'FlashGram/Features/SigningManager/Tests/Fixtures/check_apple_trust_assets.py', '--check']),
    ]
    global_args, signing_args = make_arguments(args)
    for name, target in NATIVE_TARGETS:
        stages.append((name, target, global_args + ['test'] + signing_args + ['--target', target]))
    # Last: tests can repoint bazel-bin. Always take the UI build from this fresh IPA,
    # never from an old Telegram_archive-root or a different bazel-out configuration.
    stages.append(('telegram-simulator-build', '//Telegram:Telegram', global_args + [
        'build', '--continueOnError',
    ] + signing_args + [
        '--buildNumber', str(args.buildNumber), '--configuration', 'debug_sim_arm64',
        '--outputBuildArtifactsPath', str(output / 'artifacts'),
    ]))
    return stages


def private_file(path):
    return os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w', encoding='utf-8')


def run_plan(stages, root, output):
    results = [{'name': name, 'target': target, 'status': 'not_run', 'exit_code': None,
                'log': '{:02d}-{}.log'.format(i, name)}
               for i, (name, target, _) in enumerate(stages, 1)]
    interrupted = False
    for (_, _, command), result in zip(stages, results):
        print('Running {} (log: {})'.format(result['name'], result['log']), flush=True)
        start = time.monotonic()
        with private_file(output / result['log']) as log:
            try:
                completed = subprocess.run(command, cwd=root, stdout=log, stderr=subprocess.STDOUT)
                result['exit_code'] = completed.returncode
                result['status'] = 'passed' if completed.returncode == 0 else 'failed'
            except OSError as error:
                log.write(str(error) + '\n')
                result['status'] = 'failed'
            except KeyboardInterrupt:
                result['status'] = 'interrupted'
                interrupted = True
        result['duration_seconds'] = round(time.monotonic() - start, 2)
        print('{}: {}'.format(result['name'], result['status']), flush=True)
        if interrupted:
            break
    summary = {
        'command_checks': 'passed' if all(r['status'] == 'passed' for r in results) else 'incomplete_or_failed',
        'manual_acceptance': {
            'device_playback_and_whisper': 'not_run',
            'ui_and_animation_frame_review': 'not_run',
            'device_codesigning_and_installation': 'not_run',
            'system_expiry_reminder_permission_and_delivery': 'not_run',
        },
        'logs_are_unredacted': True,
        'stages': results,
    }
    with private_file(output / 'summary.json') as stream:
        json.dump(summary, stream, indent=2)
        stream.write('\n')
    return 130 if interrupted else (0 if summary['command_checks'] == 'passed' else 1)


def main():
    parser = argument_parser()
    args = parser.parse_args()
    try:
        validate_inputs(args)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    output = Path(tempfile.mkdtemp(prefix='telegram-macbook-acceptance-'))
    print('Private, UNREDACTED logs: {}'.format(output), flush=True)
    print('No Telegram/device installation or manual acceptance; iOS runners install simulator test bundles.', flush=True)
    code = run_plan(build_plan(args, output), ROOT, output)
    print('Results: {}'.format(output / 'summary.json'))
    print('Review logs before sharing. Check the app itself on a device or a simulator afterwards.')
    return code


if __name__ == '__main__':
    sys.exit(main())
