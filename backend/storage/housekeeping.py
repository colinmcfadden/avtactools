"""The storage's own upkeep in the API (docs/STORAGE.md §2.4): with a bucket, the VM's cache kept under its size every hour.

The kinds sweep their own files (``documents.files``, ``maplayers.files``) and uploads (``maplayers.jobs``).
"""

from __future__ import annotations

import threading
import time

import storage

EVERY_S = 3600


def start(app):
    """Keep the cache under ``STORAGE_CACHE_GB``, hourly; a no-op without a bucket."""
    if not storage.in_bucket():
        return None

    def run():
        while True:
            time.sleep(EVERY_S)
            try:
                gone = storage.cache().evict()
                if gone:
                    app.logger.info('storage: %d cached file(s) let go to keep the cache to its size', gone)
            except Exception:  # noqa: BLE001 - tried again in an hour
                app.logger.exception('storage: keeping the cache to its size failed')

    thread = threading.Thread(target=run, name='storage-cache', daemon=True)
    thread.start()
    return thread
