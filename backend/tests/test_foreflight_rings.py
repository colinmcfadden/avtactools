"""
The server's simple-ring check (mask_rings.is_simple, which every ring of the threat KMZ is kept to) against
contracts/fixtures/foreflight/rings.json, which the web's port (feature/foreflight/simpleRing.js) writes: the
ForeFlight content pack's rings and the server's are judged alike.
"""

import json
from pathlib import Path

from mask_rings import is_simple

FIXTURE = Path(__file__).resolve().parents[2] / 'contracts' / 'fixtures' / 'foreflight' / 'rings.json'


def test_the_server_judges_each_ring_as_the_web_does():
    cases = json.loads(FIXTURE.read_text(encoding='utf-8'))['cases']
    assert cases
    for case in cases:
        assert is_simple(case['ring']) == case['simple'], case['name']
