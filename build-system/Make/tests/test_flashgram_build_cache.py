import os
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import FlashGramBuildCache as cache


class FlashGramBuildCacheTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.path = Path(work.name) / 'cache'
        (self.path / 'cas' / 'ab').mkdir(parents=True)
        self.old = self.path / 'cas' / 'ab' / 'old'
        self.recent = self.path / 'cas' / 'ab' / 'recent'
        for index, file in enumerate((self.old, self.recent), start=1):
            file.write_bytes(b'a' * 4096)
            os.utime(file, (index, index))

    def test_keeps_most_recent_results_when_archive_would_fill_disk(self):
        def disk_usage(_):
            return SimpleNamespace(free=13000 if self.old.exists() else 17000)

        with patch.object(cache.shutil, 'disk_usage', side_effect=disk_usage):
            self.assertTrue(cache.prepare_cache(self.path, reserve=8192, saving=True))

        self.assertFalse(self.old.exists())
        self.assertTrue(self.recent.exists())

    def test_keeps_the_restored_cache_when_compilation_has_room(self):
        with patch.object(cache.shutil, 'disk_usage', return_value=SimpleNamespace(free=30000)):
            cache.prepare_cache(self.path, reserve=8192, saving=False)

        self.assertTrue(self.old.exists())
        self.assertTrue(self.recent.exists())

    def test_discards_incomplete_extracted_repositories_without_losing_downloads(self):
        repositories = self.path / 'repository-cache'
        extracted = repositories / 'contents' / 'bazel_skylib' / 'rules'
        extracted.mkdir(parents=True)
        (extracted / 'common_settings.bzl').write_text('# BUILD file was evicted')
        extracted.chmod(0o555)
        download = repositories / 'content_addressable' / 'sha256' / 'hash' / 'file'
        download.parent.mkdir(parents=True)
        download.write_bytes(b'cached dependency archive')

        with patch.object(cache.shutil, 'disk_usage', return_value=SimpleNamespace(free=30000)):
            cache.prepare_cache(self.path, reserve=8192, saving=False)

        self.assertFalse((repositories / 'contents').exists())
        self.assertEqual(download.read_bytes(), b'cached dependency archive')
        self.assertTrue(self.old.exists())
        self.assertTrue(self.recent.exists())

    def test_skips_cache_upload_if_eviction_cannot_make_room(self):
        with patch.object(cache.shutil, 'disk_usage', return_value=SimpleNamespace(free=500)):
            self.assertFalse(cache.prepare_cache(self.path, reserve=8192, saving=True))
