# Phase 3 benchmark harness

Use the retained production fixture on Jarvis Mini. From the task repository, after `VERIFY-DONE`:

```bash
# Install committed Discourse and qsql (topiclist) sources from local repositories.
bash phase3/install.sh [DISCOURSE_WORKTREE] [QSQL_REPO]
bash phase3/run.sh stage
bash phase3/check.sh           # standalone qsql check --json; nonzero on schema/plan failures
bash phase3/run.sh parity     # real bytes: 3 users × 2 pages × both native modes vs AR, plus frozen Phase 2
bash phase3/run.sh zero-sql   # separately: zero AR/MiniSql/unlabeled request SQL on alternate arms
bash phase3/run.sh all        # parity + SQL gate, warm-up, timing, split, and final parity
bash phase3/run.sh explain    # actual Latest variant/binds, generic/custom/auto plan evidence
bash phase3/run.sh experiments # actual response encoding alternatives and selector cost
```

The wrappers use `phase1-exec.sh` for every container call. The original `bench.rb`, benchmark `plugin.rb`, `production.env`, `phase2/` and pinned Phase 2 qsql must already be installed. `stage` adds only the Phase 3 overlay. For install without the original local Discourse worktree, apply `phase3/patches/*.patch` to `ba3bd0d0d4`, then supply that worktree. Reconstruct the local qsql `topiclist` branch from `f1175a7` and `phase3/qsql-topiclist.patch` if needed; the install requires the recorded SHA.

```bash
bash phase3/collect.sh all-YYYYMMDD-PID-SUFFIX
bash phase3/collect.sh explain-YYYYMMDD-PID-SUFFIX
python3 -B phase3/summarize.py artifacts/phase3/all-YYYYMMDD-PID-SUFFIX \
  --plans artifacts/phase3/explain-YYYYMMDD-PID-SUFFIX
```

The launcher loads the pinned Phase 3 qsql through Bundler before Rails starts. The frozen Phase 2 application adapter code is unchanged and its qsql execution code is unchanged by the library patch. Only the native arms borrow the Rails PG lease. Modes use no header, `prepared`, `native-prepared`, and `native-unprepared`. Timed requests consume the full Rack response; status/user validation is outside latency but inside process-wide allocations/GC accounting. `smoke`, `timed`, and `split` can be run individually. Full SQL origin and split observation are outside timed rounds. The only excluded physical calls are exact off-thread `;` probes with both Rails driver `active?` and `Scheduler::Deferrable` stack evidence; probes remain in raw output. Native model-instantiation notifications are checked separately.

Do not stage `sql-requests.jsonl`, `redis-requests.jsonl` or archives containing either. The trace omits PG bind arguments, but AR SQL literals can contain authentication-derived values. `collect` extracts private captures directly so Git's ignore rules apply. The summary program independently verifies the raw evidence locally.
