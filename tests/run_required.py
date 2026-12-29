"""Run named CI suites after their platform or fetched inputs are available."""
import sys
import unittest
from pathlib import Path


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    suites = unittest.TestSuite()
    for name in sys.argv[1:]:
        suite = unittest.defaultTestLoader.loadTestsFromName(name)
        if not suite.countTestCases():
            sys.exit(f"No tests discovered for {name}")
        suites.addTests(suite)
    result = unittest.TextTestRunner(verbosity=2).run(suites)
    if not result.testsRun or result.skipped or not result.wasSuccessful():
        sys.exit("Required tests missing, skipped or failed")
