# Phase 3 benchmark harness

Use the retained production fixture on Jarvis Mini. From the task repository, after `VERIFY-DONE`:

```bash
# Install committed Discourse sources and the public qsql pin in phase3/QSQL_REV.
bash phase3/install.sh [DISCOURSE_WORKTREE]
bash phase3/run.sh stage
bash phase3/check.sh           # standalone qsql check --json; nonzero on schema/plan failures
bash phase3/run.sh parity     # real bytes: 3 users × 2 pages × both native modes vs AR, plus frozen Phase 2
bash phase3/run.sh zero-sql   # separately: zero AR/MiniSql/unlabeled request SQL on alternate arms
bash phase3/run.sh regressions # tied pagination; unported registry hook; OP-like shape
bash phase3/run.sh prepared-workload # boot + one backend: 3 roles, both pages/modes, perturbations, regressions
QSQL_PHASE3_MAX_PREPARED=8 bash phase3/run.sh prepared-workload # force eviction and check every named Parse
bash phase3/run.sh retime     # AR vs native at the default cap 64: 200 warmups and 8 × 100 per page
QSQL_PHASE3_MAX_PREPARED=8 bash phase3/run.sh retime # separate paired run: AR vs native with eviction
bash phase3/run.sh all        # parity + SQL gate, warm-up, timing, split, and final parity
bash phase3/run.sh explain    # actual Latest variant/binds, generic/custom/auto plan evidence
bash phase3/run.sh experiments # actual response encoding alternatives and selector cost
```

The wrappers use `phase1-exec.sh` for every container call. The original shared `bench.rb`, `production.env`, `phase2/`, and pinned Phase 2 qsql must already be installed. `plugin.rb` here mirrors the fixture plugin initializer; the fixture’s existing copy stays in place. `stage` adds only the Phase 3 overlay. For install without the original local Discourse worktree, apply `phase3/patches/*.patch` to `ba3bd0d0d4`, then supply that worktree. The qsql checkout at `plugins/discourse-qsql-bench/vendor/qsql-phase3` is set to the exact public pin; the frozen Phase 2 vendor checkout is not modified.

```bash
bash phase3/collect.sh all-YYYYMMDD-PID-SUFFIX
bash phase3/collect.sh explain-YYYYMMDD-PID-SUFFIX
python3 -B phase3/summarize.py artifacts/phase3/all-YYYYMMDD-PID-SUFFIX \
  --plans artifacts/phase3/explain-YYYYMMDD-PID-SUFFIX
```

The launcher loads the pinned Phase 3 qsql through Bundler before Rails starts. The frozen Phase 2 application adapter is unchanged; it shares the loaded Phase 3 qsql library but runs on its own connection with qsql’s default cap. Only the native arms borrow the Rails PG lease. Modes use no header, `prepared`, `native-prepared`, and `native-unprepared`. Timed requests consume the full Rack response; status/user validation is outside latency but inside process-wide allocations/GC accounting. `smoke`, `timed`, and `split` can be run individually. Full SQL origin and split observation are outside timed rounds. The only excluded physical calls are exact off-thread `;` probes with both Rails driver `active?` and `Scheduler::Deferrable` stack evidence; probes remain in raw output. Native model-instantiation notifications are checked separately.

Phase 3 uses a fresh synthetic loopback address for each fixture login, keeping the normal limiter enabled; all measured Latest requests still use `127.0.0.1`. If an account-level limit is reached, wait out the login window rather than flushing Redis or changing the limiter. `regressions` isolates each case in a separate process; the tied timestamps are rolled back. The two fallback cases assert a single warning naming the plugin and hook, AR byte parity, and zero native authentication or qsql calls.

Do not stage `sql-requests.jsonl`, `redis-requests.jsonl` or archives containing either. The trace omits PG bind arguments, but AR SQL literals can contain authentication-derived values. `collect` extracts private captures directly so Git's ignore rules apply. The summary program independently verifies the raw evidence locally.

The checker enumerates all 288 valid Latest shapes; the request calls `Latest.variant(*parts)` and compiles only new shapes. `prepared-workload` uses a one-connection Rails pool so all calls can be attributed to one PostgreSQL backend. It starts with an empty named catalog and samples the live catalog after each named prepare. This audit does not run during timing. The cap applies only to qsql’s wrapper; Rails’ own statement limit is unchanged.
