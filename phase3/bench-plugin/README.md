# Phase 3 benchmark harness

Run these from the task repository **as the parent/integrator**, after `VERIFY-DONE` for staging and Rack runs. The wrappers use the project's mandatory `phase1-exec.sh` lease (the fixture is not rebuilt). The existing `production.env`, `bench.rb`, `phase2/` and benchmark `plugin.rb` must already be staged; `stage` replaces only the four Phase 3 harness files. The Discourse branch and native qsql are staged separately.

```bash
# Set if the pinned Phase 3 qsql checkout is installed anywhere other than this default.
export QSQL_PHASE3_QSQL=plugins/discourse-qsql-bench/vendor/qsql-phase3
bash phase3/run.sh stage
bash phase3/check.sh                      # standalone qsql check --json, nonzero on failures
bash phase3/run.sh parity                 # real bytes for all 3 users, both pages, all 4 arms
bash phase3/run.sh zero-sql               # separately: 0 AR/MiniSql/unlabeled PG on qsql arms
bash phase3/run.sh explain                # actual Latest variants/binds; forced generic/custom plans
bash phase3/run.sh all                    # parity + zero-sql gate, warm/timed, split, recheck parity
# Collect using each basename from the corresponding “artifacts:” line.
bash phase3/collect.sh all-YYYYMMDD-PID-SUFFIX
bash phase3/collect.sh explain-YYYYMMDD-PID-SUFFIX
python3 phase3/summarize.py artifacts/phase3/all-YYYYMMDD-PID-SUFFIX \
  --plans artifacts/phase3/explain-YYYYMMDD-PID-SUFFIX
```

`smoke` limits parity and SQL tracing to the member (both pages); `timed` and `split` can also run individually. The runner preloads the same pinned Phase 3 qsql implementation for both qsql versions via `RUBYOPT` in the Bundler environment, while the Phase 2 application code is unchanged. Runtime metadata records the qsql source and file digests. The four arms use no header, `prepared`, `native-prepared`, and `native-unprepared`, respectively. Only the gate sends capture requests with response bytes retained; timed requests still consume and assert Rack responses. Latency spans each Rack client call; process GC/object deltas include harness assertions, not SQL observer overhead. Split figures use exclusive wall-time intervals; native application data is `Page.load` plus applicable reused Phase 2/Rails scopes (the residual includes application work outside those hooks). Driver wall time includes protocol waits, not just execution on PostgreSQL.

Never stage `sql-requests.jsonl`, archives containing it, or raw logs with token SQL. The trace omits actual PG bind arguments, but SQL literals can contain authentication-derived values. Collection writes the private raw files directly (no archive in Git); the ignored SQL JSONL is required for local verification by the summary script. The proof checks all observable PG calls during a request, including off-thread calls; if an unrelated idle connection probe overlaps a traced window, leave the failed run intact and rerun rather than dropping its evidence. The explain observer captures only the Latest query binds in memory and does not write the bind hash or instrument timed requests.
