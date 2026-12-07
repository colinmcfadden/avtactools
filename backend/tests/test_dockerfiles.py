"""Dockerfiles as Coolify will see them.

Coolify rewrites a Dockerfile before building it: after every line that starts
with FROM — matched in any case — it inserts ARG lines for the app's settings.
A Python import at the start of a line inside a multi-line RUN therefore gets
ARG lines spliced into the middle of the command, and the build fails with
"unknown instruction". That broke the LiDAR build service's first deploy.
"""

import re
import unittest
from pathlib import Path

BACKEND = Path(__file__).resolve().parents[1]
DOCKERFILES = sorted(BACKEND.rglob("Dockerfile"))


class CoolifyRewriteTests(unittest.TestCase):
    def test_there_are_dockerfiles_to_check(self):
        self.assertTrue(DOCKERFILES)

    def test_only_real_from_instructions_start_with_from(self):
        """A FROM instruction is uppercase and not inside a continued command."""
        for dockerfile in DOCKERFILES:
            continued = False
            for number, line in enumerate(dockerfile.read_text().splitlines(), 1):
                starts_with_from = re.match(r"\s*from\b", line, re.IGNORECASE)
                if starts_with_from:
                    with self.subTest(file=str(dockerfile.relative_to(BACKEND)), line=number):
                        self.assertFalse(continued, f"line {number} continues a command but "
                                                    f"starts with FROM: {line.strip()!r}")
                        self.assertTrue(line.lstrip().startswith("FROM"),
                                        f"line {number} starts with {line.split()[0]!r}")
                stripped = line.rstrip()
                if not stripped.lstrip().startswith("#"):
                    continued = stripped.endswith("\\")


class GeoidGridTests(unittest.TestCase):
    """The grids are downloaded with pyproj alone, ahead of requirements.txt, so it must be the version requirements.txt pins:
    pip would otherwise put another over it, and the grids would be checked against a pyproj the image does not run."""

    def test_the_dockerfile_installs_the_pinned_pyproj(self):
        dockerfile = (BACKEND / "Dockerfile").read_text()
        requirements = (BACKEND / "requirements.txt").read_text()
        arg = re.search(r"^ARG PYPROJ_VERSION=(\S+)$", dockerfile, re.MULTILINE)
        pin = re.search(r"^pyproj==(\S+)$", requirements, re.MULTILINE | re.IGNORECASE)
        self.assertIsNotNone(arg, "backend/Dockerfile has no ARG PYPROJ_VERSION")
        self.assertIsNotNone(pin, "requirements.txt pins no pyproj")
        self.assertEqual(arg.group(1), pin.group(1))

    def test_the_grids_are_downloaded_before_requirements_txt(self):
        dockerfile = (BACKEND / "Dockerfile").read_text()
        self.assertLess(dockerfile.index("RUN python geoid_grids.py\n"), dockerfile.index("COPY requirements.txt"))
        self.assertIn("python geoid_grids.py --check", dockerfile)


if __name__ == "__main__":
    unittest.main()
