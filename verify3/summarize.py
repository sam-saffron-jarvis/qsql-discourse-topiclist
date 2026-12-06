#!/usr/bin/env python3
"""Validate the independent full run and summarize its saved evidence."""
import argparse
from collections import Counter, defaultdict
from hashlib import sha256
import json
import math
from pathlib import Path
from statistics import median

PAGES = ("p1", "p2")
ARMS = ("ar", "frozen", "native", "unprepared")
NATIVE = ("native", "unprepared")
USERS = ("qsql_viewer", "qsql_steward", "qsql_newcomer")


def read(path, name):
    return json.loads((path / name).read_text())


def rows(path, name):
    return [json.loads(line) for line in (path / name).read_text().splitlines()]


def percentile(xs, fraction):
    return sorted(xs)[math.ceil(len(xs) * fraction) - 1]


def parity(run, stage, strict=True):
    checks = read(run, stage + ".json")
    bodies = {}
    for row in checks:
        body = (run / stage / row["file"]).read_bytes()
        assert len(body) == row["bytes"] and sha256(body).hexdigest() == row["sha256"]
        bodies[row["user"], row["page"], row["arm"]] = body
    comparisons = Counter()
    changes = []
    for row in checks:
        user, page, arm = row["user"], row["page"], row["arm"]
        b1, b2 = bodies[user, page, "ar"], bodies[user, page, arm]
        assert (b1 == b2) == row["byte_equal"]
        if strict:
            assert row["valid"] and b1 == b2
        if arm == "ar":
            continue
        outcome = "equal" if row["valid"] and b1 == b2 else "wrong-json" if row["valid"] else "refusal/error"
        comparisons[f"{arm}/{outcome}"] += 1
        if not strict and outcome != "equal":
            detail = {"page": page, "arm": arm, "status": row["status"], "outcome": outcome}
            if row["valid"]:
                j1, j2 = json.loads(b1), json.loads(b2)
                topics_1 = {obj["id"]: obj for obj in j1["topic_list"]["topics"]}
                topics_2 = {obj["id"]: obj for obj in j2["topic_list"]["topics"]}
                detail["ar_only_topics"] = sorted(topics_1.keys() - topics_2.keys())
                detail["native_only_topics"] = sorted(topics_2.keys() - topics_1.keys())
                detail["changed_topic_fields"] = {
                    tid: sorted(k for k in topics_1[tid].keys() | topics_2[tid].keys()
                                if (k in topics_1[tid], topics_1[tid].get(k)) != (k in topics_2[tid], topics_2[tid].get(k)))
                    for tid in topics_1.keys() & topics_2.keys() if topics_1[tid] != topics_2[tid]
                }
                detail["ar_ids"] = list(topics_1)
                detail["native_ids"] = list(topics_2)
            changes.append(detail)
    return {"comparisons": dict(comparisons), "nonidentical": changes}


