"""Opt-in host audit, NOT a production signer or a full signature verifier.

Requires POSIX, clang++ with ASan/UBSan, pkg-config and OpenSSL 3 development
headers. Builds only a fixed source subset; never invokes upstream build scripts,
the upstream CLI, installs packages, opens user IPAs or persists private keys.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import re
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import urllib.request


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
COMMIT = '9299685bab7ef99827e06e5dfda93af747386590'
REPOSITORY = 'https://github.com/zhlynn/zsign'
SOURCE_LIMIT = 2 * 1024 * 1024
COMPILE_SOURCES = (
    'src/archo.cpp', 'src/signing.cpp', 'src/openssl.cpp',
    'src/common/json.cpp', 'src/common/fs.cpp', 'src/common/log.cpp',
    'src/common/sha.cpp', 'src/common/util.cpp',
)


def tlv(tag, data):
    if len(data) >= 128:
        raise ValueError('Control fixture is intentionally short-form only')
    return bytes((tag, len(data))) + data


def narrow_control():
    """Independent byte oracle for the supported Boolean/string/string-array shape."""
    entries = (
        ('enabled', tlv(1, b'\xff')),
        ('groups', tlv(0x30, tlv(0x0c, b'second') + tlv(0x0c, b'first'))),
        ('name', tlv(0x0c, 'caf\u00e9'.encode('utf-8'))),
    )
    return tlv(0xb0, b''.join(tlv(0x30, tlv(0x0c, key.encode()) + value)
                            for key, value in entries)).hex()


CASES = (
    ('der-narrow-control', 'control', narrow_control()),
    ('macho-control', 'control', 'accepted=1'),
    ('cms-control', 'control', 'upstream_content=accepted cms_signature=valid'),
    ('der-integer-one', 'control', '020101'),
    ('der-integer-128', 'incorrect_der_integer', '02818080'),
    ('der-integer-zero', 'undefined_behavior', 'runtime error:'),
    ('der-invalid-plist', 'process_abort', 'Unsupported Entitlements DER Type'),
    ('macho-truncated-magic', 'out_of_bounds_read', 'AddressSanitizer: heap-buffer-overflow'),
    ('macho-missing-command', 'out_of_bounds_read', 'AddressSanitizer: heap-buffer-overflow'),
    ('macho-zero-command-size', 'malformed_input_accepted', 'accepted=1'),
    ('macho-signature-past-end', 'out_of_bounds_read', 'AddressSanitizer: heap-buffer-overflow'),
    ('macho-section-past-end', 'out_of_bounds_read', 'AddressSanitizer: heap-buffer-overflow'),
    ('macho-empty-signature', 'presence_not_validity', 'File is signed.\naccepted=1 reported_signed=1'),
    ('cms-tampered', 'content_not_verification', 'upstream_content=accepted cms_signature=invalid'),
)


def load_lock(path=HERE / 'source-lock.json'):
    lock = json.loads(path.read_text(encoding='utf-8'))
    if (lock.get('schema'), lock.get('repository'), lock.get('commit')) != (1, REPOSITORY, COMMIT):
        raise ValueError('Unexpected source-lock identity')
    files = lock.get('files')
    if not isinstance(files, list) or not 1 <= len(files) <= 100:
        raise ValueError('Invalid source-lock file list')
    seen = set()
    total = 0
    for entry in files:
        name = entry.get('path', '')
        path = PurePosixPath(name)
        if (not name or path.is_absolute() or str(path) != name
                or any(part in ('', '.', '..') for part in name.split('/'))
                or not re.fullmatch(r'[A-Za-z0-9_./-]+', name)
                or name in seen):
            raise ValueError('Unsafe or duplicate source-lock path')
        seen.add(name)
        length = entry.get('bytes')
        if type(length) is not int or not 0 < length <= 1024 * 1024:
            raise ValueError('Invalid source-lock size')
        total += length
        if (not re.fullmatch(r'[0-9a-f]{64}', entry.get('sha256', ''))
                or not re.fullmatch(r'[0-9a-f]{40}', entry.get('git_blob', ''))):
            raise ValueError('Invalid source-lock digest')
    if total > SOURCE_LIMIT or not set(COMPILE_SOURCES).issubset(seen) or 'LICENSE' not in seen:
        raise ValueError('Incomplete or oversized source-lock')
    return lock


def verify_bytes(entry, data):
    blob = b'blob ' + str(len(data)).encode('ascii') + b'\0' + data
    if (len(data) != entry['bytes'] or hashlib.sha256(data).hexdigest() != entry['sha256']
            or hashlib.sha1(blob).hexdigest() != entry['git_blob']):
        raise ValueError('Source checksum mismatch: ' + entry['path'])


def read_source(root, entry):
    """No links/special files; caller compiles a private copy of these exact bytes."""
    path = root
    if not stat.S_ISDIR(root.lstat().st_mode):
        raise ValueError('Source root must be a real directory')
    parts = PurePosixPath(entry['path']).parts
    for index, part in enumerate(parts):
        path = path / part
        mode = path.lstat().st_mode
        expected = stat.S_ISREG if index == len(parts) - 1 else stat.S_ISDIR
        if not expected(mode):
            raise ValueError('Source contains a link or special file')
    with path.open('rb') as source:
        data = source.read(entry['bytes'] + 1)
    verify_bytes(entry, data)
    return data


def snapshot(lock, destination, source=None, opener=urllib.request.urlopen):
    for entry in lock['files']:
        if source is None:
            url = 'https://raw.githubusercontent.com/zhlynn/zsign/' + COMMIT + '/' + entry['path']
            with opener(url, timeout=60) as response:
                data = response.read(entry['bytes'] + 1)
            verify_bytes(entry, data)
        else:
            data = read_source(source, entry)
        path = destination / entry['path']
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with path.open('xb') as output:
            output.write(data)
        path.chmod(0o600)


def child_limits(cpu_seconds, file_bytes):
    import resource
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_CPU, (cpu_seconds, cpu_seconds))
    resource.setrlimit(resource.RLIMIT_FSIZE, (file_bytes, file_bytes))
    # Do NOT cap virtual address space: ASan reserves its shadow there. These
    # limits/timeouts are harness guardrails, not an OS/process/network sandbox.


def run_child(command, directory, log, timeout, environment=None, compile_step=False):
    with log.open('xb') as output:
        process = subprocess.Popen(command, cwd=directory, env=environment,
            stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.STDOUT,
            start_new_session=True,
            preexec_fn=lambda: child_limits(180 if compile_step else 10,
                                           (64 if compile_step else 4) * 1024 * 1024))
        try:
            code = process.wait(timeout=timeout)
            timed_out = False
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
            code, timed_out = None, True
    with log.open('rb') as output:
        text = output.read(512 * 1024).decode('utf-8', errors='replace')
    return code, timed_out, text


def reproduced(name, kind, expected, code, timed_out, text):
    marker = 'probe_started=' + name + '\n'
    if timed_out or not text.startswith(marker):
        return False
    text = text[len(marker):]
    if kind in ('control', 'malformed_input_accepted', 'presence_not_validity', 'content_not_verification'):
        return code == 0 and text.strip() == expected
    if kind == 'incorrect_der_integer':
        # Correct DER INTEGER(128) is 02 02 00 80. Upstream uses the integer
        # value as the length and omits the positive sign byte. INTEGER(1) is
        # a passing control, not a defect: the do/while does emit its byte.
        return code == 0 and text.strip() == expected
    return code not in (None, 0, 64, 70) and expected in text


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument('--source', type=Path, help='Existing pinned checkout; copied, never modified')
    inputs.add_argument('--fetch', action='store_true', help='Explicitly download only locked source files')
    parser.add_argument('--output', required=True, type=Path, help='Scratch parent OUTSIDE the repository')
    parser.add_argument('--cxx', default='clang++')
    args = parser.parse_args(argv)
    if os.name != 'posix':
        parser.error('Run under Linux/WSL or macOS; no Apple SDK is required for this audit')
    parent = args.output.resolve()
    if parent == ROOT or ROOT in parent.parents:
        parser.error('Audit outputs must stay outside the repository')
    parent.mkdir(parents=True, exist_ok=True)
    run = Path(tempfile.mkdtemp(prefix='zsign-audit-', dir=parent))
    run.chmod(0o700)
    print('Audit directory: ' + str(run), flush=True)
    lock = load_lock()
    source = run / 'source'
    source.mkdir(mode=0o700)
    snapshot(lock, source, args.source.absolute() if args.source is not None else None)
    shutil.copyfile(HERE / 'probe.cpp', run / 'probe.cpp')
    compiler = shutil.which(args.cxx)
    if compiler is None:
        raise ValueError('clang++ not found; this tool never installs packages')
    version = subprocess.check_output([compiler, '--version'], timeout=10, text=True).splitlines()[0]
    if 'clang' not in version.lower():
        raise ValueError('ASan/UBSan audit requires clang++')
    openssl_version = subprocess.check_output(['pkg-config', '--modversion', 'openssl'], timeout=10, text=True).strip()
    if not openssl_version.startswith('3.'):
        raise ValueError('Pinned upstream requires OpenSSL 3; record and audit the host package separately')
    flags = shlex.split(subprocess.check_output(['pkg-config', '--cflags', '--libs', 'openssl'], timeout=10, text=True))
    command = [compiler, '-std=c++11', '-O1', '-g', '-fno-omit-frame-pointer',
        '-fsanitize=address,undefined', '-fno-sanitize-recover=all',
        '-Wno-deprecated-declarations', '-I' + str(source / 'src'),
        '-I' + str(source / 'src/common'), str(run / 'probe.cpp')]
    if sys.platform.startswith('linux'):
        # Host-only: avoid randomized PIE placement colliding with the older
        # ASan runtime on WSL. No retries; a crash before main remains unexpected.
        command += ['-fno-pie', '-no-pie']
    command += [str(source / name) for name in COMPILE_SOURCES]
    command += flags + ['-pthread', '-o', str(run / 'probe')]
    report = {'schema': 1, 'commit': COMMIT, 'compiler': version, 'openssl': openssl_version,
        'host': {'system': platform.system(), 'release': platform.release(), 'machine': platform.machine()},
        'compile_command': command,
        'source_lock_sha256': hashlib.sha256((HERE / 'source-lock.json').read_bytes()).hexdigest(),
        'probe_sha256': hashlib.sha256((run / 'probe.cpp').read_bytes()).hexdigest(),
        'runner_sha256': hashlib.sha256((HERE / 'audit.py').read_bytes()).hexdigest(),
        'production_eligible': False, 'full_verifier': 'absent', 'cases': []}
    code, timeout, _ = run_child(command, run, run / 'compile.log', 240, compile_step=True)
    report['compile'] = {'exit_code': code, 'timed_out': timeout}
    if code == 0 and not timeout:
        environment = dict(os.environ)
        # Upstream CMS extraction leaks: disable leak reporting here so it cannot
        # mask the content/signature controls. This is NOT leak-free evidence.
        environment['ASAN_OPTIONS'] = 'detect_leaks=0:abort_on_error=1:symbolize=1'
        environment['UBSAN_OPTIONS'] = 'halt_on_error=1:print_stacktrace=1'
        for name, kind, expected in CASES:
            log = run / (name + '.log')
            code, timeout, text = run_child([str(run / 'probe'), name], run, log, 15, environment)
            matched = reproduced(name, kind, expected, code, timeout, text)
            report['cases'].append({'name': name, 'kind': kind, 'reproduced': matched,
                'exit_code': code, 'timed_out': timeout, 'log': log.name,
                'log_sha256': hashlib.sha256(log.read_bytes()).hexdigest()})
            print(name + ': ' + ('reproduced' if matched else 'UNEXPECTED'), flush=True)
    (run / 'report.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    complete = len(report['cases']) == len(CASES) and all(case['reproduced'] for case in report['cases'])
    print('Known blockers reproduced; backend remains blocked.' if complete else 'Audit incomplete/unexpected; inspect logs.')
    return 0 if complete else 1


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print('Audit failed: ' + str(error), file=sys.stderr)
        sys.exit(1)
