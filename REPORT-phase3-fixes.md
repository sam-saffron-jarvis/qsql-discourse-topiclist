# Phase 3 fix pass — correct selection or Active Record

## Changes

- **Latest ordering is now total.** Default-activity Latest uses `bumped_at DESC, id DESC` for unpinned topics and `pinned_at DESC, id DESC` for pins. AR applies the secondary key to the relations before their limits and offsets; native applies it inside both bounded selections and to the hydrated output. This is a deliberate **core AR behavior change**: rows with equal timestamps now have a defined order, not the order chosen by a particular PostgreSQL plan. Other lists retain the old pin-helper behavior.
- **Incompatible hooks fall back before native authentication.** The selector checks plugin-owned list and ordering modifiers, TopicList preloads (including poster-user IDs and association registrations), and the result-filter array. Plugin/hook ownership comes from the port registration, not an extension name match. The registry scan is cached until registration changes; the legacy results array can be modified in place, so that guard checks its length and the identity of the one ported voting callback without scanning it. The first fallback logs the plugin (or registration source if the legacy API lacks ownership) and hook. Detection is conservative: an unported registration can disable native even if the plugin is not currently enabled.
- **Unsupported renderer shapes take AR.** Localization, nested replies, and OP-like output no longer raise from the renderer. An OP-like plugin modifier is not invoked during preflight. Because themes and components can depend on the authenticated user, any installed theme with OP likes enabled disables native site-wide. The shape flag shares the distributed theme-cache invalidation; at a cache miss the selector refreshes it and uses AR for that request. The controller also leaves unsupported page options and absent viewers to the standard list code. The existing benchmark-only envelope restrictions (e.g. `Discourse-Present`) were not relaxed.
- **Extension contract and guide.** Duplicate names and field ownership collisions (including optional core fields) are rejected at registration; undeclared field output raises in development/test, and in production is discarded with a warning rather than merged. `lib/topic_list_data/AGENTS.md` describes all four files in the [Post Voting example](verify3/scratch.patch), including omission, legacy key order, boot loading, the qsql guard and checker file discovery.
- The benchmark harness adds three isolated regression modes and uses synthetic loopback login addresses without disabling or flushing the limiter. All Latest requests still use the usual loopback address. The zero-SQL harness snapshots native prepared statements through a currently checked-out Rails adapter (not raw connections remembered from requests); this fixed a catalog failure seen in the initial smoke run. That catalog read is outside observed requests and timing.

## Gates

| Gate | Result |
| --- | --- |
| `bash phase3/check.sh` | **355 OK**, no errors or warnings. |
| `bash phase3/run.sh parity` | **12/12 native** byte matches: member, admin, newcomer × P1/P2 × prepared/unprepared. **6/6** frozen Phase 2 control matches. All pages had 30 distinct topics and no overlap. |
| `bash phase3/run.sh zero-sql` | **72** traced requests including controls; **36** native requests and **1,176** native executions, all named/labeled qsql; zero AR (including query-cache hits), zero MiniSql, zero AR instantiations. Both native modes used **32/32** member, **30/30** admin, and **36/36** newcomer statements on P1/P2. Frozen Phase 2 also passed. |
| Regression: tied timestamps | **42** bumps tied across the boundary. **4/4** byte matches. AR and each native mode returned **60 distinct topics across the two pages**, up from the verifier’s 48 in native. Both native modes really ran on both pages (one native auth call, 32 qsql calls and zero AR events per request). Rollback restored all 42 timestamps and the original response hashes. The AR spec also tests tied pins. |
| Regression: registry-API legacy filter | Real `register_modifier` call excludes topic #5 in AR. **4/4** fallback responses matched AR byte-for-byte; HTTP 200, zero native-auth calls, zero qsql calls, and one warning naming the synthetic plugin and the hook. |
| Regression: OP-like serializer shape | **4/4** fallback responses returned HTTP 200 and the same bytes as AR (including `first_post_id`, `op_can_like`, and `op_liked`), not HTTP 500. Zero native-auth calls, zero qsql calls, and one warning naming the plugin and hook. |
| Focused Rails tests and lint | **141 examples, 0 failures** (`spec/lib/topic_query_spec.rb`, `spec/models/topic_list_spec.rb`, `spec/lib/topic_list_data/extension_spec.rb`). Syntax Tree and RuboCop passed on all committed Ruby changes; harness Ruby syntax and shell syntax passed. |
| Four-file worked example | Reapplied `verify3/scratch.patch` under the lease: **356 OK**, **12/12** native and **6/6** frozen byte matches; the new value was correct on **16 of 180** topic entries and omitted elsewhere. Removed the patch and verified a clean tree at the same head. |

