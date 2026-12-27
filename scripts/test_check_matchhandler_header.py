import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CHECK = os.path.join(HERE, "check_matchhandler_header.py")
VENDORED = os.path.join(HERE, "..", "include", "ktp_matchhandler.inc")


def run(vendored: str, upstream: str) -> subprocess.CompletedProcess:
    with tempfile.TemporaryDirectory() as d:
        a, b = os.path.join(d, "a.inc"), os.path.join(d, "b.inc")
        with open(a, "w", encoding="utf-8", newline="") as f:
            f.write(vendored)
        with open(b, "w", encoding="utf-8", newline="") as f:
            f.write(upstream)
        return subprocess.run([sys.executable, CHECK, a, b], capture_output=True, text=True)


class CheckMatchHandlerHeader(unittest.TestCase):
    def setUp(self):
        with open(VENDORED, encoding="utf-8") as f:
            self.base = f.read()

    def test_identical_passes(self):
        self.assertEqual(run(self.base, self.base).returncode, 0)

    def test_comment_and_whitespace_drift_passes(self):
        upstream = "/* new block\n comment */\n" + self.base.replace("\n", "\r\n") + "\n// trailing note\n"
        upstream = upstream.replace("forward ktp_match_end(", "forward  ktp_match_end(")
        self.assertEqual(run(self.base, upstream).returncode, 0)

    def test_changed_signature_fails(self):
        upstream = self.base.replace("team1Score, team2Score);", "team1Score, team2Score, winner);", 1)
        self.assertNotEqual(upstream, self.base)
        result = run(self.base, upstream)
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("winner", result.stdout)

    def test_added_forward_fails(self):
        upstream = self.base + "\nforward ktp_match_paused(const matchId[]);\n"
        self.assertEqual(run(self.base, upstream).returncode, 1)

    def test_empty_upstream_fails(self):
        # Two comment-only files are "equal"; a fetch that returned nothing must not pass.
        self.assertEqual(run("// vendored\n", "// nothing but a comment\n").returncode, 1)


if __name__ == "__main__":
    unittest.main()
