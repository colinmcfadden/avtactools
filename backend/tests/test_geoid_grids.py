"""geoid_grids.py, the image's download of PROJ's geoid grids: a failed sync is tried again, and the last failure fails the build."""

import socket
import unittest
from unittest import mock

import geoid_grids


class DownloadTests(unittest.TestCase):
    def setUp(self):
        before = socket.getdefaulttimeout()
        self.addCleanup(socket.setdefaulttimeout, before)
        sleep = mock.patch.object(geoid_grids.time, "sleep")
        self.sleeps = sleep.start()
        self.addCleanup(sleep.stop)

    def test_a_stalled_download_is_tried_again(self):
        calls = []

        def sync():
            calls.append(socket.getdefaulttimeout())
            if len(calls) < 3:
                raise TimeoutError(110, "Connection timed out")

        with mock.patch.object(geoid_grids, "sync", side_effect=sync):
            geoid_grids.download()
        self.assertEqual(calls, [geoid_grids.TIMEOUT_S] * 3)
        self.assertEqual(self.sleeps.call_count, 2)

    def test_the_last_failure_fails_the_build(self):
        with mock.patch.object(geoid_grids, "sync", side_effect=TimeoutError(110, "Connection timed out")) as sync:
            with self.assertRaises(TimeoutError):
                geoid_grids.download()
        self.assertEqual(sync.call_count, geoid_grids.ATTEMPTS)


class CheckTests(unittest.TestCase):
    def test_no_separation_fails_the_build(self):
        with mock.patch.object(geoid_grids, "separation_m", return_value=0.0):
            with self.assertRaises(SystemExit):
                geoid_grids.check()

    def test_a_separation_passes(self):
        with mock.patch.object(geoid_grids, "separation_m", return_value=-30.35):
            geoid_grids.check()


if __name__ == "__main__":
    unittest.main()
