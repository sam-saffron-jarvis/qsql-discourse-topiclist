#!/usr/bin/env python3
"""Cross-check Phase 1 raw evidence and write a compact, per-query inventory.

Usage: python3 summarize-phase1.py artifacts/results/all > QUERY-INVENTORY.md
The lossless chronological trace (including SQL and stacks) remains in JSONL.
"""
import collections
import hashlib
import json
import statistics
import sys
from pathlib import Path

path = Path(sys.argv[1] if len(sys.argv) > 1 else "artifacts/results/all")


def read(name):
    return json.loads((path / name).read_text())


def read_lines(name):
    return [json.loads(line) for line in (path / name).read_text().splitlines()]


def frame_info(event):
    # The generic route helpers can be useful in the raw stack but are not the
    # issuer of an application data query. Retain the first relevant app frame.
    frames = event["caller"]
    generic = {"lib/discourse_redis.rb", "lib/db.rb", "lib/mini_sql_multisite_connection.rb"}
    return next((frame for frame in frames if frame["file"] not in generic), frames[0] if frames else None)


def frame_label(frame):
    return f'{frame["file"]}:{frame["line"]} `{frame["method"]}`' if frame else "unattributed (see raw trace)"


def owner_for(event, name):
    """Attribute the triggering extension even if a core preloader emits SQL."""
    sql = event["sql"]
    if sql.strip() == ";":
        return "background connection verify"
    if 'JOIN "ai_summaries"' in sql:
        return "core TopicQuery + AI/Voting"
    if name.startswith("DiscourseSolved::"):
        return "discourse-solved"
    if name.startswith("DiscourseTopicVoting::"):
        return "discourse-topic-voting"
    if name == "TopicCustomField Pluck" and "TopicEventStartsAt" in sql:
        return "discourse-events (core preloader)"
    return next((f["component"] for f in event["caller"] if f["component"] != "core"), "core")


def print_sql_inventory(rows):
    for page in ("P1", "P2"):
        samples = [row for row in rows if row["page"] == page]
        statement_groups = collections.defaultdict(lambda: {"count": 0, "ns": 0, "sql": set()})
        by_owner = collections.defaultdict(lambda: {"count": 0, "ns": 0})
        no_ar = 0
        background = 0
        for sample in samples:
            for pg in sample["pg"]:
                ar_index = pg["ar_event_index"]
                ar = sample["ar"][ar_index] if ar_index is not None else None
                frame = frame_info(pg) or (frame_info(ar) if ar else None)
                name = (ar.get("name") or "Unnamed AR") if ar else f'raw PG ({pg["method"]})'
                owner = owner_for(pg, name)
                if pg["thread"] == sample["rack_thread"]:
                    no_ar += ar is None
                else:
                    background += 1
                    assert owner == "background connection verify"
                key = (owner, name, frame_label(frame))
                elapsed = pg["duration_ns"] + pg["result_wait_ns"]
                statement_groups[key]["count"] += 1
                statement_groups[key]["ns"] += elapsed
                statement_groups[key]["sql"].add(pg["sql"] or "(missing SQL — see pg kind/name in raw trace)")
                by_owner[owner]["count"] += 1
                by_owner[owner]["ns"] += elapsed
        n = len(samples)
        print(f"## {page}: {n} instrumented requests\n")
        print("| Triggering code or preload owner | Physical PG executions/request (mean) | Driver ms/request (mean) |")
        print("| --- | ---: | ---: |")
        for owner, totals in sorted(by_owner.items(), key=lambda item: -item[1]["count"]):
            print(f'| {owner} | {totals["count"] / n:.2f} | {totals["ns"] / n / 1e6:.3f} |')
        print(f"\n{no_ar} request SQL calls across this page's capture did not occur inside an uncached AR SQL event (MiniSql). There were also {background} off-thread connection verification calls (`;`), retained in the trace and identified separately above.\n")
        print("| Execution label | Issuing frame | Calls/request (mean) | Driver ms/request (mean) | Exact SQL variants |")
        print("| --- | --- | ---: | ---: | ---: |")
        for (_, name, label), group in sorted(statement_groups.items(), key=lambda item: (-item[1]["count"], item[0])):
            label = label.replace("|", "\\|")
            name = name.replace("|", "\\|")
            print(f'| {name} | {label} | {group["count"] / n:.2f} | {group["ns"] / n / 1e6:.3f} | {len(group["sql"])} |')
        print()