def summarize(run):
    out = {"parity": {stage: parity(run, stage) for stage in ("initial", "after-timing", "restored")}}
    assert read(run, "restored-proof.json")["original_response_hashes_restored"]
    out["perturbations"] = {}
    for case in read(run, "perturbations.json"):
        name = case["case"]
        if case.get("skipped"):
            out["perturbations"][name] = case
            continue
        if not case.get("process_local"):
            assert case["rows_before"] == case["rows_after"] != case["rows_during"]
        first = {key: case[key] for key in ("details", "database_restored", "variants", "results") if key in case}
        out["perturbations"][name] = {**first, **parity(run, name, strict=False)}
    out["presence"] = read(run, "presence-guard.json")
    out["thumbnail_probe"] = read(run, "thumbnail-probe.json")
    assert read(run, "success.json")["completed"]
    assert not read(run, "session-cleanup.json")["remaining"]
    timings = defaultdict(list)
    round_rows = defaultdict(list)
    for row in rows(run, "timings.jsonl"):
        assert len(row["samples_ns"]) == 100 and min(row["samples_ns"]) > 0
        key = row["page"], row["arm"]
        timings[key].append(row)
        round_rows[row["round"]].append(row)
    assert len(round_rows) == 16
    expected = set((page, arm) for page in PAGES for arm in ARMS)
    assert set(timings) == expected
    for round_no, blocks in round_rows.items():
        assert len(blocks) == 8 and {(b["page"], b["arm"]) for b in blocks} == expected
        assert [b["slot"] for b in blocks] == list(range(1, 9))
        if round_no % 2 == 0:
            assert [(b["page"], b["arm"]) for b in blocks] == [
                (b["page"], b["arm"]) for b in reversed(round_rows[round_no - 1])]
    trace = rows(run, "request-work.jsonl")
    assert len(trace) == 24
    work = {}
    for event in trace:
        page, arm, user = [event[k] for k in ("page", "arm", "username")]
        key = user, page, arm
        assert key not in work
        postgres = Counter(verb for verb, *_ in event["pg"])
        executions = [e for e in event["pg"] if not any(term in e[0] for term in ("prepare", "describe")) or "exec_prepared" in e[0] or "query_prepared" in e[0]]
        notifications = Counter(e[0] for e in event["notifications"])
        effects = Counter(f"{e[0]}:{e[1]}" if e[1] else e[0] for e in event["effects"])
        redis = Counter(e[0] for e in event["redis"])
        redis_labels = Counter(f"{e[0]}:{e[3] or 'other'}" for e in event["redis"])
        unlabeled = sum(e[1] is None for e in executions)
        if arm in NATIVE:
            assert not unlabeled, (key, postgres, executions)
            assert not any(notifications[x] for x in ("sql.active_record", "sql.mini_sql", "instantiation.active_record"))
        work[key] = {"sql": len(executions), "unlabeled": unlabeled, "pg_methods": dict(postgres), "notifications": dict(notifications),
                     "effects": dict(effects), "redis": dict(redis), "redis_labels": dict(redis_labels),
                     "cookie_headers": event["response_cookie_names"]}
    out["work"] = {"/".join(key): w for key, w in work.items()}
    out["off_thread_pg"] = Counter(e[0] for e in read(run, "off-thread-pg.json"))
    out["table"] = []
    split = rows(run, "split.jsonl")
    for page in PAGES:
        for arm in ARMS:
            blocks = timings[page, arm]
            assert len(blocks) == 16
            assert Counter(row["slot"] for row in blocks) == dict.fromkeys(range(1, 9), 2)
            samples = [x for block in blocks for x in block["samples_ns"]]
            round_medians = [median(b["samples_ns"]) for b in blocks]
            split_samples = [s for s in split if (s["page"], s["arm"]) == (page, arm)]
            assert len(split_samples) == 20
            out["table"].append({"page": page, "arm": arm, "median_ms": median(samples) / 1e6,
                                 "p90_ms": percentile(samples, 0.90) / 1e6,
                                 "round_min_ms": min(round_medians) / 1e6, "round_max_ms": max(round_medians) / 1e6,
                                 "round_spread_ms": (max(round_medians) - min(round_medians)) / 1e6,
                                 "objects_per_request": sum(b["allocated"] for b in blocks) / len(samples),
                                 "gc_per_1000": sum(b["gc"] for b in blocks) / len(samples) * 1000,
                                 "sql": work[USERS[0], page, arm]["sql"],
                                 "split_ms": {name: median(r[name + "_ns"] for r in split_samples) / 1e6
                                              for name in ("data", "pg", "serialization", "other", "total")}})
    boot = read(run, "boot.json")
    probes = boot["describe_probes"]
    latest = [ns for name, ns in probes if name and name.startswith("TopicListData::TopicsQueries::Latest")]
    out["boot"] = {"latest_variants": boot["declared_latest_variants"], "latest_describes": len(latest),
                   "all_describes_native_and_frozen": len(probes), "latest_describe_wall_ms": sum(latest) / 1e6,
                   "all_describe_wall_ms": sum(ns for _, ns in probes) / 1e6,
                   "whole_switch_boot_ms": boot["switch_boot_ns"] / 1e6, "whole_switch_boot_allocations": boot["switch_boot_objects"],
                   "prepared_after_boot": len(boot["prepared_after_boot"])}
    for stage in ("baseline", "perturbations"):
        prepared = read(run, f"prepared-after-{stage}.json")
        out["boot"]["prepared_after_" + stage] = {"total": len(prepared),
            "latest": [p["label"] for p in prepared if (p["label"] or "").startswith("TopicListData::TopicsQueries::Latest")]}
    out["environment"] = read(run, "environment.json")
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    args = parser.parse_args()
    print(json.dumps(summarize(args.run), indent=2))


if __name__ == "__main__":
    main()
