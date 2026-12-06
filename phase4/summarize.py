#!/usr/bin/env python3
"""Summarize measured Phase 4 rolls and the separate SQL capture."""
import json
import math
import statistics
import sys
from pathlib import Path

ARMS = ["ar", "phase3-native", "native-prepared", "native-unprepared"]


def jsonl(path):
    with path.open() as source:
        return [json.loads(line) for line in source]


def dist(values, scale=1):
    return (statistics.median(values) / scale, sorted(values)[math.ceil(len(values) * 0.90) - 1] / scale)


def summary(root):
    config = json.loads((root / "run.json").read_text())
    assert json.loads((root / "success.json").read_text())["passed"]
    timings = jsonl(root / "timed-rounds.jsonl")
    split_summary = json.loads((root / "time-split-summary.json").read_text())
    assert split_summary["passed"]
    split_summary = next(iter(split_summary["by_user"].values()))
    print(config["transport"], root)
    if config["rtt_calibration"]:
        calibration = config["rtt_calibration"]["samples_ns"]
        direct, proxy = (calibration[key] for key in ("direct", "proxy"))
        for key, examples in (("direct", direct), ("proxy", proxy), ("paired added", [b - a for a, b in zip(direct, proxy)])):
            median, p90 = dist(examples, 1e6)
            print(f"RTT {key}: {median:.4f} / {p90:.4f} ms")
    print("| Page | Arm | Median ms | p90 ms | Round medians ms | Trips | Statements | Objects/request | GC/1k | PG ms | Outside PG ms |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    assert set(row["round"] for row in timings) == set(range(1, 9))
    for page in ("P1", "P2"):
        for arm in ARMS:
            rounds = [row for row in timings if (row["page"], row["variant"]) == (page, arm)]
            assert len(rounds) == 8 and all(len(row["request_ns"]) == 100 for row in rounds)
            assert sorted(row["position_on_page"] for row in rounds) == [1, 1, 2, 2, 3, 3, 4, 4]
            median, p90 = dist([ns for row in rounds for ns in row["request_ns"]], 1e6)
            round_medians = [statistics.median(row["request_ns"]) / 1e6 for row in rounds]
            def gc_delta(key):
                return sum(row["gc_after"][key] - row["gc_before"][key] for row in rounds)
            objects = gc_delta("total_allocated_objects") / 800
            gc = gc_delta("count") / 800 * 1000
            split = split_summary[page][arm]
            assert split["requests"] == 10
            trips, statements, pg, other = (split[key]["median"] for key in ("round_trips", "statements", "pg_wall_ns", "outside_pg_ns"))
            print(f"| {page} | {arm} | {median:.2f} | {p90:.2f} | {min(round_medians):.2f}–{max(round_medians):.2f} | {trips:g} | {statements:g} | {objects:,.0f} | {gc:.2f} | {pg / 1e6:.2f} | {other / 1e6:.2f} |")
    for name in ("warmup", "timed"):
        env = json.loads((root / f"{name}-environment.json").read_text())
        for key in ("loadavg", "cpu_max", "cpu_stat", "memory_max"):
            print(name, key, *(env[part].get(key) for part in ("before", "after")))


for argument in sys.argv[1:]:
    summary(Path(argument))
