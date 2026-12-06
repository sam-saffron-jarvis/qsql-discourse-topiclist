# Phase 2: Named qsql on Discourse `/latest.json`

## What changed

The alternate path uses **named qsql statements and bulk preloads, then feeds transient, hydrated Rails models into the existing serializers**. This preserves serializer field ordering, omissions, permission methods, plugin fields, and JSON encoding without maintaining a second renderer. It does not eliminate all model overhead: qsql decodes rows, then the adapter hydrates models and populates their associations. No Active Record relation or MiniSql operation is used to fetch data on the verified qsql requests. This measures the combined gain from changing the data layer, SQL shape, and batching—not an isolated driver comparison.

The ordinary request still goes through the original production middleware, authentication provider, controller, preview/normal theme resolution, topic-list serializers, and JSON dump. The local opt-in `X-Qsql-Bench: prepared|unprepared` selects the fork before the Rack stack so that auth reads are in scope. Only the two benchmark Latest JSON paths, local loopback XHRs, and cookie auth are supported; unsupported uses fail explicitly. No header selects existing AR/MiniSql. The adapter is loaded by the benchmark runner only, not by the ordinary server boot. AR model metadata and qsql definitions compile at boot; each mode uses a separate direct local PostgreSQL connection with otherwise matching connection settings. No result data is cached across requests by the adapter. Redis and existing site/theme/plugin caches remain shared, with their existing invocations. The original fixture and all Phase 1 deployment deviations are unchanged; see [Phase 1](REPORT-phase1.md).

Discourse is `ba3bd0d0d47622cf8a9d216d1d935cf93aaec41d`. qsql was cloned from GitHub and pinned to **`f1175a740c546ea8dd504e84a0c6027bb53a2403`** under the local benchmark plugin's `vendor/qsql`. **No qsql source changed**; [the Git diff](phase2/qsql.patch) is empty. All adapter changes are in the ignored benchmark plugin directory, with local source copies in `phase2/`; no bundled plugin is edited on disk. No commits or pushes.

## Data interfaces replaced

| Interface | Alternate data implementation (existing JSON behavior retained) |
| --- | --- |
| Cookie authentication and themes | `UserAuthToken.lookup` and `#acting_user`, `#impersonated_user`, `#rotate!`, and `User#user_option` use named token, user and options queries (and explicit token writes if required). Options attach the inverse user association. Existing controller flow, cookie verification, rate limiter and suspension checks remain. The initial `/session.json` login is outside the measured Latest request. |
| Core topic selection and hydration | `TopicQuery#list_latest`, `TopicList#load_topics`, and `UserLookup` inputs load the live page and pins, viewer/topic/category state, hidden/muted content, posters, tags, first posts and local media; a CTE combines the pinned/unpinned page selection. No persisted data or response memoization was added. |
| Core permissions, tags, TL0 | `CategoryGuardian#allowed_category_ids`, `TopicGuardian#can_create_topic?`, `TagGuardian#visible_tag_ids`, `User#secure_category_ids` / `#belonging_to_group_ids`, and `Tag.top_tags` use named SQL; the top-tags MiniSql call is replaced. The TL0-only spam score MiniSql aggregate and `PluginStore.get` reviewable thresholds are also ported. |
| AI | Supplies the original `ai_gist_summaries` association in bulk instead of applying the Active Record modifier; uses the same agent permission, locale selection and gist serializer. |
| Topic Voting | Adds the per-viewer vote alias to the page query and fills vote-count associations. Routes `Category.reset_voting_cache` cache-miss SQL through qsql without changing the original cache. |
| Solved | Replaces the registered preload and author-ID hook with grouped solution, answer and author loads. Bulk-loads category custom fields for the serializer's Solved category test; retains the Accepted Answer distributed cache and ports its miss query. |
| Reactions | Replaces the first-post preload with grouped post actions, reactions, reaction users, ignored users and linked like actions. Both former MiniSql aggregates are named qsql queries. Preserves the original per-post inputs to the serializer, the stock opt-in modifier and all existing flag cache reads. `PostActionTypeView#all_flags` only switches the backing SQL on a cache miss; its warm GET has the same key and count. |
| Assign | Replaces list preload with target/assignee resolution using active assignment rows and populated `preload_assigned_to`, `preload_indirectly_assigned_to`, and `preload_assignment_status` slots. Ports `User#group_ids` and scoped `AssignmentPermissions` methods used by unchanged assignment serializers. |
| Boards | Resolves readable-board ACLs and loads matching cards, columns and boards; populates each topic's `board_cards_map`. |
| Events | Loads registered topic-list custom fields in one statement and uses the existing preloaded custom-field API and event serializers. |
| Post Voting | Continues reading the core topic subtype; no separate SQL or serializer changes. |

