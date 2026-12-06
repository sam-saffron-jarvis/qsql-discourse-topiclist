#!/usr/bin/env python3
"""Recheck the supplemental and plugin experiment against saved bytes."""
from collections import Counter
import json
from pathlib import Path
import sys

from summarize import parity, read, rows


def main(root):
    edge, = root.glob("v3-edge-*")
    scratch, = root.glob("v3-scratch-*")
    findings = {}
    assert read(edge, "restored-proof.json")["original_response_hashes_restored"]
    assert not read(edge, "session-cleanup.json")["remaining"]
    for case in read(edge, "edge-cases.json"):
        name = case["case"]
        checks = parity(edge, name, strict=False)
        if not case.get("process_local"):
            assert case["rows_before"] == case["rows_after"] != case["rows_during"]
        captures = read(edge, name + ".json")
        overlap = {}
        for arm in ("ar", "native", "unprepared"):
            first, second = [set(row["topic_ids"]) for row in captures if row["arm"] == arm]
            overlap[arm] = sorted(first & second)
        findings[name] = {**checks, "page_overlap": overlap}
    assert parity(scratch, "initial")["comparisons"] == {"native/equal": 6, "unprepared/equal": 6, "frozen/equal": 6}
    field = "verify3_vote_topic_title_length"
    observations = {}
    for body in sorted((scratch / "initial").glob("*-ar.json")):
        topics = read(body.parent, body.name)["topic_list"]["topics"]
        for topic in topics:
            assert (field in topic) == (topic.get("is_post_voting") is True)
            if field in topic:
                assert topic[field] == len(topic["title"])
        observations[body.name] = sum(field in topic for topic in topics)
    for row in rows(scratch, "request-work.jsonl"):
        if row["arm"] in ("native", "unprepared"):
            assert sum(label == "PostVoting::LatestQueries::TitleLengths" for _, label, *_ in row["pg"]) == 1
            assert not any(e[0] in ("sql.active_record", "sql.mini_sql", "instantiation.active_record") for e in row["notifications"])
    assert read(root, "scratch-documented-checks.json")["passed"]
    assert Counter(item["status"] for item in read(root, "scratch-check.json")) == {"ok": 356}
    assert not read(scratch, "session-cleanup.json")["remaining"]
    print(json.dumps({"edge": findings, "scratch_field_present_by_role_page": observations}, indent=2))


if __name__ == "__main__":
    main(Path(sys.argv[1]))
