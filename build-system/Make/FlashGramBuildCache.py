"""Leave working space on the GitHub runner while retaining recent Bazel results."""

import argparse
import os
import shutil
import stat
from pathlib import Path


GIB = 1024 ** 3


def prepare_cache(cache_dir, *, reserve, saving):
    if cache_dir.is_symlink():
        raise ValueError(f'Expected a Bazel cache directory, got a symlink: {cache_dir}')
    # Bazel 9 previously stored extracted repositories under this directory. Individual
    # file eviction could leave a repository present but incomplete. Remove the old tree
    # while retaining the downloaded, content-addressed archives used to rebuild it.
    repository_cache = cache_dir / 'repository-cache'
    if repository_cache.is_symlink():
        raise ValueError(f'Expected a repository cache directory, got a symlink: {repository_cache}')
    contents = repository_cache / 'contents'
    if contents.is_symlink():
        contents.unlink()
    elif contents.is_dir():
        for root, _, _ in os.walk(contents):
            directory = Path(root)
            mode = directory.stat().st_mode
            directory.chmod(mode | stat.S_IRWXU)
        shutil.rmtree(contents)
        print('Removed the legacy extracted-repository cache.')

    free = shutil.disk_usage(cache_dir.parent).free
    print(f'Runner disk before cache preparation: {free / GIB:.1f} GiB free.')
    if not cache_dir.is_dir() or (not saving and free >= reserve):
        return False

    files = []
    archive_size = 0
    for root, _, names in os.walk(cache_dir):
        for name in names:
            path = Path(root) / name
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode):
                continue
            # Budget for an uncompressed tar entry with headers and padding.
            entry_size = ((info.st_size + 511) // 512) * 512 + 2048
            archive_size += entry_size
            if path.relative_to(cache_dir).parts[0] in ('ac', 'cas', 'tmp', 'repository-cache'):
                reclaimable = info.st_blocks * 512 if info.st_nlink == 1 else 0
                files.append((info.st_mtime_ns, path, entry_size, reclaimable))

    def enough_space(available):
        return available >= reserve + (archive_size if saving else 0)

    removed = 0
    for _, path, entry_size, reclaimable in sorted(files):
        if enough_space(free):
            free = shutil.disk_usage(cache_dir.parent).free
            if enough_space(free):
                break
        # Bazel refreshes the mtime of cached actions and blobs as it reuses them.
        path.unlink()
        archive_size -= entry_size
        free += reclaimable
        removed += 1

    free = shutil.disk_usage(cache_dir.parent).free
    print(f'Runner disk after removing {removed} Bazel cache entries: {free / GIB:.1f} GiB free.')
    save = saving and removed < len(files) and enough_space(free)
    if saving and not save:
        print('Skipping the cache upload because no build cache fits in the available space.')
    return save


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cache_dir', type=Path)
    parser.add_argument('--save', action='store_true', help='Reserve space for the cache archive.')
    args = parser.parse_args()
    save = prepare_cache(args.cache_dir, reserve=(2 if args.save else 12) * GIB, saving=args.save)
    if args.save and (output := os.environ.get('GITHUB_OUTPUT')):
        with open(output, 'a', encoding='utf-8') as stream:
            print(f'save={str(save).lower()}', file=stream)
