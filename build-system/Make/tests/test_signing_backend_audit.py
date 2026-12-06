"""Host-audit harness regressions; no upstream code, compiler or user IPA runs.

Orchestration is mocked. POSIX filesystem/process tests run separately in WSL.
These tests do not approve a signer, Apple trust or an iOS backend.
"""

import copy
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('signing_backend_audit', ROOT / 'tools/signing_backend_audit/audit.py')
audit = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(audit)


def fixture_entry(name, data):
    blob = b'blob ' + str(len(data)).encode('ascii') + b'\0' + data
    return {'path': name, 'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest(),
            'git_blob': hashlib.sha1(blob).hexdigest()}


class SigningBackendAuditTests(unittest.TestCase):
    def setUp(self):
        parent = Path(os.environ['LOCALAPPDATA']) / 'Temp/opencode' if os.name == 'nt' else None
        self.scratch = tempfile.TemporaryDirectory(dir=parent, prefix='signing-audit-tests-')
        self.addCleanup(self.scratch.cleanup)
        self.output = Path(self.scratch.name)
        self.lock = audit.load_lock()

    def load(self, lock):
        path = self.output / 'lock.json'
        path.write_text(json.dumps(lock), encoding='utf-8')
        return audit.load_lock(path)

    def test_manifest_identity_sizes_and_compile_subset_are_pinned(self):
        self.assertEqual(self.lock['commit'], '9299685bab7ef99827e06e5dfda93af747386590')
        self.assertEqual(len(self.lock['files']), 30)
        self.assertEqual(sum(entry['bytes'] for entry in self.lock['files']), 447_926)
        self.assertEqual(hashlib.sha256((audit.HERE / 'source-lock.json').read_bytes()).hexdigest(),
                         'abc99f5c8ca95de635618516275e1553c702b78139f1cee04335bf71e5e0b0ff')
        self.assertEqual(audit.COMPILE_SOURCES, (
            'src/archo.cpp', 'src/signing.cpp', 'src/openssl.cpp', 'src/common/json.cpp',
            'src/common/fs.cpp', 'src/common/log.cpp', 'src/common/sha.cpp', 'src/common/util.cpp',
        ))
        self.assertNotIn('src/zsign.cpp', audit.COMPILE_SOURCES)
        self.assertNotIn('src/bundle.cpp', audit.COMPILE_SOURCES)

    def test_lock_rejects_identity_drift_missing_units_and_duplicates(self):
        for field, value in [('schema', 2), ('repository', 'https://example.invalid'), ('commit', 'main')]:
            lock = copy.deepcopy(self.lock)
            lock[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.load(lock)
        for name in ('src/archo.cpp', 'LICENSE'):
            lock = copy.deepcopy(self.lock)
            lock['files'] = [entry for entry in lock['files'] if entry['path'] != name]
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.load(lock)
        lock = copy.deepcopy(self.lock)
        lock['files'].append(copy.deepcopy(lock['files'][0]))
        with self.assertRaises(ValueError):
            self.load(lock)

    def test_lock_rejects_unsafe_noncanonical_paths(self):
        for name in ('', '/LICENSE', '../LICENSE', 'src/../LICENSE', './LICENSE', 'src//file',
                     'src/./file', 'src/file/', 'C:/LICENSE', 'src\\file', 'src/file\0',
                     'src/file\n', 'src/na\u00efve', 'https://example.invalid/a'):
            lock = copy.deepcopy(self.lock)
            lock['files'].append(dict(lock['files'][0], path=name))
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.load(lock)

    def test_lock_rejects_invalid_sizes_digests_and_total_budget(self):
        for length in (False, True, 0, -1, 1.5, '1', 1_048_577):
            lock = copy.deepcopy(self.lock)
            lock['files'][0]['bytes'] = length
            with self.subTest(length=length), self.assertRaises(ValueError):
                self.load(lock)
        for field, length in [('sha256', 64), ('git_blob', 40)]:
            for value in ('', 'a' * (length - 1), 'g' * length, 'A' * length):
                lock = copy.deepcopy(self.lock)
                lock['files'][0][field] = value
                with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                    self.load(lock)
        lock = copy.deepcopy(self.lock)
        for entry in lock['files'][:3]:
            entry['bytes'] = 1_048_576
        with self.assertRaisesRegex(ValueError, 'oversized'):
            self.load(lock)

    def test_independent_sha256_git_blob_and_exact_length_all_must_match(self):
        data = b'nonsecret synthetic source\n'
        entry = fixture_entry('src/control.cpp', data)
        audit.verify_bytes(entry, data)
        for changed in (data[:-1], data + b'\n', data.replace(b'source', b'SOURCE')):
            with self.subTest(data=changed), self.assertRaises(ValueError):
                audit.verify_bytes(entry, changed)
        for field in ('sha256', 'git_blob', 'bytes'):
            changed = dict(entry)
            changed[field] = 1 if field == 'bytes' else '0' * len(entry[field])
            with self.subTest(field=field), self.assertRaises(ValueError):
                audit.verify_bytes(changed, data)

    def test_fetch_is_explicit_bounded_and_locked_without_upstream_scripts(self):
        data = b'synthetic source\n'
        entry = fixture_entry('src/control.cpp', data)
        response = mock.MagicMock()
        response.__enter__.return_value = response
        response.read.return_value = data
        opener = mock.Mock(return_value=response)
        destination = self.output / 'snapshot'
        audit.snapshot({'files': [entry]}, destination, opener=opener)
        opener.assert_called_once_with(
            'https://raw.githubusercontent.com/zhlynn/zsign/' + audit.COMMIT + '/src/control.cpp', timeout=60)
        response.read.assert_called_once_with(len(data) + 1)
        self.assertEqual((destination / entry['path']).read_bytes(), data)
        response.read.return_value = data + b'x'
        bad_destination = self.output / 'bad'
        with self.assertRaises(ValueError):
            audit.snapshot({'files': [entry]}, bad_destination, opener=opener)
        self.assertFalse(bad_destination.exists())

    def test_local_snapshot_verifies_copies_without_network_or_source_mutation(self):
        data = b'synthetic source\n'
        entry = fixture_entry('src/control.cpp', data)
        source = self.output / 'upstream'
        (source / 'src').mkdir(parents=True)
        (source / entry['path']).write_bytes(data)
        destination = self.output / 'snapshot'
        opener = mock.Mock(side_effect=AssertionError('No network for --source'))
        audit.snapshot({'files': [entry]}, destination, source=source, opener=opener)
        opener.assert_not_called()
        self.assertEqual((source / entry['path']).read_bytes(), data)
        self.assertEqual((destination / entry['path']).read_bytes(), data)
        with self.assertRaises(FileExistsError):
            audit.snapshot({'files': [entry]}, destination, source=source, opener=opener)
        if os.name == 'posix':
            self.assertEqual(stat.S_IMODE((destination / entry['path']).stat().st_mode), 0o600)
            self.assertEqual(stat.S_IMODE((destination / 'src').stat().st_mode), 0o700)

    @unittest.skipUnless(os.name == 'posix', 'Real POSIX link/special-file checks run in WSL')
    def test_local_source_rejects_root_ancestor_final_and_dangling_links_and_fifo(self):
        source = self.output / 'source'
        source.mkdir()
        data = b'synthetic\n'
        entry = fixture_entry('src/a.cpp', data)
        real = self.output / 'real'
        real.mkdir()
        (real / 'a.cpp').write_bytes(data)
        link_root = self.output / 'link-root'
        link_root.symlink_to(source, target_is_directory=True)
        with self.assertRaises(ValueError):
            audit.read_source(link_root, entry)
        (source / 'src').symlink_to(real, target_is_directory=True)
        with self.assertRaises(ValueError):
            audit.read_source(source, entry)
        (source / 'src').unlink()
        (source / 'src').mkdir()
        target = source / entry['path']
        for link in (real / 'a.cpp', real / 'missing'):
            target.symlink_to(link)
            with self.assertRaises(ValueError):
                audit.read_source(source, entry)
            target.unlink()
        os.mkfifo(target)
        with self.assertRaises(ValueError):
            audit.read_source(source, entry)

    def test_control_byte_oracle_preserves_array_order_utf8_and_boolean(self):
        self.assertEqual(audit.narrow_control(),
                         'b038300c0c07656e61626c65640101ff30190c0667726f757073300f0c067365636f6e640c056669727374'
                         '300d0c046e616d650c05636166c3a9')
        with self.assertRaises(ValueError):
            audit.tlv(0x0c, b'x' * 128)
        self.assertEqual(audit.tlv(0x0c, b'x' * 127)[:2], b'\x0c\x7f')
        by_name = {name: (kind, expected) for name, kind, expected in audit.CASES}
        self.assertEqual(len(by_name), 14)
        self.assertEqual(by_name['der-integer-one'], ('control', '020101'))
        self.assertEqual(by_name['der-integer-128'], ('incorrect_der_integer', '02818080'))
        self.assertNotEqual(by_name['der-integer-128'][1], '02020080')

    def test_oracles_do_not_count_timeout_premain_crash_wrong_case_or_setup_error(self):
        for name, kind, expected in audit.CASES:
            marker = 'probe_started=' + name + '\n'
            with self.subTest(name=name):
                self.assertFalse(audit.reproduced(name, kind, expected, -11, False, ''))
                self.assertFalse(audit.reproduced(name, kind, expected, -11, False, expected))
                self.assertFalse(audit.reproduced(name, kind, expected, -11, False, 'probe_started=other\n' + expected))
                self.assertFalse(audit.reproduced(name, kind, expected, None, True, marker + expected))
                self.assertFalse(audit.reproduced(name, kind, expected, 70, False, marker + expected))
                self.assertFalse(audit.reproduced(name, kind, expected, 64, False, marker + expected))

    def test_zero_exit_oracles_require_exact_output_not_only_success_exit(self):
        for name, kind, expected in audit.CASES:
            if kind not in ('control', 'malformed_input_accepted', 'presence_not_validity',
                            'content_not_verification', 'incorrect_der_integer'):
                continue
            marker = 'probe_started=' + name + '\n'
            with self.subTest(name=name):
                self.assertTrue(audit.reproduced(name, kind, expected, 0, False, marker + expected + '\n'))
                self.assertFalse(audit.reproduced(name, kind, expected, 1, False, marker + expected))
                self.assertFalse(audit.reproduced(name, kind, expected, 0, False, marker + ''))
                self.assertFalse(audit.reproduced(name, kind, expected, 0, False, marker + expected + '\nunexpected'))
                self.assertFalse(audit.reproduced(name, kind, expected, 0, False, marker + 'unexpected\n' + expected))

    def test_crash_oracles_require_nonzero_exit_and_the_expected_diagnostic(self):
        for name, kind, expected in audit.CASES:
            if kind not in ('undefined_behavior', 'process_abort', 'out_of_bounds_read'):
                continue
            marker = 'probe_started=' + name + '\n'
            with self.subTest(name=name):
                self.assertTrue(audit.reproduced(name, kind, expected, -6, False, marker + expected))
                self.assertFalse(audit.reproduced(name, kind, expected, 0, False, marker + expected))
                self.assertFalse(audit.reproduced(name, kind, expected, -11, False, marker + 'unrelated error'))

    def main_mocked(self, failure=None, compile_failure=False, host='linux'):
        def run_child(command, directory, log, timeout, environment=None, compile_step=False):
            if compile_step:
                log.write_bytes(b'synthetic compile log\n')
                (directory / 'probe').write_bytes(b'synthetic executable, not invoked\n')
                return (1 if compile_failure else 0), False, ''
            name = command[1]
            kind, expected = next((kind, expected) for case, kind, expected in audit.CASES if case == name)
            code = -6 if kind in ('undefined_behavior', 'process_abort', 'out_of_bounds_read') else 0
            text = 'probe_started=' + name + '\n' + expected + '\n'
            if name == failure:
                code, text = -11, ''
            log.write_text(text, encoding='utf-8')
            return code, False, text

        with mock.patch.object(audit, 'os', SimpleNamespace(name='posix', environ=os.environ)), \
                mock.patch.object(audit.sys, 'platform', host), \
                mock.patch.object(audit.shutil, 'which', return_value='/usr/bin/clang++'), \
                mock.patch.object(audit.subprocess, 'check_output', side_effect=[
                    'synthetic clang version\n', '3.0.2\n', '-lssl -lcrypto\n']), \
                mock.patch.object(audit, 'snapshot') as snapshot, \
                mock.patch.object(audit, 'run_child', side_effect=run_child) as child, \
                mock.patch('sys.stdout', new_callable=io.StringIO):
            code = audit.main(['--source', str(self.output / 'offline'), '--output', str(self.output)])
        runs = list(self.output.glob('zsign-audit-*'))
        self.assertEqual(len(runs), 1)
        run = runs[0]
        report = json.loads((run / 'report.json').read_text(encoding='utf-8'))
        snapshot.assert_called_once()
        self.assertEqual(snapshot.call_args.args[2], (self.output / 'offline').absolute())
        return code, run, report, child

    def test_orchestration_records_exact_provenance_and_never_approves_production(self):
        code, run, report, child = self.main_mocked()
        self.assertEqual(code, 0)
        self.assertIs(report['production_eligible'], False)
        self.assertEqual(report['full_verifier'], 'absent')
        self.assertEqual(child.call_count, 15)
        self.assertEqual([case['name'] for case in report['cases']], [case[0] for case in audit.CASES])
        self.assertTrue(all(case['reproduced'] for case in report['cases']))
        for field, path in [('source_lock_sha256', audit.HERE / 'source-lock.json'),
                            ('runner_sha256', audit.HERE / 'audit.py'), ('probe_sha256', run / 'probe.cpp')]:
            self.assertEqual(report[field], hashlib.sha256(path.read_bytes()).hexdigest())
        for case in report['cases']:
            self.assertEqual(case['log_sha256'], hashlib.sha256((run / case['log']).read_bytes()).hexdigest())
        command = report['compile_command']
        self.assertEqual(command, child.call_args_list[0].args[0])
        self.assertIn('-fsanitize=address,undefined', command)
        self.assertIn('-fno-sanitize-recover=all', command)
        self.assertIn('-fno-pie', command)
        self.assertIn('-no-pie', command)
        self.assertNotIn(str(run / 'source/src/zsign.cpp'), command)
        self.assertNotIn(str(run / 'source/src/bundle.cpp'), command)
        for call in child.call_args_list[1:]:
            self.assertEqual(call.args[3], 15)
            self.assertIn('detect_leaks=0', call.args[4]['ASAN_OPTIONS'])
            self.assertIn('halt_on_error=1', call.args[4]['UBSAN_OPTIONS'])

    def test_mac_compile_does_not_receive_linux_pie_flags(self):
        _, _, report, _ = self.main_mocked(host='darwin')
        self.assertNotIn('-fno-pie', report['compile_command'])
        self.assertNotIn('-no-pie', report['compile_command'])

    def test_unexpected_case_has_nonzero_result_no_retry_and_keeps_all_logs(self):
        code, _, report, child = self.main_mocked(failure='macho-control')
        self.assertEqual(code, 1)
        self.assertEqual(child.call_count, 15)
        self.assertEqual(len(report['cases']), 14)
        self.assertEqual(sum(case['reproduced'] for case in report['cases']), 13)
        self.assertIs(report['production_eligible'], False)

    def test_compile_failure_never_runs_probes_and_returns_incomplete(self):
        code, _, report, child = self.main_mocked(compile_failure=True)
        self.assertEqual(code, 1)
        child.assert_called_once()
        self.assertEqual(report['cases'], [])
        self.assertEqual(report['compile'], {'exit_code': 1, 'timed_out': False})

    def test_repo_output_is_rejected_before_directory_creation_fetch_or_compile(self):
        with mock.patch.object(audit, 'os', SimpleNamespace(name='posix', environ=os.environ)), \
                mock.patch.object(audit, 'snapshot') as snapshot, \
                mock.patch.object(audit, 'run_child') as child, mock.patch.object(audit.tempfile, 'mkdtemp') as create, \
                mock.patch('sys.stderr', new_callable=io.StringIO):
            for path in (ROOT, ROOT / 'scratch-never-created'):
                with self.subTest(path=path), self.assertRaises(SystemExit):
                    audit.main(['--fetch', '--output', str(path)])
        snapshot.assert_not_called()
        child.assert_not_called()
        create.assert_not_called()

    def test_child_orchestration_is_stdin_closed_no_shell_and_timeout_kills_group(self):
        process = mock.Mock(pid=1234)
        process.wait.side_effect = [subprocess.TimeoutExpired(['synthetic'], 1), -9]
        with mock.patch.object(audit.signal, 'SIGKILL', 9, create=True), \
                mock.patch.object(audit.subprocess, 'Popen', return_value=process) as popen, \
                mock.patch.object(audit.os, 'killpg', create=True) as killpg:
            result = audit.run_child(['synthetic', 'a path with spaces'], self.output, self.output / 'child.log', 1)
        self.assertEqual(result, (None, True, ''))
        self.assertEqual(popen.call_args.args[0], ['synthetic', 'a path with spaces'])
        self.assertEqual(popen.call_args.kwargs['stdin'], subprocess.DEVNULL)
        self.assertTrue(popen.call_args.kwargs['start_new_session'])
        self.assertNotIn('shell', popen.call_args.kwargs)
        killpg.assert_called_once_with(1234, 9)

    def test_cpu_core_file_limits_do_not_claim_memory_or_network_isolation(self):
        resource = mock.Mock(RLIMIT_CORE=1, RLIMIT_CPU=2, RLIMIT_FSIZE=3)
        with mock.patch.dict(sys.modules, {'resource': resource}):
            audit.child_limits(10, 4 * 1024 * 1024)
        self.assertEqual(resource.setrlimit.call_args_list, [
            mock.call(1, (0, 0)), mock.call(2, (10, 10)), mock.call(3, (4 * 1024 * 1024, 4 * 1024 * 1024)),
        ])


if __name__ == '__main__':
    unittest.main()
