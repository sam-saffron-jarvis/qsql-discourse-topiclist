#!/usr/bin/env python3
"""Verify that a completed Phase 2 run matches its raw evidence and print report tables."""
import collections
import hashlib
import json
import math
from pathlib import Path
import statistics
import sys

path = Path(sys.argv[1])


def read(name):
    return json.loads((path / name).read_text())


def lines(name):
    with (path / name).open() as file:
        return [json.loads(line) for line in file]


run = read("run.json")
assert run["mode"] == "all" and run["rails_env"] == "production" and run["yjit_enabled"]
assert run["ar_prepared_statements_effective"] is False
assert run["warmups_per_variant_per_page"] >= 200
assert run["rounds"] >= 15 and run["requests_per_variant_per_page_per_round"] >= 100
users = ("qsql_viewer", "qsql_steward", "qsql_newcomer")
pages = ("P1", "P2")
variants = ("ar", "prepared", "unprepared")
names = {"ar": "Active Record + MiniSql", "prepared": "qsql prepared", "unprepared": "qsql `prepare: false`"}

print("### Parity per role")
for phase in ("parity", "parity-pre-timed", "parity-after"):
    root = path / phase
    assert all(not diff.stat().st_size for diff in root.glob("*.diff"))
    assert len(list(root.glob("*.diff"))) == 18
    for user in users:
        category_ids = []
        topic_ids = []
        for page in pages:
            bodies = [(root / f"{user}-{page}-{mode}.json").read_bytes() for mode in variants]
            assert bodies[0] == bodies[1] == bodies[2]
            topics = json.loads(bodies[0])["topic_list"]["topics"]
            ids = {topic["id"] for topic in topics}
            assert len(topics) == len(ids) == 30
            topic_ids.append(ids)
            restricted = sum(topic["category_id"] in run["restricted_category_ids"] for topic in topics)
            category_ids.append(restricted)
            if phase == "parity":
                print(f"{user} {page}: {len(bodies[0])} bytes, {restricted} restricted, {hashlib.sha256(bodies[0]).hexdigest()}")
        assert not topic_ids[0] & topic_ids[1]
        assert (sum(category_ids) == 0) == (user == "qsql_newcomer")

sql_report = read("sql-summary.json")
redis_report = read("redis-summary.json")
assert sql_report["passed"] and not sql_report["violations"]
assert redis_report["passed"] and all(r["equal"] and not r["differences"] for r in redis_report["comparisons"])

# Verify the real caller from the stored stack even when the initial summary
# points at the tracing wrapper itself. Compare actual read-key fingerprints.
redis_rows = collections.defaultdict(dict)
for row in lines("redis-requests.jsonl"):
    reads = collections.Counter()
    for event in row["events"]:
        caller = next(frame for frame in event["caller"] if frame["file"] not in (
            "lib/discourse_redis.rb", "lib/cache.rb", "plugins/discourse-qsql-bench/phase2/redis_proof.rb"
        ))
        where = caller["method"]
        if caller["file"] == "plugins/discourse-qsql-bench/phase2/plugin_data.rb" and where == "Phase2::PluginData::FlagCache#all_flags":
            where = "PostActionTypeView#all_flags"
        for command, fingerprint in zip(event["commands"], event["read_key_fingerprints"], strict=True):
            assert fingerprint and len(fingerprint) == 64
            reads[command, where, fingerprint] += 1
    assert reads
    redis_rows[row["username"], row["page"], row["repeat"]][row["variant"]] = reads
assert len(redis_rows) * 2 == len(redis_report["comparisons"])
assert all(r["ar"] == r["prepared"] == r["unprepared"] for r in redis_rows.values())

sql_count = collections.defaultdict(set)
background = collections.Counter()
qsql_labels = collections.Counter()
for row in lines("sql-requests.jsonl"):
    user, page, mode = (row[key] for key in ("username", "page", "variant"))
    key = (user, page, mode)
    pg = [event for event in row["pg"] if not event["background_semicolon"]]
    sql_count[key].add(len(pg))
    background[key] += len(row["pg"]) - len(pg)
    assert all(event["sql"].strip() == ";" and event["thread"] != row["rack_thread"] for event in row["pg"] if event["background_semicolon"])
    if mode == "ar":
        assert row["ar"] and row["mini_sql"]
    else:
        assert not row["ar"] and not row["mini_sql"]
        assert all(event["source"] == "qsql" and event["label"].startswith("Phase2::") and
                   event["sql"].startswith(f'/* {event["label"]} */ ') and
                   event["kind"] == ("execute_prepared" if mode == "prepared" else "execute") for event in pg)
        qsql_labels.update(event["label"] for event in pg)
