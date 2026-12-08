"""The VM's cache of objects the API reads itself (docs/STORAGE.md §2.4): documents' PDFs and text, survey photos and PDFs.

Never the only copy: a write goes to the bucket first and here after, so deleting the folder loses nothing. Filled on a read that
misses, each file written whole under a temporary name and renamed into place. When the folder passes its size, the files read longest
ago go first, down to 90% of it; one read in the last ``FRESH_S`` is never taken, as it may still be being sent. A read touches the
file's time (at most once a minute), which is what "read longest ago" goes by.
"""

from __future__ import annotations

import os
import tempfile
import threading
import time

FRESH_S = 600
TOUCH_EVERY_S = 60
EVICT_TO = 0.9


class DiskCache:
    def __init__(self, root: str, max_bytes: int):
        self.root = os.path.abspath(root)
        self.max_bytes = max(int(max_bytes), 0)
        self._lock = threading.Lock()
        self._bytes = None          # what the folder holds, once counted

    def path_for(self, key: str) -> str:
        if not key or key.startswith('/') or '..' in key.split('/') or '\\' in key:
            raise ValueError('not a cache key')
        return os.path.join(self.root, *key.split('/'))

    def get(self, key: str) -> str | None:
        """The cached file's path, its time touched; None when it is not here."""
        path = self.path_for(key)
        try:
            when = os.path.getmtime(path)
        except OSError:
            return None
        now = time.time()
        if now - when > TOUCH_EVERY_S:
            try:
                os.utime(path, (now, now))
            except OSError:
                pass
        return path

    def temporary(self, key: str) -> str:
        """A path beside where ``key`` goes, to write it under; ``keep`` moves it into place."""
        path = self.path_for(key)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fd, temporary = tempfile.mkstemp(dir=os.path.dirname(path), prefix='.incoming-')
        os.close(fd)
        return temporary

    def keep(self, key: str, temporary: str) -> str:
        path = self.path_for(key)
        size = os.path.getsize(temporary)
        os.replace(temporary, path)
        with self._lock:
            if self._bytes is not None:
                self._bytes += size
            over = self._bytes is None or self._bytes > self.max_bytes
        if over:
            self.evict()
        return path

    def put_bytes(self, key: str, data: bytes) -> str:
        temporary = self.temporary(key)
        try:
            with open(temporary, 'wb') as out:
                out.write(data)
        except BaseException:
            _unlink(temporary)
            raise
        return self.keep(key, temporary)

    def drop(self, key: str) -> None:
        _unlink(self.path_for(key))

    def _files(self):
        for folder, _dirs, names in os.walk(self.root):
            for name in names:
                path = os.path.join(folder, name)
                try:
                    stat = os.stat(path)
                except OSError:
                    continue
                yield path, name, stat.st_size, stat.st_mtime

    def usage(self) -> int:
        with self._lock:
            if self._bytes is None:
                self._bytes = sum(size for _path, _name, size, _when in self._files())
            return self._bytes

    def evict(self, now: float | None = None) -> int:
        """Take the files read longest ago until the folder is under 90% of its size, and any half-written one an hour old; how many
        went."""
        now = time.time() if now is None else now
        with self._lock:
            files = list(self._files())
            total = sum(size for _path, _name, size, _when in files)
            gone = 0
            for path, name, size, when in sorted(files, key=lambda f: f[3]):
                if name.startswith('.incoming-') and now - when > 3600:
                    _unlink(path)
                    total -= size
                    gone += 1
            target = int(self.max_bytes * EVICT_TO)
            for path, name, size, when in sorted(files, key=lambda f: f[3]):
                if total <= target:
                    break
                if name.startswith('.incoming-') or now - when < FRESH_S:
                    continue
                if _unlink(path):
                    total -= size
                    gone += 1
            self._bytes = total
        return gone


def _unlink(path) -> bool:
    try:
        os.unlink(path)
        return True
    except OSError:
        return False
