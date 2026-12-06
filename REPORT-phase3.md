# Phase 3 — Discourse Latest, rendered directly from qsql rows

**Prepared native Latest took 4.00 / 4.01 ms (P1/P2), down from 33.39 / 34.06 ms on original AR and 17.62 / 17.91 ms on frozen Phase 2 prepared in the same process.** The unprepared native arm took **8.25 / 8.50 ms**. Native prepared cut the median by **88.0% / 88.2% vs AR** and **77.3% / 77.6% vs Phase 2 prepared**. Both native modes beat frozen Phase 2 prepared on each page, and issued **32 instead of 46** request statements for the member. The largest time-split gain was serialization and JSON: **10.23 → 1.36 ms on P1** and **10.34 → 1.26 ms on P2**, prepared vs prepared.

**Byte parity passed.** All 12 native comparisons passed at each checkpoint (three users × two pages × two modes). All six frozen Phase 2 comparisons also passed at each checkpoint. Native requests showed zero AR or MiniSql statements and no observed AR instantiations.

This is an end-to-end result for authenticated `/latest.json` and `/latest.json?page=1` on the retained production fixture. It is not a general Discourse speedup or an isolated qsql driver comparison. The earlier independent verifier found that the Phase 2 query/preload rewrite accounted for about 60% of its P1 gain; replacing Active Record on identical rewritten SQL saved 2.41 ms unprepared, and preparing saved another 5.23 ms. Those timings were from a different process and load window.

### Same-process comparisons

Ruby 4.0.10 + YJIT, production Rails 8.1.4.1, local PostgreSQL 18.7 over a Unix socket, no PgBouncer, same TL2 cookie across arms. The process warmed each of the eight arm/page cells with 200 requests, then measured **16 alternating rounds × 100 requests per cell**, 12,800 total. Each arm occupied every within-page slot four times. No data/SQL instrumentation was active in the timed blocks. Latency includes the Rack call and response consumption; allocations and GC include the common post-call assertions. The following split is from 20 separate instrumented requests per arm/page. PG is client driver wall time and includes round trips/result handling; application data and serialization columns exclude that time. The split uses exclusive spans, but independently computed medians need not sum. The 6-CPU/12-GiB cap stayed in place and there were zero additional throttled periods during timing.

### Timed requests (uninstrumented, ms)
| Page | Arm | Median | p90 | Round median min–max (spread) | Objects/request | GC/1k | SQL executions |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| P1 | Active Record + MiniSql | 33.39 | 39.92 | 32.24–36.14 (3.90) | 63,130 | 75.00 | 61 |
| P1 | Frozen Phase 2 prepared | 17.62 | 22.09 | 17.14–17.99 (0.85) | 45,738 | 58.75 | 46 |
| P1 | Phase 3 prepared | 4.00 | 4.85 | 3.75–4.33 (0.58) | 9,625 | 14.38 | 32 |
| P1 | Phase 3 unprepared | 8.25 | 9.31 | 7.81–8.98 (1.16) | 9,624 | 13.12 | 32 |
| P2 | Active Record + MiniSql | 34.06 | 40.36 | 32.49–37.09 (4.60) | 64,114 | 71.25 | 60 |
| P2 | Frozen Phase 2 prepared | 17.91 | 22.36 | 17.50–18.35 (0.85) | 47,142 | 60.62 | 46 |
| P2 | Phase 3 prepared | 4.01 | 4.74 | 3.80–4.35 (0.55) | 10,136 | 15.00 | 32 |
| P2 | Phase 3 unprepared | 8.50 | 9.49 | 7.90–9.05 (1.14) | 10,138 | 15.00 | 32 |

