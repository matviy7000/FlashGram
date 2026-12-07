"""Static guards only: no download, Swift compiler or Apple decompressor is run.

Run: python3 -m unittest discover -s build-system/Make/tests -v
The patch is also checked against the checksum-verified upstream archive separately.
"""

import ast
from pathlib import Path
import re
import unittest

from test_whisper_build_recipe import rule_attributes


ROOT = Path(__file__).resolve().parents[3]
PATCH = ROOT / 'third-party/zipfoundation/bounded-apple-decompression.patch'


def validate_hunks(text):
    """Catch malformed unified diffs before Bazel tries to fetch/apply them."""
    lines = text.splitlines()
    if not lines or lines[:2] != [
        '--- a/Sources/ZIPFoundation/Data+Compression.swift',
        '+++ b/Sources/ZIPFoundation/Data+Compression.swift',
    ]:
        raise ValueError('Unexpected patch target')
    cursor = 2
    hunks = 0
    while cursor < len(lines):
        match = re.fullmatch(r'@@ -(\d+),(\d+) \+(\d+),(\d+) @@', lines[cursor])
        if match is None:
            raise ValueError('Malformed hunk header')
        old_count, new_count = int(match[2]), int(match[4])
        cursor += 1
        old_seen = new_seen = 0
        while cursor < len(lines) and not lines[cursor].startswith('@@ '):
            line = lines[cursor]
            if not line or line[0] not in ' +-':
                raise ValueError('Malformed hunk line')
            old_seen += line[0] in ' -'
            new_seen += line[0] in ' +'
            cursor += 1
        if (old_seen, new_seen) != (old_count, new_count):
            raise ValueError('Hunk counts disagree with contents')
        hunks += 1
    if not hunks:
        raise ValueError('Missing hunks')
    return hunks


class ZIPFoundationBuildRecipeTests(unittest.TestCase):
    def test_archive_is_pinned_and_patch_is_wired(self):
        archive = rule_attributes(ROOT / 'MODULE.bazel', 'http_archive', 'gg_zipfoundation')
        expected = {
            'urls': ['https://codeload.github.com/weichsel/ZIPFoundation/tar.gz/22787ffb59de99e5dc1fbfe80b19c97a904ad48d'],
            'sha256': 'ba757a26a7a7cdad2729e0f19b24aace24f7a06264fed0ba69afb6bb1e1091c3',
            'type': 'tar.gz',
            'strip_prefix': 'ZIPFoundation-22787ffb59de99e5dc1fbfe80b19c97a904ad48d',
            'build_file': '//third-party/zipfoundation:zipfoundation.BUILD',
            'patches': ['//third-party/zipfoundation:bounded-apple-decompression.patch'],
            'patch_args': ['-p1'],
        }
        for key, value in expected.items():
            with self.subTest(attribute=key):
                self.assertEqual(ast.literal_eval(archive[key]), value)

    def test_patch_and_recipe_are_exported(self):
        tree = ast.parse((ROOT / 'third-party/zipfoundation/BUILD').read_text(encoding='utf-8'))
        calls = [node.value for node in tree.body if isinstance(node, ast.Expr)
                 and isinstance(node.value, ast.Call) and isinstance(node.value.func, ast.Name)
                 and node.value.func.id == 'exports_files']
        self.assertEqual(len(calls), 1)
        self.assertCountEqual(ast.literal_eval(calls[0].args[0]),
            ['zipfoundation.BUILD', 'bounded-apple-decompression.patch'])

    def test_patch_hunk_counts_match(self):
        self.assertEqual(validate_hunks(PATCH.read_text(encoding='utf-8')), 2)

    def test_hunk_validator_rejects_mismatched_counts(self):
        text = re.sub(
            r'^(@@ -\d+,\d+ \+\d+,)(\d+)( @@)$',
            lambda match: f'{match[1]}{int(match[2]) + 1}{match[3]}',
            PATCH.read_text(encoding='utf-8'),
            count=1,
            flags=re.MULTILINE,
        )
        with self.assertRaisesRegex(ValueError, 'Hunk counts'):
            validate_hunks(text)

    def test_real_swift_dependency_is_used_by_app_and_core_regressions(self):
        recipe = rule_attributes(ROOT / 'third-party/zipfoundation/zipfoundation.BUILD', 'swift_library', 'ZIPFoundation')
        self.assertEqual(ast.literal_eval(recipe['module_name']), 'ZIPFoundation')
        self.assertEqual(ast.literal_eval(recipe['srcs'].args[0]), ['Sources/ZIPFoundation/*.swift'])
        path = ROOT / 'FlashGram/Features/SigningManager/BUILD'
        for function, name in [('swift_library', 'GGSigningManager'), ('swift_test', 'GGSigningCoreTests')]:
            with self.subTest(target=name):
                target = rule_attributes(path, function, name)
                self.assertIn('@gg_zipfoundation//:ZIPFoundation', ast.literal_eval(target['deps']))
        suite = rule_attributes(ROOT / 'Tests/AllTests/BUILD', 'test_suite', 'AllTests')
        self.assertIn('//FlashGram/Features/SigningManager:GGSigningCoreTests', ast.literal_eval(suite['tests']))


if __name__ == '__main__':
    unittest.main()
