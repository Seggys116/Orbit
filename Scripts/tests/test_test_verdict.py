import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import test_verdict

NOISE = "2026-12-25 10:11:08.155613+0000 Orbit[7579:25121] WebContent[22433] IOSurface creation failed."


def counts(*lines):
    with tempfile.NamedTemporaryFile("w", suffix=".log") as log:
        log.write("\n".join(lines) + "\n")
        log.flush()
        return test_verdict.log_events(log.name)[1]


class SplitResultTests(unittest.TestCase):
    def test_a_result_split_by_a_log_line_is_counted_once(self):
        self.assertEqual(
            counts(
                "Test Case '-[OrbitAppTests.DropTests test_aFileDroppedO" + NOISE,
                NOISE,
                "nThePage]' passed (2.743 seconds).",
                "Test Case '-[OrbitAppTests.DropTests test_other]' passed (0.1 seconds).",
            ),
            {"passed": 2, "failed": 0, "skipped": 0},
        )

    def test_a_split_failure_is_still_a_failure(self):
        self.assertEqual(
            counts("Test Case '-[OrbitAppTests.DropTests test_drop]' fai" + NOISE, "led (1.0 seconds)."),
            {"passed": 0, "failed": 1, "skipped": 0},
        )

    def test_a_result_that_never_finished_is_not_invented(self):
        self.assertEqual(
            counts(
                "Test Case '-[OrbitAppTests.DropTests test_crash" + NOISE,
                "Test Case '-[OrbitAppTests.DropTests test_next]' started.",
                "Test Case '-[OrbitAppTests.DropTests test_next]' passed (0.1 seconds).",
            ),
            {"passed": 1, "failed": 0, "skipped": 0},
        )


if __name__ == "__main__":
    unittest.main()
