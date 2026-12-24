"""PROJ's geoid grids for the image (backend/Dockerfile), downloaded where pyproj reads them, and checked.

Without the grids PROJ passes heights through unchanged and reports success, and the 3D terrain sits about 30 m off the point
clouds (AGENTS.md §13), so the build fails rather than ship without them.

``pyproj sync`` fetches each file with ``urlretrieve``, which has no timeout: a connection that stalls (on Coolify, twice on
2026-12-07, a TLS handshake that was never answered while the VM fetched the same files in under a second) waits out the
kernel's retransmissions, ``tcp_retries2`` = 15, about 924 s, and the whole build fails at the 16th minute. So every socket here
gives up after 60 s, and the sync is run again: a second run downloads only the files not yet there.

    python geoid_grids.py           download, then check
    python geoid_grids.py --check   check only (after the rest of requirements.txt is installed over pyproj)
"""

import socket
import sys
import time

from pyproj import Transformer, datadir
from pyproj.__main__ import main as pyproj_main

# The contiguous US, as the LiDAR build image syncs, so both pick the same NAVD88 -> ellipsoid transformation and agree.
BBOX = "-125,24,-66,50"
ATTEMPTS = 5
TIMEOUT_S = 60


def sync():
    # --target-directory is load-bearing: --system-directory downloads somewhere pyproj never reads, and the check then fails
    # at 0 m. "--bbox=" because argparse would read a bare -125,... as an option and refuse it.
    sys.argv = ["pyproj", "sync", f"--bbox={BBOX}", "--target-directory", datadir.get_data_dir()]
    pyproj_main()


def separation_m():
    """The NAVD88 -> WGS84 ellipsoid separation in north Georgia: about -30 m with the grids, 0 without."""
    transformer = Transformer.from_crs("EPSG:4326+5703", "EPSG:4979", always_xy=True)
    return transformer.transform(-84.08, 34.78, 0.0)[2]


def check():
    separation = separation_m()
    if abs(separation) <= 1:
        sys.exit(f"geoid grids missing: separation {separation} m")
    print(f"geoid grids OK: separation {separation:.2f} m", flush=True)


def download():
    # urllib reads the default when it opens each connection, so this covers every one pyproj makes.
    socket.setdefaulttimeout(TIMEOUT_S)
    for attempt in range(1, ATTEMPTS + 1):
        try:
            sync()
            return
        except Exception as error:  # noqa: BLE001 — a timeout, a reset, a bad checksum: each is worth another try
            if attempt == ATTEMPTS:
                raise
            print(f"geoid grids: attempt {attempt} of {ATTEMPTS} failed ({error!r}); trying again", flush=True)
            time.sleep(10 * attempt)


if __name__ == "__main__":
    if "--check" not in sys.argv[1:]:
        download()
    check()