### Separately instrumented time split (medians, ms)
| Page | Arm | Data excluding PG | PG driver wall | Serialization + JSON excluding PG | Other | Total |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| P1 | Active Record + MiniSql | 12.93 | 10.82 | 12.30 | 1.19 | 37.56 |
| P1 | Frozen Phase 2 prepared | 4.35 | 2.36 | 10.23 | 1.27 | 18.37 |
| P1 | Phase 3 prepared | 0.51 | 1.77 | 1.36 | 1.14 | 4.78 |
| P1 | Phase 3 unprepared | 0.65 | 6.16 | 1.41 | 1.14 | 9.40 |
| P2 | Active Record + MiniSql | 12.57 | 10.76 | 12.09 | 1.30 | 36.49 |
| P2 | Frozen Phase 2 prepared | 4.44 | 2.66 | 10.34 | 1.33 | 18.71 |
| P2 | Phase 3 prepared | 0.55 | 1.77 | 1.26 | 1.23 | 4.93 |
| P2 | Phase 3 unprepared | 0.58 | 6.12 | 1.35 | 1.19 | 9.19 |

### Mini load averages and CPU cap
| Stage | Load (1/5/15 min), before → after | cgroup cpu.max |
| --- | --- | --- |
| boot | 0.21 / 0.49 / 1.17 → 0.21 / 0.49 / 1.17 | 600000 100000 |
| login | 0.21 / 0.49 / 1.17 → 0.21 / 0.49 / 1.17 | 600000 100000 |
| parity-after | 0.93 / 0.76 / 1.11 → 0.94 / 0.77 / 1.11 | 600000 100000 |
| parity | 0.21 / 0.49 / 1.17 → 0.27 / 0.50 / 1.17 | 600000 100000 |
| split | 0.93 / 0.76 / 1.11 → 0.93 / 0.76 / 1.11 | 600000 100000 |
| timed | 0.43 / 0.52 / 1.15 → 0.93 / 0.76 / 1.11 | 600000 100000 |
| warmup | 0.27 / 0.50 / 1.17 → 0.43 / 0.52 / 1.15 | 600000 100000 |
| zero-sql | 0.27 / 0.50 / 1.17 → 0.27 / 0.50 / 1.17 | 600000 100000 |

### Context from the independent Phase 2 verification

| P1 comparator from a separate run | Median | Phase 3 P1 prepared / unprepared relative to it |
| --- | ---: | ---: |
| Original AR + MiniSql | 39.52 ms | 90% / 79% lower |
| Same rewritten SQL via AR | 28.18 ms | 86% / 71% lower |
| Phase 2 qsql `prepare: false` | 25.77 ms | 84% / 68% lower |
| Phase 2 qsql prepared | 20.54 ms | 81% / 60% lower |

Use the same-process rows above for the Phase 3 causal comparison. Mini’s 1-minute load was lower during this final run than in the verifier’s window. No same-process Phase 2 unprepared arm or fifth arm was added. The original Phase 2 report’s unprepared P2 comparator was 26.54 ms; the independent verifier measured 26.24 ms. Native P2 unprepared was 8.50 ms.

## What changed

