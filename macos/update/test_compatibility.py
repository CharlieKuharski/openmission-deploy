import unittest
from unittest.mock import patch

from compatibility import verified_sources


class CompatibilityTests(unittest.TestCase):
    @patch("compatibility.verify")
    @patch("compatibility.subprocess.check_output", return_value="v0.1.10\nv0.1.9\nv0.1.8-1\nv0.1.3\nv0.1.2\nv0.1.9\nv0.1.4-rc.1\n")
    def test_only_eligible_releases(self, fetch, verify):
        self.assertEqual(verified_sources("0.1.3", "0.1.10", "api"), ["0.1.3", "0.1.9"])
        self.assertEqual(verify.call_count, 2)
        verify.side_effect = RuntimeError("rollback failed")
        with self.assertRaisesRegex(RuntimeError, "rollback failed"):
            verified_sources("0.1.3", "0.1.10", "api")

    def test_launcher_required(self):
        self.assertEqual(verified_sources(None, "0.1.10", "api"), [])
