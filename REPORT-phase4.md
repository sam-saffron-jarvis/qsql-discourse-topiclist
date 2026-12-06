# Phase 4 — native Latest on qsql `main`

## Unix socket

| Page | Arm | Median ms | p90 ms | Round medians ms | Trips | Statements | Objects/request | GC/1k | PG ms | Outside PG ms |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| P1 | ar | 38.72 | 46.10 | 35.64–41.77 | 61 | 61 | 63,212 | 117.50 | 10.84 | 29.31 |
| P1 | phase3-native | 4.42 | 5.51 | 4.04–4.66 | 32 | 32 | 9,639 | 23.75 | 1.92 | 3.77 |
| P1 | native-prepared | 4.48 | 5.89 | 4.16–4.66 | 16 | 32 | 9,727 | 26.25 | 1.66 | 3.74 |
| P1 | native-unprepared | 9.33 | 11.78 | 8.86–11.71 | 16 | 32 | 9,730 | 21.25 | 6.34 | 4.32 |
| P2 | ar | 39.46 | 46.56 | 37.91–40.67 | 60 | 60 | 64,191 | 115.00 | 11.48 | 30.29 |
| P2 | phase3-native | 4.45 | 5.51 | 4.24–4.60 | 32 | 32 | 10,162 | 25.00 | 1.83 | 3.93 |
| P2 | native-prepared | 4.55 | 5.46 | 4.19–4.82 | 16 | 32 | 10,254 | 23.75 | 1.60 | 3.63 |
| P2 | native-unprepared | 9.58 | 11.51 | 9.00–10.27 | 16 | 32 | 10,251 | 26.25 | 6.06 | 4.35 |

## TCP + RTT

| Page | Arm | Median ms | p90 ms | Round medians ms | Trips | Statements | Objects/request | GC/1k | PG ms | Outside PG ms |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| P1 | ar | 68.54 | 80.12 | 64.30–81.87 | 61 | 61 | 63,218 | 117.50 | 38.77 | 34.24 |
| P1 | phase3-native | 20.22 | 22.98 | 18.88–22.38 | 32 | 32 | 9,642 | 23.75 | 15.99 | 4.86 |
| P1 | native-prepared | 12.64 | 14.62 | 11.46–14.50 | 16 | 32 | 9,729 | 23.75 | 8.67 | 4.68 |
| P1 | native-unprepared | 17.41 | 20.55 | 15.88–20.60 | 16 | 32 | 9,731 | 23.75 | 13.87 | 5.17 |
| P2 | ar | 72.51 | 84.31 | 65.75–81.58 | 60 | 60 | 64,195 | 120.00 | 38.32 | 33.02 |
| P2 | phase3-native | 20.68 | 23.66 | 19.66–23.00 | 32 | 32 | 10,164 | 25.00 | 15.84 | 4.76 |
| P2 | native-prepared | 12.96 | 17.00 | 11.85–16.07 | 16 | 32 | 10,250 | 26.25 | 8.85 | 5.15 |
| P2 | native-unprepared | 18.81 | 22.10 | 15.87–20.73 | 16 | 32 | 10,252 | 27.50 | 13.96 | 5.72 |

Latency and split columns are milliseconds. On the Unix socket, prepared Phase 4 and the sequential baseline were effectively tied; median moved from **4.42/4.45 to 4.48/4.55 ms** (P1/P2). With delayed TCP, prepared Phase 4 moved from **20.22/20.68 to 12.64/12.96 ms**, **37.5%/37.3% lower**, and was **5.42×/5.59×** faster than AR. Phase 4 unprepared was still faster than the prepared sequential arm over delayed TCP; it was slower than either prepared native arm over Unix. The TCP change is not evidence of an equivalent gain on a local socket.

The relay targeted **0.300 ms** injected RTT. Measured `SELECT 1` median / p90 was **0.0117 / 0.0151 ms** direct TCP and **0.4273 / 0.4370 ms** proxied; paired added RTT was **0.4151 / 0.4233 ms**, including relay/scheduler overhead. Use that measured RTT when interpreting the results, not the nominal target.

## PostgreSQL round trips per request