run = read("run.json")
timed = read_lines("timed-rounds.jsonl")
trace = read_lines("sql-requests.jsonl")
assert run["rails_env"] == "production" and run["yjit_enabled"] and run["eager_load"]
assert run["prepared_statements_effective"] is False
assert run["rounds"] >= 15 and run["requests_per_page_per_round"] >= 100 and run["warmups_per_page"] >= 200
assert collections.Counter(row["page"] for row in timed) == {"P1": run["rounds"], "P2": run["rounds"]}
assert all(len(row["request_ns"]) == run["requests_per_page_per_round"] for row in timed)
assert all((row["position"] == 1) == ((row["page"] == "P1") == (row["round"] % 2 == 1)) for row in timed)
assert collections.Counter(row["page"] for row in trace) == {"P1": run["inventory_repeats_per_page"], "P2": run["inventory_repeats_per_page"]}
assert all(pg["sql"] and pg["caller"] and pg["error_class"] is None for row in trace for pg in row["pg"])
assert all(pg["kind"] in ("execute", "execute_prepared") for row in trace for pg in row["pg"])
assert all(read(f"{stage}-environment.json")["completed"] for stage in ("smoke", "warmup", "timed", "sql_split", "sql", "cache", "verify_after"))
assert read("verification.json") == read("verification-after.json")
assert all(sum(e["thread"] == row["rack_thread"] for e in row["pg"]) == {"P1": 61, "P2": 60}[row["page"]] for row in trace)
assert all(sum(bool(e["cached"]) for e in row["ar"]) == {"P1": 5, "P2": 4}[row["page"]] for row in trace)
for page, summary in read("timed-summary.json").items():
    rows = [row for row in timed if row["page"] == page]
    samples = sorted(ns for row in rows for ns in row["request_ns"])
    assert len(samples) == summary["requests"]
    assert statistics.median(samples) / 1e6 == summary["median_ms"]
    assert samples[(len(samples) * 9 + 9) // 10 - 1] / 1e6 == summary["p90_ms"]
    assert sum(row["gc_stat_delta"]["total_allocated_objects"] for row in rows) / len(samples) == summary["allocated_objects_per_request"]
    assert sum(row["gc_stat_delta"]["count"] for row in rows) * 1000 / len(samples) == summary["gc_per_1000_requests"]

print("# Warm `/latest.json` SQL inventory — Phase 1\n")
print("The complete ordered physical PG and logical AR records are in [`sql-requests.jsonl`](artifacts/results/all/sql-requests.jsonl). Each record includes the full statement, elapsed time, and up to six in-project caller frames. The table groups statements by call site and counts distinct SQL strings there, not unbound query shapes. Ownership follows the triggering plugin in the stack or the registered preload/SQL shape; issuing frames remain visible. Counts are physical driver executions and times are client-side; request-local AR cache events are tracked separately in the raw trace. The same statement emitted from two call sites can appear twice.\n")
print_sql_inventory(trace)
print("## Response byte fingerprints\n")
for page in ("P1", "P2"):
    before = (path / f"{page}.json").read_bytes()
    after = (path / f"{page}-after.json").read_bytes()
    print(f"- {page}: {len(before)} bytes, SHA-256 `{hashlib.sha256(before).hexdigest()}`; before/after byte-identical: **{'yes' if before == after else 'no'}**.")