- `lib/topic_list_data/` separates cookie and theme data, permissions, Latest selection, page projections and rendering. The real cookie provider still decrypts the cookie, checks its rate limiter and account state, and refreshes the session. Native cookie token, viewer, topic and child records are plain rows/objects, not hydrated Active Record models. The previous-cookie branch logs the row’s current token hash, impersonation sets `impersonation_expires_at`, and raw cookie writes check Rails’ `preventing_writes?` and translate a PostgreSQL read-only error. Those token transitions are not part of the measured warm path.
- Both native modes use `ActiveRecord::Base.lease_connection.raw_connection` and inherit Rails’ session settings and transactions. The frozen Phase 2 arm retains its direct PG connection, original rewrites and unchanged ActiveModel serializers. Both use the pinned qsql library; its runtime execution and row-building code is unchanged by the optional-parts patch. The ordinary arm uses unmodified execution paths with AR prepared statements off and the original MiniSql. Normal production Rails boot without qsql also passes.
- Latest declares 288 bounded, boot-compiled shapes: first/later page × unrestricted/restricted categories × visibility × category definition exclusion × drafts × three category mute states × three tag-mute states. Authenticated-only and no private messages are invariants, not switches. Tag filters disappear when disabled or when no tags are muted. Category mutes, tag mutes and watched overrides use bound ID arrays rather than boolean planner switches; the observed shapes use only 3–4 binds (the widest declared shape has nine). The pin CTE selects IDs/order keys and applies bounded pagination before fetching projected columns. Category ACLs come from the same native Guardian path used by the renderer and tag permissions.
- Bundled extensions for Boards, AI gists, Assign, Events, Post Voting, Reactions, Solved, and Topic Voting register named loaders and declared fields. A loader receives a page of IDs and attaches records by topic ID; the renderer inserts fields in the old wire order derived from serializer metadata. The metadata is used for ordering, not to instantiate or execute the old serializers. Solved also supplies accepted-answer authors for poster lookups. Policy has no Latest field or preload; it is post-level. No separate Calendar, Templates or Workflows Latest extension was present in the fixture.
- AI gists and Topic Voting have native equivalents for the live global-Latest effects of their legacy `:topic_query_create_list_topics` and result-filter hooks. The native `Page` dispatcher replaces relation/preloader hooks for the bundled ports. The scanner found no active bundled `:topic_query_apply_ordering_result` registration on this request. Arbitrary relation-mutating third-party hooks still need ports; see limitations below.
- Native serialization builds ordered hashes, reuses shared formatting helpers and uses the same `MultiJson` encoder. It preserves omitted vs. null fields, root side-load order, per-topic plugin fields, user avatars, tags, media and pagination. No native data code contains timing spans, `SELECT *` hydration, `instance_variable_set` or `instance_variable_get` on another object. Media retains existing thumbnail enqueue semantics. `PostActionTypeView#all_flags` already had per-instance `@all_flags` in the original; the native Reactions path supplies a qsql cache-miss reader, preserving the per-instance scope and distributed key. There is no cross-request result cache added for native Latest.

## Parity, statement origin, and reproduction

The final [`all` run](artifacts/phase3/all-20261206-24414-10db8/) saved raw rounds, split samples, environment snapshots, binary response captures, hashes and empty `diff -a -u` output. Both [initial](artifacts/phase3/all-20261206-24414-10db8/parity/checks.json) and [post-timing](artifacts/phase3/all-20261206-24414-10db8/parity-after/checks.json) parity gates passed: **24/24 native comparisons** and **12/12 frozen Phase 2 comparisons**. All pages had 30 distinct topics, no page overlap; restricted topic counts were 2/3 for TL2 and admin, 0/0 for TL0.

| User | AR P1/P2 | Frozen Phase 2 prepared P1/P2 | Native, either mode P1/P2 |
| --- | ---: | ---: | ---: |
| TL2 member | 61 / 60 | 46 / 46 | 32 / 32 |
| Admin | 59 / 57 | 41 / 41 | 30 / 30 |
| TL0 newcomer | 68 / 66 | 54 / 53 | 36 / 36 |

The [statement-origin gate](artifacts/phase3/all-20261206-24414-10db8/sql-summary.json) covered 72 requests across the four arms. All **1,176 native executions** and **843 frozen Phase 2 executions** had qsql provenance and labels. 34 off-thread scheduler health probes were recorded separately. [`qsql check --json`](artifacts/phase3/qsql-check-final.json) reports **355 OK, zero warnings or failures** against the actual fixture. The result was independently re-read by `phase3/summarize.py`.

The SQL gate keeps and reports off-thread events; it excludes only an exact bare `;` from the scheduler’s `PostgreSQLAdapter#active?` connection probe, as proven by both stack frames. It rejects all other unlabelled physical work and any `sql.active_record` (including cache hits) or `sql.mini_sql` event on an alternate request. Prepared labels are recovered from the live prepared catalog. Native AR instantiation notifications are separately checked. The raw SQL inventory is retained locally and Git-ignored. The standalone modes reuse these checks, but each fresh process logs in again: rapid repeat runs can hit the fixture’s normal IP login limit (HTTP 429). Wait for that window rather than changing the limiter.

