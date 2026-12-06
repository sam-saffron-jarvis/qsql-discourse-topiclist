#!/usr/bin/env python3
"""Verify the Phase 4 saved gates without touching the fixture."""
import hashlib
import json
from collections import Counter
from pathlib import Path

ROOT = Path("artifacts/phase4")
ARMS = ["ar", "phase3-native", "native-prepared", "native-unprepared"]


def runs(name, count):
    ids = [line.rsplit("/", 1)[1] for line in (ROOT / f"{name}.log").read_text().splitlines()
           if "artifacts: " in line]
    assert len(ids) == count, ids
    for id_ in ids:
        run = ROOT / id_
        assert read(run / "success.json")["passed"]
        yield run


def read(path):
    return json.loads(path.read_text())


def parity(run, stage, users):
    result = read(run / stage / "checks.json")
    assert result["passed"] and len(result["users"]) == users
    for pages in result["users"].values():
        assert set(pages) == {"P1", "P2"}
        for page in pages.values():
            assert set(page) == set(ARMS)
            baseline = page["ar"]["sha256"]
            for arm, check in page.items():
                body = run / stage / check["file"]
                if body.exists():
                    assert hashlib.sha256(body.read_bytes()).hexdigest() == baseline
                assert check["sha256"] == baseline
                assert check["status"] == 200 and len(check["topic_ids"]) == 30
                assert arm == "ar" or check["byte_equal"] and check["diff_exit_status"] == 0
    print(f"{run.name}/{stage}: {users * 2 * 3} byte matches")


check = read(ROOT / "qsql-check.json")
latest = {row["name"] for row in check if row["name"].split("[")[0] == "TopicListData::TopicsQueries::Latest"}
assert Counter(row["status"] for row in check) == {"ok": 355}
assert len(latest) == 288
print(f"qsql check: {len(check)} OK; {len(latest)} unique Latest statements")
for run in runs("parity", 1):
    parity(run, "parity", users=3)
for run in runs("zero-sql", 1):
    gate = read(run / "zero-sql-summary.json")
    assert gate["passed"]
    summaries = [(arm, stats) for pages in gate["by_user"].values()
                 for page in pages.values() for arm, stats in page.items()]
    total = sum(stats["requests"] for _, stats in summaries)
    native = [stats for arm, stats in summaries if arm != "ar"]
    native_count = sum(stats["requests"] for stats in native)
    assert total == 54 and native_count == 36
    assert all(stats[key]["max"] == 0 for stats in native for key in ("ar", "mini", "instantiations"))
    assert all(stats["statements"]["min"] == stats["statements"]["max"] for stats in native)
    statements = sum(stats["statements"]["min"] * stats["requests"] for stats in native)
    trace = run / "zero-sql-requests.jsonl"
    if trace.exists():
        rows = [json.loads(line) for line in trace.read_text().splitlines()]
        assert len(rows) == total and all(not row["errors"] for row in rows)
        assert statements == sum(row["statements"] for row in rows if row["variant"] != "ar")
    print(f"zero SQL: {native_count} native of {total} requests, {statements} labeled executions")
for run in runs("regressions", 3):
    evidence = read(run / "regression.json")
    assert evidence["passed"]
    for page, baseline in evidence["responses"]["ar"].items():
        for arm in ("native-prepared", "native-unprepared"):
            response = evidence["responses"][arm][page]
            assert response["sha256"] == baseline["sha256"]
            assert response["status"] == 200
    print(f"{run.name}: 4 matches")
for mode in ("unix", "tcp"):
    for run in runs(mode, 1):
        parity(run, "parity", users=1)
        parity(run, "parity-after", users=1)
        assert read(run / "time-split-summary.json")["passed"]
print("All saved gate evidence passed")
