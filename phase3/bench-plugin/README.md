# Phase 4 benchmark harness

The retained Mini fixture is the only target. All container commands run through
`phase1-exec.sh`. From this repository, after `VERIFY-DONE`:

```bash
# Replay the numbered patches from ba3bd0d0d4, using git am.
# The sequential arm reads the exact d176082b99 tree; retain the numbered history.
bash phase3/install.sh DISCOURSE_WORKTREE
bash phase3/run.sh stage
bash phase3/check.sh            # rake qsql:check:json without Rails initialization
bash phase3/run.sh parity      # byte parity, three roles, two pages, three native arms
bash phase3/run.sh zero-sql    # sql.qsql, AR/MiniSql/instantiation events, PostgreSQL sends
bash phase3/run.sh regressions # ties, unported hook, OP-like shape (separate processes)
bash phase4/verify.sh          # focused Rails suite, Ruby lint and Bundler check
bash phase3/run.sh timed       # Unix socket: four arms, 200 warmups, 8 × 100 per page
bash phase3/run.sh timed-tcp   # same over TCP through a loopback delay proxy
bash phase3/collect.sh timed-YYYYMMDD-PID-SUFFIX
python3 -B phase4/summarize.py artifacts/phase4/timed-YYYYMMDD-PID-SUFFIX
```

`phase3/QSQL_REV` is the public qsql pin; Bundler uses the pinned checkout at
`plugins/discourse-qsql-bench/vendor/qsql-phase4`. Keep the existing bench plugin,
fixtures, runner helpers, and historic vendor checkouts in place. Phase 4 stages
an independent overlay; it does not install the frozen Phase 2 middleware or time
its path. The old `experiments.rb`, `explain.rb`, `prepared_workload.rb`, and
Phase 3 results are historical, not part of the Phase 4 overlay.

The baseline replays the exact sequential Page, projection queries, and loader
bodies from the Phase 3 commit under a separate namespace, sharing the Rails
process, pinned qsql, middleware, auth, renderer, and fixture. `sql.qsql` proves
which path ran. The timed blocks use no notification bridge or driver wrappers;
a separate instrumented stage cross-checks emitted queries against
physical PostgreSQL sends and counts each pipeline Sync once. App-facing SQL and
server wait are not the same metric: the split reports median driver wall and
remaining Rack time, not a sum of overlapping per-statement pipeline durations.

The proxy injects 0.15 ms in each direction and calibrates using alternating
`SELECT 1` requests on direct and proxied TCP connections. It binds loopback only,
uses a disposable fixture login, and is cleaned up on exit. No PostgreSQL restart,
config rewrite, or role password change is needed. Synthetic logins get distinct
loopback IPs, with the normal login limiter intact.

Keep raw verification captures private; do not stage full SQL or raw request
traces. Commit compact summaries and raw timings without authentication data.