The code is scoped to the authenticated global Latest request under the retained fixture's production settings; it is not a general-purpose alternate Discourse ORM. Anonymous and API authentication, custom filters, content localization, and other routes are not part of the port or its performance claims.

## Verification and benchmark evidence

### Same-process before/after

The timed user was the existing TL2 member. P1 is `/latest.json`; P2 is `/latest.json?page=1`. One warm process logged in with real cookies, warmed each variant/page with **200 requests**, and alternated page and variant order over **15 rounds × 100 requests per variant per page** (9,000 measured requests). Each variant occupied each within-page slot five times. Only the request envelope and response consumption were timed; the harness's assertions were outside latency measurement. Allocations and GC are process counter deltas; reportable statement counts are from separately instrumented requests. The same-process AR baseline, not Phase 1's separate run, is the comparison below.

| Page | Path | Median | p90 | Round median min–max (spread) | Objects/request | GC/1k | SQL |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| P1 | Active Record + MiniSql | 41.35 | 49.07 | 37.93–47.30 (9.37) | 63,128 | 117.33 | 61 |
| P1 | qsql prepared | 21.80 | 27.57 | 19.26–26.57 (7.30) | 45,736 | 96.67 | 46 |
| P1 | qsql `prepare: false` | 27.69 | 32.75 | 25.26–31.70 (6.44) | 45,736 | 93.33 | 46 |
| P2 | Active Record + MiniSql | 40.90 | 50.28 | 37.09–45.64 (8.55) | 64,115 | 118.67 | 60 |
| P2 | qsql prepared | 21.24 | 27.10 | 19.13–27.97 (8.84) | 47,140 | 98.67 | 46 |
| P2 | qsql `prepare: false` | 26.54 | 31.59 | 23.91–30.27 (6.36) | 47,140 | 94.67 | 46 |

Prepared qsql cut median latency **47.3% on P1 and 48.1% on P2**. `prepare: false` cut it **33.0% and 35.1%**. Both qsql paths allocated roughly **26–28% fewer Ruby objects**. The original AR path still had prepared statements disabled; qsql `prepare: false` is the closer comparison on that dimension. The six rows do not imply six independent processes or repeat runs. GC is process-wide and varies with the shared heap; do not compare absolute Phase 1 and Phase 2 GC counts as a causal effect.

### Instrumented time budget

These are medians from **20 separate instrumented requests per variant per page**. The PG column is part of data access. The measured data spans include PG, qsql or AR row construction, and list/preload assembly. Lazy data reads inside serializers are charged to data; serialization includes the original serializers and JSON rendering/encoding outside PG. Other is the residual (Rack, controller/middleware and harness outside those spans). PG is client-side wall time, not PostgreSQL server-only time. Spans are exclusive per request; independently calculated medians need not add exactly. One AR P2 split sample saw 61 on-thread driver calls instead of 60; it was kept, and this lightweight pass does not include SQL text to identify the extra call. The full inventory was stable at 60.

| Page | Path | Data access (PG + app) | PG only | Serialization + JSON | Other | Instrumented total |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| P1 | Active Record + MiniSql | 24.00 | 10.56 | 12.73 | 1.63 | 38.39 |
| P1 | qsql prepared | 8.08 | 3.18 | 10.34 | 1.62 | 20.65 |
| P1 | qsql `prepare: false` | 13.06 | 8.05 | 10.42 | 1.53 | 25.15 |
| P2 | Active Record + MiniSql | 24.34 | 10.44 | 12.23 | 1.84 | 38.70 |
| P2 | qsql prepared | 7.59 | 3.18 | 10.31 | 1.61 | 19.62 |
| P2 | qsql `prepare: false` | 12.84 | 8.01 | 10.82 | 1.76 | 25.74 |

Most improvement came from data access. On P1 the prepared path's data bucket fell from **24.00 to 8.08 ms** and `prepare: false` to **13.06 ms**, while serialization fell from **12.73 to about 10.4 ms**. With prepared qsql, serialization/JSON takes more time than data access. The SQL rewrite combined the pinned/unpinned selection, batched Solved category fields, split AI gists into a bulk lookup, and eliminated repeated preloads/lookup queries. The result is not a standalone estimate of the qsql gem speedup on the same SQL.

The container was capped at **6 CPUs / 12 GiB** (`cpu.max=600000 100000`). Mini load (1/5/15 min) was **2.96/3.67/3.62 → 2.38/3.44/3.55** during warmup, **2.38/3.44/3.55 → 2.17/3.36/3.52** during full inventory, **2.17/3.36/3.52 → 2.08/3.32/3.50** during the split, and **2.08/3.32/3.50 → 3.89/3.84/3.71** during timings. No additional CPU throttled periods appeared in the timed window; four other Mini workloads held deflaker leases during measurement. Raw stage and round snapshots are saved. The isolated Rack selector microbenchmark was **13.2 ns control, 20.5 ns header absent, 130.2 ns header present** (medians, same Ruby/YJIT). Its extra ~0.12 µs with a header is immaterial to an end-to-end request of 21–41 ms.