Same counts on both transports, all ten warm samples per page/arm. AR + MiniSql was **61 on P1 / 60 on P2**. Sequential native was **32 / 32**; Phase 4 prepared and unprepared were both **16 / 16**, a **50% reduction** without changing the **32 statements** on either page. Phase 4 used **13 sequential trips + 3 Syncs**: page and plugin projections (15 statements), the two dependent Reactions reads (2), and media (2). The independent page batch includes thumbnails; uploads and optimized images follow once their IDs are known. Private Assign can require a later read once scoped permissions are known. Nested was off in this fixture, as the existing compatibility gate falls back on nested-enabled sites; the page queue includes the nested query if enabled. These are warm request counts, not cold boot, first-use/eviction, or fallback bounds.

## Gates

| Gate | Result |
|---|---|
| `rake qsql:check:json` | **355 OK**, including **288 unique Latest combinations**; no warnings or failures. |
| Byte parity | **12/12** Phase 4 matches (member/admin/newcomer × P1/P2 × prepared/unprepared), plus **6/6** sequential matches. 30 distinct topics/page, no overlap, expected restricted-category visibility. Both timing runs also passed byte parity before and after timing. |
| Warm zero-SQL | **36 native out of 54 requests**, **1,176** wire executions matched to `sql.qsql` labels and connection IDs. Zero AR SQL (including cached), MiniSql SQL, or AR model instantiations on native requests. |
| Tied pagination | **4/4** byte matches with 42 tied topics straddling the boundary, 60 distinct topics, and original data/bytes restored on rollback. |
| Unported legacy hook | **4/4** AR byte matches, synthetic filter took effect, no native auth or SQL, one warning naming the plugin and hook. |
| OP-like response | **4/4** AR byte matches, HTTP 200 and all three fields, no native auth or SQL, one warning naming the plugin and hook. |
| Focused Rails specs | **144 examples, 0 failures** across topic query, topic list, native extensions/page/auth, and AR write prevention. Bundler, Syntax Tree, RuboCop (43 files), Ruby/shell/Python syntax checks and diff check passed. |
| Patch replay and fixture | **14 numbered patches** applied from `ba3bd0d0d4` to the exact container tree; overlay SHA-256 hashes matched; no temporary role or delay proxy left. |

## Code removed

- **33** `defined?(Qsql)` checks removed from the retained Ruby tree: **24** block wrappers (48 wrapper lines) and **9** inline/embedded tests. The pinned tree had 33 occurrences rather than the 26 quoted in the brief. The Railtie replaces `TopicListData.load_queries!` (**4 lines including the spacer**) and seven plugin query `require_relative` lines.
- The generic auth write wrapper is gone (**11 lines including its comment and spacer**). One explicit qsql policy check remains for `UPDATE … RETURNING`.
- The checker shrank from **18 to 10 lines** and no longer greps Git or hand-builds a libpq environment. The bench selector shrank from **63 to 36 lines**, removing the local checkout, boot, and `WeakKeyMap` wrapper. The main runner and regression harness dropped **110 old lines** (added 42), including their manual `Qsql::DB` timing and proof prepends. Page declarations now return keyed results directly where useful; no second hash-building pass or generic `rows` helper on the page.
- Excluding whitespace churn, specs and docs, the Discourse commit adds **259** and removes **267** lines, net **−8**, including the new batching API. Harness changes separately add the sequential replay, wire cross-check, and TCP proxy.

## Method

One warm production Rails process per transport, with all four arms paired in each process against the same TL2 member and fixture. Each page/arm had 200 warm-ups and 8 alternating/rotating rounds × 100 timed requests (800 samples per row). Each arm occupied each within-page slot twice. Requests used the production Rack stack, real login cookies, and fully consumed response bodies. AR’s prepared statements were disabled; native named prepares used the qsql default cap of 1,000. The timed windows had neither SQL observers nor a qsql notification bridge. Request counts exclude setup; fixture bytes were compared before and after timing. The split and wire counts came from a separate, instrumented stage, ten requests per arm/page after timing. PG time is the union of the request thread’s driver send/wait spans, not server execution time; pipeline statement event durations overlap and are not added together to estimate SQL time.

Ruby 4.0.10 with YJIT, Rails 8.1.4.1, AR pool size 8, and 36 enabled fixture plugins; container cap **6 CPUs / 12 GiB**. Other existing Mini deflaker leases were active; this task launched no work outside its fixture and did not stop or modify those leases. This was a shared host, not an isolated CPU benchmark. `/proc/loadavg` (1/5/15 min) at warm-up start → timing start → timing end:

