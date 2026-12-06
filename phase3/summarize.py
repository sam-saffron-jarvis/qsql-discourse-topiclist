#!/usr/bin/env python3
"""Verify a collected Phase 3 `all` run and summarize the raw measurements."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
import math
from pathlib import Path
import statistics

PAGES = ("P1", "P2")
USERS = ("qsql_viewer", "qsql_steward", "qsql_newcomer")
ARMS = {
    "ar": "Active Record + MiniSql",
    "phase2-prepared": "Frozen Phase 2 prepared",
    "native-prepared": "Phase 3 prepared",
    "native-unprepared": "Phase 3 unprepared",
}
SPLIT_FIELDS = ("data_excluding_pg_ns", "pg_wall_ns", "serialization_excluding_pg_ns", "rest_excluding_pg_ns")


def read(path, filename):
    return json.loads((path / filename).read_text())


def lines(path, filename):
    with (path / filename).open() as file:
        return [json.loads(line) for line in file]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def parity(path, run):
    for stage in ("parity", "parity-after"):
        root = path / stage
        check = read(root, "checks.json")
        require(check["passed"] and not check["errors"], f"{stage} failed")
        require(len(list(root.glob("*.diff"))) == len(USERS) * len(PAGES) * (len(ARMS) - 1), f"incomplete {stage} diffs")
        for user in USERS:
            pages = []
            restricted = set()
            for page in PAGES:
                records = check["users"][user][page]
                bodies = {arm: (root / records[arm]["file"]).read_bytes() for arm in ARMS}
                baseline = bodies["ar"]
                for arm, body in bodies.items():
                    record = records[arm]
                    require(record["status"] == 200 and record["username"] == user, f"invalid response: {stage}/{user}/{page}/{arm}")
                    require(body == baseline and hashlib.sha256(body).hexdigest() == record["sha256"], f"byte mismatch: {stage}/{user}/{page}/{arm}")
                    if arm != "ar":
                        require(record["diff_exit_status"] == 0 and not (root / record["unified_diff"]).stat().st_size,
                                f"nonempty diff: {stage}/{user}/{page}/{arm}")
                topics = json.loads(baseline)["topic_list"]["topics"]
                ids = {topic["id"] for topic in topics}
                require(len(ids) == len(topics) == run["page_size"], f"wrong page size: {stage}/{user}/{page}")
                restricted.update(topic["id"] for topic in topics if topic["category_id"] in run["restricted_category_ids"])
                pages.append(ids)
            require(not (pages[0] & pages[1]), f"overlapping pages: {stage}/{user}")
            require(bool(restricted) == (user != USERS[-1]), f"wrong restricted visibility: {stage}/{user}")
    print("Byte parity passed before and after timing: three users × two pages × three alternate arms.")


def sql_counts(path, run):
    summary = read(path, "sql-summary.json")
    require(summary["passed"] and not summary["violations"], "statement origin gate failed")
    counts = defaultdict(set)
    hits = Counter()
    labels = set()
    inventory_labels = path / "inventory-native-labels.json"
    native_labels = set(read(path, inventory_labels.name) if inventory_labels.exists() else run["native_statement_labels"])
    for row in lines(path, "sql-requests.jsonl"):
        key = (row["username"], row["page"], row["variant"])
        arm = key[2]
        hits[key] += 1
        pg = [event for event in row["pg"] if not (
            event["thread"] != row["rack_thread"] and event["method"] == "query" and event["sql"] == ";"
            and not event["error_class"]
            and any("PostgreSQLAdapter#active?" in frame for frame in event["stack"])
            and any("Scheduler::Deferrable#do_work" in frame for frame in event["stack"])
        )]
        executes = [event for event in pg if event["kind"] in {"execute", "execute_prepared"}]
        require(executes and not row["violations"], f"missing or invalid trace: {key}")
        counts[key].add(len(executes))
        if arm == "ar":
            require(row["ar"] and all(event["source"] != "qsql" for event in row["pg"]), f"invalid AR control: {key}")
            continue
        require(not row["ar"] and not row["mini_sql"], f"unexpected AR/MiniSql statement: {key}")
        if arm.startswith("native-"):
            require(not row["ar_instantiations"], f"ActiveRecord model instantiation on native path: {key}")
        for event in pg:
            require(event["source"] == "qsql" and not event["error_class"], f"unattributed or failed physical call: {key}")
            if event["kind"] in {"execute", "execute_prepared", "prepare"}:
                label = event["label"]
                require(label and event["sql"].startswith(f"/* {label} */ "), f"unlabeled physical call: {key}")
                labels.add(label)
            if arm == "native-unprepared":
                require(event["kind"] not in {"prepare", "execute_prepared"}, f"unexpected prepared call: {key}")
        if arm != "native-unprepared":
            require(any(event["kind"] == "execute_prepared" and event["statement_name"] for event in executes),
                    f"missing named prepared execution: {key}")
        execution_labels = {event["label"] for event in executes}
        if arm == "phase2-prepared":
            require(any(label.startswith("Phase2::") for label in execution_labels) and not (execution_labels & native_labels),
                    f"invalid frozen Phase 2 arm: {key}")
        else:
            require(execution_labels & native_labels and not any(label.startswith("Phase2::") for label in execution_labels),
                    f"invalid native arm: {key}")
    expected = {(user, page, arm) for user in USERS for page in PAGES for arm in ARMS}
    require(set(hits) == expected and set(hits.values()) == {run["inventory_repeats"]}, "incomplete trace coverage")
    print(f"Statement origin passed: {sum(hits.values())} requests, {len(labels)} qsql labels, no AR/MiniSql or unlabeled physical SQL on qsql arms.")
    return counts


def timed(path, run, counts):
    rows = lines(path, "timed-rounds.jsonl")
    rounds = run["rounds"]
    block = run["requests_per_variant_per_page_per_round"]
    require(len(rows) == len(ARMS) * len(PAGES) * rounds, "incomplete timed rounds")
    env = lines(path, "timed-round-environment.jsonl")
    require([row["round"] for row in env] == list(range(1, rounds + 1)), "missing per-round environment measurements")
    for index, order in enumerate(run["timed_order"], 1):
        require([[row["page"], row["variant"]] for row in rows if row["round"] == index] == order,
                f"round {index} does not match planned rotation")
    print("\n### Timed requests (uninstrumented, ms)")
    print("| Page | Arm | Median | p90 | Round median min–max (spread) | Objects/request | GC/1k | SQL executions |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |")
    for page in PAGES:
        for arm, name in ARMS.items():
            arm_rows = [row for row in rows if (row["page"], row["variant"]) == (page, arm)]
            slots = Counter(row["position_on_page"] for row in arm_rows)
            require(len(arm_rows) == rounds and slots == Counter({i: rounds // len(ARMS) for i in range(1, len(ARMS) + 1)}),
                    f"unbalanced round positions: {page}/{arm}")
            require(all(len(row["request_ns"]) == block and min(row["request_ns"]) > 0 for row in arm_rows), f"invalid samples: {page}/{arm}")
            samples = sorted(ns for row in arm_rows for ns in row["request_ns"])
            medians = [statistics.median(row["request_ns"]) / 1e6 for row in arm_rows]
            low, high = min(medians), max(medians)
            def counter(key):
                return sum(row["gc_after"][key] - row["gc_before"][key] for row in arm_rows)

            n = len(samples)
            median = statistics.median(samples) / 1e6
            p90 = samples[math.ceil(n * .9) - 1] / 1e6
            statements = "/".join(map(str, sorted(counts[USERS[0], page, arm])))
            print(f"| {page} | {name} | {median:.2f} | {p90:.2f} | {low:.2f}–{high:.2f} ({high-low:.2f}) | "
                  f"{counter('total_allocated_objects') / n:,.0f} | {counter('count') * 1000 / n:.2f} | {statements} |")


def split(path, run):
    rows = lines(path, "time-split-requests.jsonl")
    require(all(all(row[field] >= 0 for field in SPLIT_FIELDS) and
                sum(row[field] for field in SPLIT_FIELDS) == row["request_ns"] for row in rows), "invalid exclusive split")
    print("\n### Separately instrumented time split (medians, ms)")
    print("| Page | Arm | Data excluding PG | PG driver wall | Serialization + JSON excluding PG | Other | Total |")
    print("| --- | --- | ---: | ---: | ---: | ---: | ---: |")
    for page in PAGES:
        for arm, name in ARMS.items():
            selected = [row for row in rows if (row["page"], row["variant"]) == (page, arm)]
            require(len(selected) == run["split_repeats"], f"missing split samples: {page}/{arm}")
            medians = [statistics.median(row[field] for row in selected) / 1e6 for field in (*SPLIT_FIELDS, "request_ns")]
            print(f"| {page} | {name} | " + " | ".join(f"{value:.2f}" for value in medians) + " |")


def plans(path):
    variants = read(path, "variants.json")
    samples = lines(path, "explain.jsonl")
    require(read(path, "success.json")["passed"] and len(samples) == len(USERS) * len(PAGES), "incomplete plan samples")
    print(f"\nLatest: {len(variants['hit_variants'])} exercised / {variants.get('compiled_statement_count', variants.get('declared_variant_count'))} compiled variant(s).")
    print("| User | Page | Variant | Generic planning / execution ms | Custom planning / execution ms | Buffers G/C | Auto generic/custom |")
    print("| --- | --- | --- | ---: | ---: | ---: | ---: |")
    for row in samples:
        cells = []
        buffers = []
        for mode in ("force_generic_plan", "force_custom_plan"):
            repeats = row["repeated"][mode]
            require(len(repeats) == 15 and all(x["Actual Rows"] == 30 for x in repeats), "incomplete EXPLAIN samples")
            planning = statistics.median(x["Planning Time"] for x in repeats)
            execution = statistics.median(x["Execution Time"] for x in repeats)
            cells.append(f"{planning:.3f} / {execution:.3f}")
            buffers.append(str(int(statistics.median(x["Shared Hit Blocks"] for x in repeats))))
        auto = row["automatic"]
        print(f"| {row['username']} | {row['page']} | `{row['label']}` | {' | '.join(cells)} | "
              f"{' / '.join(buffers)} | {auto['generic_plans']} / {auto['custom_plans']} |")
    print("EXPLAIN ANALYZE: three discarded pairs, 15 alternating warmed samples per plan mode; auto is a fresh statement on the same lease.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, help="collected `all` run")
    parser.add_argument("--plans", type=Path, help="collected `explain` run")
    args = parser.parse_args()
    path = args.path
    run = read(path, "run.json")
    require(read(path, "success.json")["passed"] and run["mode"] == "all", "expected a successful `all` run")
    require(run["rails_env"] == "production" and run["yjit_enabled"] and run["eager_load"] and
            run["ar_prepared_statements_effective"] is False, "wrong Rails benchmark environment")
    require(run["rounds"] >= 15 and run["requests_per_variant_per_page_per_round"] >= 100 and
            run["warmups_per_variant_per_page"] >= 200, "insufficient warm-up or timed samples")
    parity(path, run)
    counts = sql_counts(path, run)
    timed(path, run, counts)
    split(path, run)
    print("\n### Mini load averages and CPU cap")
    print("| Stage | Load (1/5/15 min), before → after | cgroup cpu.max |")
    print("| --- | --- | --- |")
    for file in sorted(path.glob("*-environment.json")):
        stage = json.loads(file.read_text())
        require(stage["completed"], f"incomplete stage: {file.name}")
        before, after = stage["before"], stage["after"]
        require(before["cpu_max"] == after["cpu_max"] == "600000 100000", f"unexpected CPU cap: {file.name}")
        loads = (" / ".join(point["loadavg"].split()[:3]) for point in (before, after))
        print(f"| {file.name.removesuffix('-environment.json')} | {' → '.join(loads)} | {before['cpu_max']} |")
    if args.plans:
        plans(args.plans)


if __name__ == "__main__":
    main()