```bash
bash phase3/check.sh             # qsql check --json on core and plugin queries
bash phase3/run.sh parity       # bytes: three users × two pages × both native modes + Phase 2
bash phase3/run.sh zero-sql     # fail-closed statement provenance and AR-instantiation gate
bash phase3/run.sh all          # same-process four-arm timing, parity before and after
bash phase3/run.sh explain      # generic/custom and auto plan evidence
bash phase3/run.sh experiments  # renderer encoding and selector timings
```

See [harness commands](phase3/bench-plugin/README.md) and [the extension example](phase3/patches/0001-Add-native-Latest-page-source-and-compile-optional-t.patch). Ruby syntax, shell syntax, source diff checks, and vanilla Rails boot were also checked. The fixture and container were not rebuilt or restarted. All container work used the mandatory lease, after verifier handoff for mutations.

## Planner evidence

The four distinct labels below are suffixes of `TopicListData::TopicsQueries::Latest`; the member and newcomer exercise the same two shapes with different bind values. No mute branches were active on this fixture’s measured pages. [Saved full JSON plans and samples](artifacts/phase3/explain-20261206-23919-hjbstn/explain.jsonl) use actual request binds and Rails’ PG session. The final ordinary-boot fix changed none of the 355 compiled SQL texts.

Latest: 4 exercised / 288 compiled variant(s).
| User | Page | Variant | Generic planning / execution ms | Custom planning / execution ms | Buffers G/C | Auto generic/custom |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| qsql_viewer | P1 | `[first_page,no_definitions,restricted_categories,visible_only]` | 0.007 / 0.231 | 0.331 / 0.225 | 310 / 310 | 7 / 5 |
| qsql_viewer | P2 | `[no_definitions,restricted_categories,visible_only]` | 0.005 / 0.171 | 0.306 / 0.187 | 310 / 310 | 7 / 5 |
| qsql_steward | P1 | `[first_page,no_definitions]` | 0.005 / 0.158 | 0.255 / 0.175 | 306 / 306 | 7 / 5 |
| qsql_steward | P2 | `[no_definitions]` | 0.003 / 0.146 | 0.235 / 0.142 | 306 / 306 | 7 / 5 |
| qsql_newcomer | P1 | `[first_page,no_definitions,restricted_categories,visible_only]` | 0.007 / 0.210 | 0.327 / 0.172 | 278 / 278 | 7 / 5 |
| qsql_newcomer | P2 | `[no_definitions,restricted_categories,visible_only]` | 0.005 / 0.160 | 0.304 / 0.141 | 278 / 278 | 7 / 5 |
EXPLAIN ANALYZE: three discarded pairs, 15 alternating warmed samples per plan mode; auto is a fresh statement on the same lease.

The generic and custom plans do not always have identical nodes: the newcomer’s custom plan uses an anti hash join where the generic chose a nested-loop anti join; some generic plans add `Memoize` to the final topic lookup. On the fixture, shared buffer hits and row counts agree and there were no shared reads in warmed samples. The generic newcomer P1 executor was about 0.04 ms slower, but avoided about 0.32 ms of planning. Including planning, the generic arm wins in every exercised user/page cell. This is not evidence for different data cardinalities or the 284 shapes that this fixture did not exercise.

## Renderer alternatives and selector cost

The [encoding microbenchmark](artifacts/phase3/experiments-20261206-23975-hq97b4/renderer-alternatives.json) reused ordered field hashes captured from both real responses, measuring encoding only (nine rotated rounds of 300 page pairs). Median per body: `MultiJson` **0.121 ms**, direct `Oj.dump` compat **0.117 ms** (both pages byte-identical), `Oj::StringWriter` **0.120 ms** (neither page identical), Rails JSON **0.098 ms** (neither page identical), Ruby `JSON.generate` **0.140 ms** (neither page identical). Kept `MultiJson`: it preserves the normal encoder contract; the direct Oj difference is about 4 μs and not an end-to-end win worth depending on. The large measured gain is from replacing ActiveModel serializers and hydration, not swapping encoders.

