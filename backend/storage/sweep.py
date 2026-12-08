"""The daily sweep of a kind's files that nothing names (docs/STORAGE.md §5).

Each kind says which hashes its live records and pack items name. The sweep lists what is kept, and takes each file older than
``min_age_s`` whose hash is not named: on this machine it is deleted, in the bucket moved to ``trash/`` for 30 days. A half-written
file on this machine (``.incoming-…``) an hour old goes too.

**It holds back** when it would take more than half of what is kept (from 20 files up) or more than 1,000 files in one run. A database
pointed at the wrong bucket, or one restored empty, names nothing, and would otherwise empty the bucket. It says why, in the log and on
the admin's Storage page, and takes nothing.

What each run saw is kept for the admin's Storage page (``last``): one process, as the API runs one worker (AGENTS.md §9).
"""

from __future__ import annotations

import logging
import threading
import time

log = logging.getLogger(__name__)

MIN_AGE_S = 3600
HOLD_BACK_SHARE = 0.5
HOLD_BACK_FROM = 20
HOLD_BACK_COUNT = 1000

_last = {}
_lock = threading.Lock()


def last() -> dict:
    with _lock:
        return {kind: dict(report) for kind, report in _last.items()}


def run(kind: str, store, named: set, digest_of, min_age_s=MIN_AGE_S, now=None) -> int:
    """Take what nothing names from ``store`` (a ``storage`` blobs of ``kind``); how many went. ``digest_of(name)`` is the hash a
    kept file's name stands for (None for a name that is not a kept file's)."""
    now = time.time() if now is None else now
    listed = list(store.list())
    kept = [(n, s, m) for n, s, m in listed if not n.startswith('.')]
    stray = [n for n, _s, m in listed if n.startswith('.incoming-') and now - m >= 3600]
    unnamed = [n for n, _s, m in kept if now - m >= min_age_s and digest_of(n) not in named]
    report = {'when': now, 'where': store.where, 'files': len(kept), 'bytes': sum(s for _n, s, _m in kept), 'taken': 0,
              'held_back': None}
    if len(unnamed) > HOLD_BACK_COUNT or (len(kept) >= HOLD_BACK_FROM and len(unnamed) > HOLD_BACK_SHARE * len(kept)):
        report['held_back'] = (f'{len(unnamed)} of {len(kept)} files would have gone: nothing was taken. Check that this server '
                               'reads its own database and its own bucket.')
        log.warning('storage: the %s sweep held back: %s', kind, report['held_back'])
    else:
        for name in unnamed:
            try:
                if store.delete(name):
                    report['taken'] += 1
            except Exception:  # noqa: BLE001 - one file that will not go does not stop the rest
                log.exception('storage: the %s sweep could not take %s', kind, name)
        for name in stray:
            remove = getattr(store, 'remove_stray', None)
            if remove and remove(name):
                report['taken'] += 1
    with _lock:
        _last[kind] = report
    return report['taken']


def forget():
    """For tests."""
    with _lock:
        _last.clear()