The three regressions run with `bash phase3/run.sh regressions`. Saved bytes, hashes, fallback messages, physical-SQL summary, and environment snapshots are under [artifacts/phase3-fixes](artifacts/phase3-fixes/). The locally revalidated raw SQL trace is ignored by Git and was not pushed.

## Same-process retiming

One production Rails process (Ruby 4.0.10 + YJIT), real TL2-member cookie, retained fixture, local PostgreSQL, AR prepared statements off. **200 warmups per arm per page**, then **8 alternating rounds × 100 per arm per page** (3,200 timed full Rack requests; 800 per table row). Each arm occupied each within-page slot four times. No SQL instrumentation in timed blocks; initial and final body parity passed. Mini load (1/5/15 min) was **2.91/3.29/2.19 → 2.91/3.28/2.21** during warm-up and **2.91/3.28/2.21 → 2.75/3.12/2.23** during timing. CPU cap 6, RAM cap 12 GiB; no additional CPU throttling.

| Page | Arm | Median (ms) | p90 (ms) | Round medians (ms) | Objects/request | GC/1,000 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| P1 | AR + MiniSql | 38.40 | 45.44 | 36.93–41.14 | 63,246 | 133.75 |
| P1 | Native prepared | **4.37** | **5.63** | 4.16–4.88 | 9,605 | 27.50 |
| P2 | AR + MiniSql | 37.95 | 44.23 | 34.83–40.69 | 64,235 | 137.50 |
| P2 | Native prepared | **4.45** | **5.52** | 4.13–4.88 | 10,121 | 30.00 |

Native prepared remained **8.79× faster on P1 and 8.53× on P2** (median reductions of **88.6% / 88.3%**). The prior independent run was **4.05/4.05 ms native** and **34.61/34.12 ms AR** at a lower Mini load. Both arms were slower in absolute terms in this run. The relative speedup held and native statement counts did not increase; this short run did **not** isolate the incremental cost of the tie-breaker or preflight from differences between runs. The measured medians are not evidence of literally zero added overhead. See [raw timing rounds](artifacts/phase3-fixes/retime-20261206-29044-go7zsw/timed-rounds.jsonl).

## What remains

No variant, auth, permission or rollout redesign. This is still opt-in for the two benchmark pages, not approval to replace the AR path. Custom callbacks are run by AR, not ported; arbitrary direct monkeypatches or new serializer APIs outside the audited hooks have not been made discoverable. Theme eligibility deliberately prefers a coarse AR fallback over resolving a viewer’s theme before authenticating. No larger dataset, PgBouncer, unprepared retiming, or follow-up authorization audit was run in this pass.

Container `qsql-topic-list` is clean at `edd4f0137dfc1532664efcbf7b241a20880055ba`, with three commits on `7eac4117acc`. Re-exported all [12 numbered patches](phase3/patches/) and replayed them from `ba3bd0d0d4`; the resulting tree matched the container. The staged benchmark code matched the [local copy](phase3/bench-plugin/) by SHA-256. The qsql library and pin were unchanged. No container rebuild/restart, limiter change, or pushes to Discourse or qsql. All container calls went through the lease runner.
