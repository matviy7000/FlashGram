"""Static guards for the pinned CPU-only Whisper Bazel recipe.

Run: python3 -m unittest discover -s build-system/Make/tests -v
No archive download, compiler, linker or inference is exercised by these tests.
"""

import ast
from pathlib import Path
import shlex
import unittest


ROOT = Path(__file__).resolve().parents[3]
RECIPE = ROOT / 'third-party/whisper/whisper.BUILD'

# v1.9.5 src/CMakeLists.txt and ggml/src/{,ggml-cpu/}CMakeLists.txt, with optional
# backends disabled. Keep loader helpers: ggml-backend-reg.cpp references them
# even when GGML_BACKEND_DL is not defined.
BASE_SOURCES = [
    'src/whisper.cpp',
    'ggml/src/ggml.c',
    'ggml/src/ggml.cpp',
    'ggml/src/ggml-alloc.c',
    'ggml/src/ggml-backend.cpp',
    'ggml/src/ggml-backend-meta.cpp',
    'ggml/src/ggml-backend-dl.cpp',
    'ggml/src/ggml-backend-reg.cpp',
    'ggml/src/ggml-opt.cpp',
    'ggml/src/ggml-threading.cpp',
    'ggml/src/ggml-quants.c',
    'ggml/src/gguf.cpp',
    'ggml/src/ggml-cpu/ggml-cpu.c',
    'ggml/src/ggml-cpu/ggml-cpu.cpp',
    'ggml/src/ggml-cpu/repack.cpp',
    'ggml/src/ggml-cpu/hbm.cpp',
    'ggml/src/ggml-cpu/quants.c',
    'ggml/src/ggml-cpu/traits.cpp',
    'ggml/src/ggml-cpu/amx/amx.cpp',
    'ggml/src/ggml-cpu/amx/mmq.cpp',
    'ggml/src/ggml-cpu/tiled/tiled.cpp',
    'ggml/src/ggml-cpu/tiled/tiled-kernel.cpp',
    'ggml/src/ggml-cpu/binary-ops.cpp',
    'ggml/src/ggml-cpu/unary-ops.cpp',
    'ggml/src/ggml-cpu/vec.cpp',
    'ggml/src/ggml-cpu/ops.cpp',
]


def rule_attributes(path, function, name):
    # This recipe uses the Python-compatible subset of Starlark. Parse it, never
    # execute it; comments cannot accidentally satisfy a missing source/define.
    matches = []
    for statement in ast.parse(path.read_text(encoding='utf-8')).body:
        if not isinstance(statement, ast.Expr) or not isinstance(statement.value, ast.Call):
            continue
        call = statement.value
        if not isinstance(call.func, ast.Name) or call.func.id != function:
            continue
        attributes = {keyword.arg: keyword.value for keyword in call.keywords}
        if 'name' in attributes and ast.literal_eval(attributes['name']) == name:
            matches.append(attributes)
    if len(matches) != 1:
        raise AssertionError(f'{path}: expected exactly one {function}(name={name!r})')
    return matches[0]


class WhisperBuildRecipeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.library = rule_attributes(RECIPE, 'objc_library', 'whisper')

    def test_archive_is_pinned_and_uses_the_recipe(self):
        archive = rule_attributes(ROOT / 'MODULE.bazel', 'http_archive', 'gg_whisper_cpp')
        expected = {
            'urls': ['https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/refs/tags/v1.9.5'],
            'sha256': 'ff1a9053feb509ff9d7729703355541ae9690073a6b1c40eb692c962e0dc1720',
            'type': 'tar.gz',
            'strip_prefix': 'whisper.cpp-1.9.5',
            'build_file': '//third-party/whisper:whisper.BUILD',
        }
        for key, value in expected.items():
            with self.subTest(attribute=key):
                self.assertEqual(ast.literal_eval(archive[key]), value)

    def test_base_sources_include_registry_and_loader_helpers(self):
        sources = self.library['srcs']
        self.assertIsInstance(sources, ast.BinOp)
        self.assertIsInstance(sources.op, ast.Add)
        self.assertCountEqual(ast.literal_eval(sources.left), BASE_SOURCES)

    def test_architecture_sources_use_target_cpu_not_host_features(self):
        setting = rule_attributes(RECIPE, 'config_setting', 'arm64')
        self.assertEqual(ast.literal_eval(setting['constraint_values']), ['@platforms//cpu:aarch64'])
        selector = self.library['srcs'].right
        self.assertIsInstance(selector, ast.Call)
        self.assertEqual(selector.func.id, 'select')
        self.assertEqual(len(selector.args), 1)
        self.assertEqual(ast.literal_eval(selector.args[0]), {
            ':arm64': ['ggml/src/ggml-cpu/arch/arm/quants.c', 'ggml/src/ggml-cpu/arch/arm/repack.cpp'],
            '//conditions:default': ['ggml/src/ggml-cpu/arch/x86/quants.c', 'ggml/src/ggml-cpu/arch/x86/repack.cpp'],
        })

    def assert_generated_header(self, name, output, contents):
        rule = rule_attributes(RECIPE, 'genrule', name)
        self.assertEqual(ast.literal_eval(rule['outs']), [output])
        self.assertEqual(shlex.split(ast.literal_eval(rule['cmd'])), ['printf', contents, '>', '$@'])

    def test_ggml_version_header_matches_the_pinned_archive(self):
        self.assert_generated_header('version_header', 'ggml-version.h',
            '#pragma once\\n#define GGML_VERSION "0.26.0"\\n#define GGML_COMMIT "d1be6fde"\\n')

    def test_whisper_version_header_supplies_cmake_definition(self):
        self.assert_generated_header('whisper_version_header', 'whisper-version.h',
            '#pragma once\\n#define WHISPER_VERSION "1.9.5"\\n')

    def test_generated_headers_are_declared_and_whisper_version_is_force_included(self):
        headers = self.library['hdrs']
        self.assertIsInstance(headers, ast.BinOp)
        self.assertIsInstance(headers.op, ast.Add)
        self.assertEqual(headers.left.func.id, 'glob')
        self.assertEqual(ast.literal_eval(headers.left.args[0]),
            ['include/*.h', 'src/**/*.h', 'ggml/include/*.h', 'ggml/src/**/*.h'])
        self.assertCountEqual(ast.literal_eval(headers.right), [':version_header', ':whisper_version_header'])
        self.assertEqual(ast.literal_eval(self.library['includes']),
            ['.', 'include', 'src', 'ggml/include', 'ggml/src', 'ggml/src/ggml-cpu'])
        self.assertEqual(ast.literal_eval(self.library['cxxopts']), ['-std=c++17', '-include', 'whisper-version.h'])

    def test_only_cpu_accelerate_is_enabled_without_native_isa_or_plugin_flags(self):
        self.assertCountEqual(ast.literal_eval(self.library['defines']), ['GGML_USE_CPU', 'GGML_USE_ACCELERATE'])
        self.assertEqual(ast.literal_eval(self.library['copts']), ['-O2'])
        self.assertEqual(ast.literal_eval(self.library['sdk_frameworks']), ['Accelerate'])

    def test_app_transcription_uses_telegram_without_linking_whisper(self):
        voice = ROOT / 'FlashGram/Features/Voice'
        transcription = rule_attributes(voice / 'BUILD', 'swift_library', 'GGVoiceTranscription')
        self.assertNotIn(':GGWhisperBridge', ast.literal_eval(transcription['deps']))
        self.assertNotIn('@gg_whisper_cpp//:whisper', (voice / 'BUILD').read_text())
        implementation = voice / 'Transcription/Sources/GGVoiceTranscription.swift'
        self.assertIn('context.engine.messages.transcribeAudio(messageId:', implementation.read_text())


if __name__ == '__main__':
    unittest.main()
