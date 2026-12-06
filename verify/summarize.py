#!/usr/bin/env python3
"""Validate and summarize the independent four-arm evidence; all input is local."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
from math import ceil
from pathlib import Path
from statistics import median

ARMS = ('original_ar', 'rewritten_ar', 'qsql_unprepared', 'qsql_prepared')
PAGES = ('p1', 'p2')
USERS = ('qsql_viewer', 'qsql_steward', 'qsql_newcomer')


def read(path):
    return json.loads(path.read_text())


def jsonl(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


def by(rows, *keys):
    groups = defaultdict(list)
    for row in rows:
        groups[tuple(row[k] for k in keys)].append(row)
    return groups


def p90(samples):
    return sorted(samples)[ceil(.9 * len(samples)) - 1]


def parity(root, stage):
    groups = by(read(root / f'parity-{stage}.json'), 'user', 'page')
    assert set(groups) == {(u, p) for u in USERS for p in PAGES}
    for (u, p), rows in groups.items():
        assert tuple(r['arm'] for r in rows) == ARMS
        files = [(root / f'{stage}-{u}-{p}-{a}.json').read_bytes() for a in ARMS]
        assert all(data == files[0] for data in files)
        for data, row in zip(files, rows):
            assert row['identical_to_ar'] and hashlib.sha256(data).hexdigest() == row['sha256']


def run(root):
    runtime = read(root / 'runtime.json')
    assert runtime['yjit'] and runtime['rails_env'] == 'production'
    assert runtime['warmup_per_arm_page'] >= 200 and runtime['rounds'] >= 15 and runtime['requests_per_block'] >= 100
    assert read(root / 'success.json')['successful']
    for stage in ('initial', 'after-timing'):
        parity(root, stage)
    timed = jsonl(root / 'timed-rounds.jsonl')
    assert all(len(r['duration_ns']) == runtime['requests_per_block'] for r in timed)
    rounds = by(timed, 'round')
    assert len(rounds) == runtime['rounds']
    for _, rows in rounds.items():
        assert [r['position'] for r in rows] == list(range(1, 9))
        assert {(r['page'], r['arm']) for r in rows} == {(p, a) for p in PAGES for a in ARMS}
    for idx in range(1, runtime['rounds'], 2):
        assert [(r['page'], r['arm']) for r in rounds[idx,]] == [(r['page'], r['arm']) for r in reversed(rounds[idx + 1,])]

    timed_groups = by(timed, 'page', 'arm')
    splits = by(jsonl(root / 'pg-split.jsonl'), 'page', 'arm')
    inv = by(jsonl(root / 'inventory.jsonl'), 'user', 'page', 'arm')
    summary = {}
    for page in PAGES:
        summary[page] = {}
        for arm in ARMS:
            group = timed_groups[page, arm]
            trace = inv[USERS[0], page, arm]
            split = splits[page, arm]
            assert len(split) == runtime['split_repeats']
            assert set(Counter(r['position'] for r in group).values()) == {runtime['rounds'] // 8}
            samples = [val / 1e6 for row in group for val in row['duration_ns']]
            rms = [median(r['duration_ns']) / 1e6 for r in group]
            summary[page][arm] = dict(
                samples=len(samples), median_ms=median(samples), p90_ms=p90(samples),
                min_round_ms=min(rms), max_round_ms=max(rms), spread_ms=max(rms) - min(rms), round_ms=rms,
                allocations=sum(r['gc_delta']['total_allocated_objects'] for r in group) / len(samples),
                gc_per_1k=sum(r['gc_delta']['count'] for r in group) * 1000 / len(samples),
                gc_major_per_1k=sum(r['gc_delta']['major_gc_count'] for r in group) * 1000 / len(samples),
                timed_token_rotations=sum(r['rotations'] for r in group),
                physical_queries=sorted({r['count']['execution'] for r in trace}),
                ar_queries=sorted({sum(not e['cached'] for e in r['ar']) for r in trace}),
                ar_hits=sorted({sum(e['cached'] for e in r['ar']) for r in trace}),
                mini=sorted({len(r['mini']) for r in trace}),
                backends=sorted({e['backend_pid'] for r in trace for e in r['pg']}),
                split_pg_ms=median(r['pg_ns'] for r in split) / 1e6,
                split_outside_pg_ms=median(r['outside_pg_ns'] for r in split) / 1e6,
                split_total_ms=median(r['request_ns'] for r in split) / 1e6,
                split_physical_queries=sorted({r['count']['execution'] for r in split}),
            )
    attribution = {}
    for page, arms in summary.items():
        a, b, c, d = (arms[k]['median_ms'] for k in ARMS)
        attribution[page] = {'rewrite_ms': a-b, 'same_sql_qsql_ms': b-c, 'preparing_ms': c-d, 'total_ms': a-d}
        for left, right in zip(ARMS, ARMS[1:]):
            diffs = [x-y for x, y in zip(arms[left]['round_ms'], arms[right]['round_ms'])]
            attribution[page][f'{left}_minus_{right}_paired_rounds'] = dict(median=median(diffs), min=min(diffs), max=max(diffs), positive=sum(d > 0 for d in diffs))

    evid = {}
    for (user, page, arm), rows in inv.items():
        assert len(rows) == runtime['inventory_repeats']
        assert all(not r['count'].get('setup') for r in rows)
        if arm in ('qsql_unprepared', 'qsql_prepared'):
            assert all(not r['ar'] and not r['mini'] for r in rows)
        evid[f'{user}/{page}/{arm}'] = dict(
            physical=sorted({r['count']['execution'] for r in rows}),
            mini=sorted({len(r['mini']) for r in rows}),
            event_counts=dict(Counter(e for r in rows for e in r['events'])),
            modifier_counts=dict(Counter(e for r in rows for e in r['modifiers'])),
            pg_methods=dict(Counter(e['method'] for r in rows for e in r['pg'])),
        )
    stages = {file.name.removesuffix('-environment.json'): read(file) for file in root.glob('*-environment.json')}
    assert all(s['completed'] for s in stages.values())
    return dict(runtime=runtime, summary=summary, attribution=attribution, counts_all_roles=evid, environments=stages)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run', type=Path)
    args = parser.parse_args()
    report = run(args.run)
    print(json.dumps(report, indent=2))
