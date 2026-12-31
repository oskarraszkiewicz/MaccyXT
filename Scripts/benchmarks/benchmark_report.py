#!/usr/bin/env python3
"""Extract synthetic XCTest metrics and compare like-for-like benchmark runs."""

import argparse
import json
import math
from pathlib import Path

MARKER = "MACCY_BENCHMARK "


def validate_records(records):
    if not isinstance(records, list) or not records:
        raise ValueError("No benchmark records found, check that PerformanceTests ran")
    keys = set()
    for record in records:
        if not isinstance(record, dict):
            raise ValueError("Benchmark record must be an object")
        if not isinstance(record.get("name"), str) or not record["name"]:
            raise ValueError("Benchmark name must be nonempty")
        if type(record.get("scale")) is not int or record["scale"] < 0:
            raise ValueError("Invalid benchmark scale")
        if type(record.get("samples")) is not int or record["samples"] < 1:
            raise ValueError("Benchmark has no samples")
        key = (record["name"], record["scale"])
        if key in keys:
            raise ValueError("Duplicate benchmark: {} at scale {}".format(*key))
        values = [record.get(k) for k in ("min_ms", "p50_ms", "p95_ms", "max_ms")]
        if any(type(v) not in (int, float) or not math.isfinite(v) or v < 0 for v in values):
            raise ValueError("Invalid timing")
        if values != sorted(values):
            raise ValueError("Inconsistent timing percentiles")
        keys.add(key)
    return records


def parse_log(text):
    records = [json.loads(line.split(MARKER, 1)[1])
               for line in text.splitlines() if MARKER in line]
    return validate_records(records)


def compare(current, baseline):
    previous = {(r["name"], r["scale"]): r for r in baseline}
    rows = []
    for record in current:
        old = previous.get((record["name"], record["scale"]))
        if old is None:
            continue
        old_time = old["p50_ms"]
        rows.append({
            "name": record["name"], "scale": record["scale"],
            "before_p50_ms": old_time, "after_p50_ms": record["p50_ms"],
            "change_percent": (record["p50_ms"] / old_time - 1) * 100 if old_time > 0 else None,
        })
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--compare", type=Path)
    args = parser.parse_args()
    try:
        records = parse_log(args.log.read_text())
        result = {"benchmarks": records}
        if args.compare:
            baseline = validate_records(json.loads(args.compare.read_text())["benchmarks"])
            result["comparison"] = compare(records, baseline)
            if not result["comparison"]:
                raise ValueError("No matching baseline benchmarks")
        args.output.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, "Benchmark report error: {}\n".format(error))


if __name__ == "__main__":
    main()
