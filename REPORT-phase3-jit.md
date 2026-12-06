# Phase 3 JIT variants and prepared-statement LRU

| Fresh production process / one request connection | Before (`edd4f0137d`, qsql `0f1f04b`) | After (JIT, qsql `a024efe`, cap 64) |
| --- | ---: | ---: |
| Latest statements compiled at boot | 288 | 10 |
| Native boot-time PostgreSQL describes | 355 | 77 |
| Native data-layer boot wall time | 347.26 ms | 42.88 ms |
| Named statements in `pg_prepared_statements` after the full workload | 46 | 46 |

**`max_prepared: 64`.** The full workload prepared **46 distinct names** on one Rails-leased PostgreSQL connection. A limit of 64 leaves 18 slots (39% headroom) for additional hot Latest combinations and plugin queries; the measured workload fits without churn. Rails’ own `statement_limit` was not changed. The old code described all 288 Latest shapes at boot but already prepared only the ones it ran, so **boot work fell; the observed resident set did not**. The cap bounds growth on larger workloads, not the initial working set. qsql still compiles the base and each of the nine single-part variants at boot. The workload used ten Latest shapes: one was already compiled, and nine compiled on first use. First-use describe latency is moved to the request and is not included in the warm timing below.

The same audit ran once per revision in a fresh production Rails process. Native data-layer wall time is the wall-clock sum of native declaration loading and native statement compilation (including describes and catalog I/O). It excludes Rails startup, frozen Phase 2 query compilation and compatibility/cache setup. The harness’s whole `boot!` measured 437.66 ms before and 135.46 ms after; this is a one-process-per-revision comparison, not a startup distribution. The audit used a one-connection Rails pool, asserted the PostgreSQL backend identity across native requests, and started with an empty named catalog. It covered all three fixture roles and both pages/modes, effective category mute, both tag-mute policies, cleared pin, restrictive group removal, tied bumps and both fallback regressions. Database perturbations rolled back and restored the response hashes.

## Gates and eviction

| Gate | Result |
| --- | --- |
| `bash phase3/check.sh` | **355 OK**, including **288 unique Latest statements**; all combinations enumerated by qsql itself. No errors or warnings. |
| `bash phase3/run.sh parity` | **12/12** native byte matches (member/admin/newcomer × P1/P2 × prepared/unprepared); **6/6** frozen Phase 2 control matches. 30 distinct topics per page, no overlap, and expected restricted-category visibility. |
| `bash phase3/run.sh zero-sql` | **72** traced requests including controls; **36 native** requests and **1,176** native SQL executions. All native SQL was labeled qsql, with zero Active Record SQL (including query-cache hits), MiniSql or AR model instantiations. Prepared labels resolved from actual Parses on the executing connection. |
| Tied timestamps | 42 ties across the page boundary, **4/4** native byte matches, 60 distinct topics across both pages per arm; native ran in both modes and rollback restored fixture bytes. |
| Unported legacy hook | **4/4** AR byte matches with the synthetic filter taking effect; zero native auth or queries, and one warning naming the plugin and hook. |
| OP-like shape | **4/4** AR byte matches with all three OP-like fields and HTTP 200; zero native auth or queries, and one warning naming the plugin and hook. |
| Forced eviction (`max_prepared: 8`) | The same full workload passed, including before/after parity, all five perturbations, and all three regressions. **8 peak / 8 final resident** in PostgreSQL, across **2,186 named prepares and 2,178 protocol closes** for 46 distinct names. |
| Focused Rails tests and lint | **141 examples, 0 failures**; Syntax Tree, RuboCop, harness Ruby/shell syntax, and the patch diff check passed. |

The eviction audit samples the real PostgreSQL catalog after **every** successful named prepare and checks the final live names against `db.prepared`. It also checks the cap inside the rollback-only fixture transactions; this container uses libpq 18.6 with protocol-level Close. Qsql’s documented fallback on older libpq can temporarily exceed the cap while in a transaction; this run did not exercise that fallback.

## Same-process warm re-timing

One production Rails process per cap, each running **both** AR and native on the same real TL2 member fixture and pages. Both arms had **200 warm-ups per page**, followed by **8 alternating rounds × 100 per page per arm** (800 samples per row). Each arm occupied each within-page slot four times. Real Rack responses were fully consumed; bytes matched before and after each arm pair. No SQL instrumentation in timed blocks. Ruby 4.0.10 with YJIT; AR prepared statements disabled; container **6 CPUs / 12 GiB**.

| Cap run | Page | Arm | Median (ms) | p90 (ms) | Round medians (ms) | Objects/request | GC/1,000 |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: |
| 64 | P1 | AR + MiniSql | 33.41 | 40.19 | 32.30–37.12 | 63,222 | 85.00 |
| 64 | P1 | Native prepared | 3.88 | 4.92 | 3.74–4.05 | 9,627 | 18.75 |
| 64 | P2 | AR + MiniSql | 33.84 | 40.33 | 32.50–36.17 | 64,206 | 92.50 |
| 64 | P2 | Native prepared | 3.90 | 4.78 | 3.79–4.00 | 10,137 | 16.25 |
| 8 | P1 | AR + MiniSql | 32.51 | 38.07 | 32.02–34.01 | 63,255 | 125.00 |
| 8 | P1 | Native prepared | 8.71 | 10.13 | 8.44–9.83 | 10,070 | 28.75 |
| 8 | P2 | AR + MiniSql | 34.45 | 39.99 | 32.21–36.58 | 64,238 | 133.75 |
| 8 | P2 | Native prepared | 8.67 | 9.98 | 8.52–8.94 | 10,591 | 27.50 |

At cap 64, native was **8.61× faster on P1 and 8.68× faster on P2** than paired AR. At cap 8, native was still faster than its paired AR, but its median was **2.24× / 2.22×** the cap-64 native median (+4.83 / +4.77 ms). The cap-to-cap comparison is across consecutive processes, not a within-process isolation of the eviction cost; the separate live-catalog audit confirms churn.

Mini 1/5/15-minute load averages: cap 64 **0.51/0.30/0.19 → 0.81/0.38/0.22** during warm-up, **0.81/0.38/0.22 → 1.11/0.54/0.29** during timing; cap 8 **1.02/0.54/0.29 → 0.94/0.55/0.29** during warm-up, **0.94/0.55/0.29 → 0.92/0.63/0.35** during timing. Container CPU-throttle counters did not increase in either timed run.

## Reproduction and scope

See the [benchmark runner](phase3/bench-plugin/README.md) and [evidence](artifacts/phase3-jit/): checker JSON, parity bodies and checks, zero-SQL summary, regression proofs, boot and prepare/Close logs, and raw timing rounds/environment. Full captures (including the raw SQL trace) stay local. The container branch contains `d176082b99` on top of `edd4f0137d`; the full numbered [patch set](phase3/patches/) replayed from `ba3bd0d0d4` to the same tree. The staged benchmark scripts match their repository copies. qsql was pinned, not changed; no Discourse/qsql pushes, container rebuild/restart, or limiter changes. Native Latest remains opt-in on this fixture. These measurements do not cover PgBouncer or a larger installation’s statement working set.
