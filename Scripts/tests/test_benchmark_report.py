import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from Scripts.benchmarks.benchmark_report import MARKER, compare, parse_log, validate_records


class BenchmarkReportTests(unittest.TestCase):
    def record(self, **changes):
        record = dict(name="search.exact", scale=10000, samples=7,
                      min_ms=1, p50_ms=2, p95_ms=3, max_ms=4)
        record.update(changes)
        return record

    def log(self, record):
        return "unrelated runner output\n" + MARKER + json.dumps(record)

    def test_extracts_metrics_without_runner_noise(self):
        self.assertEqual(parse_log(self.log(self.record())), [self.record()])

    def test_missing_duplicate_and_malformed_records_fail(self):
        for log in ["no metrics", MARKER + "{", self.log(self.record()) + "\n" + self.log(self.record())]:
            with self.subTest(log=log), self.assertRaises(ValueError):
                parse_log(log)

    def test_invalid_measurements_fail(self):
        for changes in [dict(samples=0), dict(scale=-1), dict(p50_ms=float("nan")),
                        dict(min_ms=-1), dict(p50_ms=10), dict(name="")]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                parse_log(self.log(self.record(**changes)))

    def test_invalid_types_and_missing_fields_fail_cleanly(self):
        invalid = [[], "not an object", dict(name=[]), self.record(scale=True),
                   self.record(samples=True), self.record(p50_ms=True), self.record(scale=[])]
        record = self.record()
        del record["p95_ms"]
        invalid.append(record)
        for record in invalid:
            with self.subTest(record=record), self.assertRaises(ValueError):
                parse_log(self.log(record))

    def test_baseline_records_are_validated_too(self):
        for records in [None, {}, [], [self.record(p50_ms=float("inf"))],
                        [self.record(), self.record()]]:
            with self.subTest(records=records), self.assertRaises(ValueError):
                validate_records(records)

    def test_cli_compares_valid_runs_and_rejects_invalid_baseline(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            log, baseline, output = (root / name for name in ["run.log", "baseline.json", "report.json"])
            log.write_text(self.log(self.record(p50_ms=1)))
            baseline.write_text(json.dumps({"benchmarks": [self.record()]}))
            arguments = [sys.executable, str(Path(__file__).resolve().parents[1] / "benchmarks/benchmark_report.py"),
                         str(log), "--output", str(output), "--compare", str(baseline)]
            result = subprocess.run(arguments, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(output.read_text())["comparison"][0]["change_percent"], -50)
            output.unlink()
            baseline.write_text(json.dumps({"benchmarks": [self.record(p50_ms=float("nan"))]}))
            result = subprocess.run(arguments, capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Benchmark report error:", result.stderr)
            self.assertFalse(output.exists())

    def test_comparison_matches_names_and_scales(self):
        result = compare([self.record(p50_ms=1)], [self.record(), self.record(scale=500)])
        self.assertEqual(len(result), 1)
        self.assertEqual(result[0]["change_percent"], -50)

    def test_zero_baseline_is_not_divided_by_zero(self):
        self.assertIsNone(compare([self.record()], [self.record(p50_ms=0)])[0]["change_percent"])


if __name__ == "__main__":
    unittest.main()