### Byte, SQL and Redis proof

- Actual raw JSON was compared for **3 users × 2 pages × both qsql modes vs AR** (12 primary comparisons), plus qsql-vs-qsql, at three checkpoints (initial, pre-timed and post-timed). Every Unix `diff -a -u` exit status was zero, and the empty diffs, bodies, and hashes are saved. Each page contained 30 distinct topics and did not overlap the other page. Restricted topics per page: **2/3 for the TL2 member and the admin, 0/0 for the TL0 newcomer**. Comparing the old Phase 1 snapshot to the Phase 2 AR snapshot, 6/5 topic rows changed only the time-dependent Reactions undo/toggle flags after the standard undo window expired; the three paths agree within the same Phase 2 process. No fixture rebuild or clock freeze was used.
- The full SQL capture used physical PG calls with caller stacks, `sql.active_record`, and `sql.mini_sql`. Across 88 warm qsql requests, it recorded **4,058 executions, 50 named labels, zero AR SQL events (including cache hits), zero MiniSql events**, and no unlabelled request SQL. Prepared executions resolve to the actual original `/* Phase2::… */` statement text associated with the protocol's prepared name. In combined trace windows, three off-request-thread bare `;` connection probes were recorded separately; one overlapped a qsql window. These are the legacy background connection checks seen in Phase 1, not statements sent by the request. All warm qsql request statements were named prepared executions or parameterized unprepared executions, respectively.

| User | P1 AR → qsql (both modes) | P2 AR → qsql (both modes) | AR MiniSql calls per page |
| --- | ---: | ---: | ---: |
| TL2 member | 61 → 46 | 60 → 46 | 3 |
| Admin | 59 → 41 | 57 → 41 | 3 |
| TL0 newcomer | 68 → 54 | 66 → 53 | 4 (includes spam statistics) |

- Request-thread Redis command counts and **actual read-key fingerprints** matched by logical origin for all roles/pages and both qsql modes (88 comparisons). The first combined run's per-command summary selected the observer wrapper as a caller; its stored stacks were independently checked with that frame removed, then the observer was corrected and [rerun successfully](artifacts/phase2/inventory-20261206-21351-2n5dzf/redis-summary.json) with real call-site attribution and no change to request code. Only the relocated `all_flags` call is mapped to its original origin for comparison; raw call sites are preserved. For the timed user, **P1/P2 = 79/82 GET, 1 EXISTS, 1 LLEN**. GET breakdown: **76/80** flag-definition reads, **1/0** denied-emoji reads, **1/1** staff-write-only flag, **1/1** PG-read-only flag; EXISTS checked site read-only mode, and LLEN checked the cookie-auth failure limiter. Admin P1/P2 had 67/70 GETs; TL0 had 72/73; each also had one EXISTS and one LLEN per page. No anonymous body-cache hit was observed. No read cache was added to qsql.

### Saved evidence and reproduction

- [Phase 2 run directory](artifacts/phase2/all-20261206-21055-1sdjv8/): [timed raw rounds](artifacts/phase2/all-20261206-21055-1sdjv8/timed-rounds.jsonl), [time split](artifacts/phase2/all-20261206-21055-1sdjv8/time-split-requests.jsonl), [full SQL trace](artifacts/phase2/all-20261206-21055-1sdjv8/sql-requests.jsonl), [Redis stacks and fingerprints](artifacts/phase2/all-20261206-21055-1sdjv8/redis-requests.jsonl), [initial byte checks/diffs](artifacts/phase2/all-20261206-21055-1sdjv8/parity/), and [final byte checks/diffs](artifacts/phase2/all-20261206-21055-1sdjv8/parity-after/). Use the [archive](artifacts/phase2/all-20261206-21055-1sdjv8.tar.gz) to copy the exact run elsewhere inside the task workspace.
- [Independent raw verification](artifacts/phase2/verification.txt) is generated by `summarize-phase2.py`. [Instructions](phase2/README.md) cover `run-phase2.sh all`, the lease, extraction, and source verification. The [timed source fingerprints](phase2/timed-source.sha256) identify the exact timed-run code; after that run the sole change was the Redis observer skipping its own wrapper in output.
- `ruby -cw` and `bash -n` passed for the task scripts, and both repositories passed `git diff --check` with clean tracked trees. These are isolated benchmark artifacts, not a patch to Discourse production.