print(f"\n{sum(qsql_labels.values())} warm labelled qsql executions; {len(qsql_labels)} labels; {sum(background.values())} background connection checks")
print("\n### Physical statements per request\n")
for user in users:
    for page in pages:
        print(user, page, *(sorted(sql_count[user, page, mode]) for mode in variants))

print("\n### Redis reads per request\n")
for user in users:
    for page in pages:
        r = redis_report["by_user"][user][page]["ar"]
        counts = collections.defaultdict(float)
        for e in r["commands"]:
            counts[e["command"]] += e["count"] / r["requests"]
        print(user, page, dict(counts))

print("\n### Timed request results\n")
print("| Page | Path | Median | p90 | Round median min–max (spread) | Objects/request | GC/1k | SQL |")
print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |")
raw_timed = lines("timed-rounds.jsonl")
assert len(raw_timed) == 6 * run["rounds"]
assert all(len(r["request_ns"]) == run["requests_per_variant_per_page_per_round"] for r in raw_timed)
for index, order in enumerate(run["timed_order"], 1):
    assert [[row["page"], row["variant"]] for row in raw_timed if row["round"] == index] == order
summary = read("timed-summary.json")["by_page"]
for page in pages:
    for mode in variants:
        s = summary[page][mode]
        rounds = [r for r in raw_timed if (r["page"], r["variant"]) == (page, mode)]
        assert len(rounds) == run["rounds"]
        assert sorted(collections.Counter(r["position_on_page"] for r in rounds).values()) == [5, 5, 5]
        times = sorted(t for r in rounds for t in r["request_ns"])
        assert s["median_ms"] == statistics.median(times) / 1e6
        assert s["p90_ms"] == times[math.ceil(len(times) * .9) - 1] / 1e6
        assert s["allocated_objects_per_request"] == sum(r["gc_stat_delta"]["total_allocated_objects"] for r in rounds) / len(times)
        assert s["gc_per_1000_requests"] == sum(r["gc_stat_delta"]["count"] for r in rounds) * 1000.0 / len(times)
        physical = "/".join(map(str, sorted(sql_count[users[0], page, mode])))
        print(f"| {page} | {names[mode]} | {s['median_ms']:.2f} | {s['p90_ms']:.2f} | {s['round_median_min_ms']:.2f}–{s['round_median_max_ms']:.2f} ({s['round_median_spread_ms']:.2f}) | {s['allocated_objects_per_request']:,.0f} | {s['gc_per_1000_requests']:.2f} | {physical} |")

print("\n### Instrumented time split (all medians in ms)\n")
print("| Page | Path | Data access (PG + app) | PG only | Serialization + JSON | Other | Instrumented total |")
print("| --- | --- | ---: | ---: | ---: | ---: | ---: |")
raw_split = lines("time-split-requests.jsonl")
fields = ("pg_wall_ns", "data_excluding_pg_ns", "serialization_excluding_pg_ns", "rest_excluding_pg_ns")
assert all(sum(row[k] for k in fields) == row["request_ns"] for row in raw_split)
split_count_outliers = [
    (row["page"], row["variant"], row["repeat"], row["pg_executions"])
    for row in raw_split if row["pg_executions"] not in sql_count[users[0], row["page"], row["variant"]]
]
# Counts come from the full inventory; the time-only observer has no SQL text.
assert all(mode == "ar" for _, mode, _, _ in split_count_outliers)

for page in pages:
    for mode in variants:
        rows = [r for r in raw_split if (r["page"], r["variant"]) == (page, mode)]
        combined = statistics.median(row[fields[0]] + row[fields[1]] for row in rows) / 1e6
        medians = [combined, *(statistics.median(r[k] for r in rows) / 1e6 for k in (fields[0], *fields[2:], "request_ns"))]
        print(f"| {page} | {names[mode]} | " + " | ".join(f"{v:.2f}" for v in medians) + " |")

print(f"\nTime-split count outliers retained (page, path, repeat, calls): {split_count_outliers}")
print("\n### Mini load before → after\n")
for file in sorted(path.glob("*-environment.json")):
    stage = json.loads(file.read_text())
    assert stage["completed"]
    assert stage["before"]["cpu_max"] == stage["after"]["cpu_max"] == "600000 100000"
    load = [" / ".join(stage[k]["loadavg"].split()[:3]) for k in ("before", "after")]
    print(f"| {file.name.split('-environment')[0]} | {load[0]} → {load[1]} |")