The [isolated selector measurement](artifacts/phase3/experiments-20261206-23975-hq97b4/switch-cost.json) was **35 ns** empty control, **42 ns** with no header, and **782 ns** with the native header and already-leased connection, minus the same loop/call overhead in each case. The header adds under 1 μs against millisecond-scale requests. Initial lease acquisition is included in the full Rack timings, not isolated in that microbenchmark.

## Remaining prepends, integration gaps and hacks

| Remaining | Reason / limit |
| --- | --- |
| **No new production data-path prepends.** | The Phase 3 branch uses explicit methods and plugin loader registration. Existing upstream bundled plugin extensions are not removed or counted as Phase 3 additions. |
| Bench-only prepend on `Rails.application.call` | Selects the request-local backend before cookie lookup. The frozen Phase 2 arm still installs its existing request switch and its TopicQuery, TopicList, Category voting-cache, UserAuthToken, User, Guardian, Tag, PluginStore, SpamRule, Assign, Reactions/flags and Solved patches; they remain disabled on native requests. The frozen adapter’s six timing wrappers (serialization, TopicQuery, TopicList, relations, MiniSql and AR SQL execution) remain for comparison. |
| Bench-only measurement prepends | Temporary wrappers on PG wire calls, native `Page.load`, `Renderer.dump`, cookie lookup, `Qsql::DB#exec`, `Topics.statement_and_binds` and renderer object output. Installed only for SQL proof, the split, plans or encoder microbenchmarks; removed/inert during timed blocks. |
| Plugin extension is a page loader/field API, not a transparent relation emulator | Bundled Latest behavior is registered, but arbitrary legacy `:topic_query_apply_ordering_result`, `:topic_query_create_list_topics`, result filters and TopicList preload callbacks are not replayed. There is no native custom sort / arbitrary pre-pagination filtering API yet. Keep the native path opt-in until unsupported plugins/settings are detected or ported. |
| Scope guard and small legacy-wire shims | Global cookie-authenticated Latest JSON for the two pages only, not API/anonymous/shared-session/presence tracking, translated lists, arbitrary filters/order/category lists, nested-list presentation or theme-requested OP-like action fields. Localized and OP-like data fail closed. Native plugin field ordering depends on ActiveModel serializer declarations, and the renderer still has its own representation and media logic to keep aligned. |
| Explicit compatibility seams and warm-cache assumptions | The old AR stores/theme/auth and capability methods coexist with their native data sources; not every Rails method or cold cache in a different deployment was exercised. The benchmark’s one-off unprepared `Qsql::DB` wrapper lets both modes share one Rails PG lease without a second server connection. The statically loaded qsql dependency and opt-in harness are not a deployment/default-selection policy. |
| Different execution and cache work | Native skips the old preload machinery, batches more SQL and avoids many repetitive flag/emoji/cache lookups. It uses request-local values and existing cache helpers, not new result caches; Phase 3 does not claim byte-identical Redis call sequences. The report measures the combined query, row, plugin and renderer changes. |

## Local branches

- Discourse `qsql-topic-list`: `7eac4117acc644e5ab87259c508f6d95eebb65fb`; format patches exported from `ba3bd0d0d4` to [`phase3/patches/`](phase3/patches/).
- qsql `topiclist`: **`0f1f04b570a255db96e9650721008884c52a400e`**, not pushed. Added grouped marker replacements and fragments inside optional replacement SQL; competing parts that replace the same marker raise a definition error. SQL is compiled once and the per-call execution path is unchanged. README and tests updated; **51 tests / 386 assertions** passed.