| Transport | Warm-up start | Timing start | Timing end | Throttle delta in timed window |
|---|---|---|---|---:|
| Unix | 3.68 / 4.39 / 4.03 | 2.98 / 4.16 / 3.96 | 3.84 / 4.26 / 4.02 | 0 |
| TCP + RTT | 5.15 / 4.52 / 4.11 | 5.38 / 4.79 / 4.23 | 3.63 / 4.45 / 4.23 | 0 |

**Phase 3 arm:** the sequential Page, projection SQL declarations, and plugin loaders come from the exact `d176082b99` tree, loaded under a separate namespace. All arms share the same Rack process, authentication, renderer, AR connections, and qsql `0382310`. This is the Phase 3 **sequential behavior** under the common Phase 4 runtime, not a run of the old qsql gem in that process. That keeps the comparison focused on batching and keyed decoding. It is not a comparison of qsql library revisions.

**Round trips:** count each blocking call or standalone send plus one sync for each PostgreSQL pipeline. Do not count the individual sends within a pipeline or its result-consumption calls as trips. Statements count executions, not Parse/Sync. The capture cross-checks the multiset of native `sql.qsql` labels and connection IDs against driver execution labels, including real prepared names. Only off-thread bare `;` probes with the scheduler/adapter health-check stack are excluded.

**TCP:** the disposable loopback delay proxy forwards TCP to PostgreSQL, targeting 0.15 ms each way. Calibration uses the same fixture database and alternates 500 direct/proxied `SELECT 1` pairs after 100 warm-up pairs. The proxy runs only for the leased TCP command; the temporary login is dropped afterward. Both calibration and workload remain loopback in the container; this is not a physical WAN or PgBouncer test.

## qsql findings

The pre-send Rails guard applies only to `exec`; `UPDATE ... RETURNING` declared as `one` is explicitly excluded in the qsql README. We removed Discourse's generic auth read-only wrapper for ordinary writes, but deliberately retained an explicit `db.check_write!(AuthQueries::Rotate)` before the row-returning token rotation. It invokes the same qsql policy (including query-cache invalidation); the actual write still runs in qsql. The focused auth spec exercises both kinds of writes under `prevent_writes` against an unprepared leased view. qsql itself was not modified. No additional qsql bug was confirmed. The draft run failures (one-slot Rails pool and incomplete per-backend observer state) were benchmark harness issues, not failures in qsql or the page pipeline.

Minimal reproduction of the documented gap, in a disposable Rails database with a normal writable PostgreSQL connection (the temporary table is created outside the guarded block):

```ruby
module Phase4GuardProbe
  extend Qsql::Queries
  Rotate = one("UPDATE qsql_guard_probe SET n = n + 1 RETURNING n")
end

Qsql.with do |db|
  db.pg.exec("CREATE TEMP TABLE qsql_guard_probe (n int); INSERT INTO qsql_guard_probe VALUES (0)").clear
  ActiveRecord::Base.connected_to(role: ActiveRecord.writing_role, prevent_writes: true) do
    Phase4GuardProbe::Rotate.call(db).n # => 1; PostgreSQL itself is not read-only
    db.check_write!(Phase4GuardProbe::Rotate) # => ActiveRecord::ReadOnlyError
  end
ensure
  db.pg.exec("DROP TABLE IF EXISTS pg_temp.qsql_guard_probe").clear
end
```

## Reproduction and scope

- Container branch `qsql-topic-list`: **`1a63b6c582`** on `d176082b99`. Tree `ebf55679cc73dbf031da2c0d04ee857d3fc151e8`. qsql pin: **`0382310c877af909154d548c945b44b27435d8df`**.
- See the [leased runner instructions](phase3/bench-plugin/README.md), [patches](phase3/patches/), [offline gate summary](artifacts/phase4/gates.txt), [raw timings and SQL summaries](artifacts/phase4/), and the [guard probe](phase4/guard-probe.rb). Per-request wire/detail traces were retained locally and excluded from Git.
- Native Latest remains opt-in. No container rebuild/restart, limiter changes, qsql changes, or push to Discourse or qsql.
