# Phase 1: Discourse `/latest.json` baseline on Jarvis Mini

## Setup and what differs from a live site

- Existing `qsql-topiclist` dv container, Discourse `ba3bd0d0d47622cf8a9d216d1d935cf93aaec41d`, Ruby 4.0.10 + YJIT, Rails/Active Record 8.1.4.1, pg 1.7.0, MiniSql 1.6.0, Rack 2.2.25, PostgreSQL 18.7 and Redis 8.0.2. The 6-CPU / 12-GiB cap is unchanged; no host, image, or other container was changed. All container operations used the brief's exclusive runner.
- Rails ran in `production`: eager loading and class caching on, reloading and Rack Mini Profiler off, normal production middleware and logging. The dedicated, freshly migrated `discourse_qsql_production` database has **2,635 applied migration versions, zero pending**. Active Record used the `discourse` role over the Unix socket `/var/run/postgresql` (5432), pool 8, connect timeout 5 s, idle/reaping interval 30 s, advisory locks on, and `prepared_statements: false` both configured and effective. There was **no PgBouncer**. Dedicated local Redis logical DBs: 9 (Rails/Discourse), 10 (Sidekiq), 11 (Message Bus); no production Sidekiq consumer or unrelated users hit this site.
- A single production Rails runner called `Rails.application.call(env)` with a new Rack environment each time. It obtained CSRF and logged in through the real `/session.json` endpoint, then replayed the `_t` auth cookie (not an API key or an injected current user). It verified HTTP 200 JSON and the `X-Discourse-Username` value on every measured request, consumed/closed bodies, and parsed/validated representative responses outside timing. The paths are `/latest.json` and `/latest.json?page=1` (zero-based; page 2), no page-size override. The TL2 viewer is not staff and belongs to the restricted category group; the TL0 newcomer does not. Anonymous response caching was not exercised.
- No browser, TLS, reverse proxy, HTTP socket/worker scheduling, frontend build, CDN/object storage, production background workers, or remote integrations were used. Nothing precompiled was required for these JSON routes; Rails static serving and Sprockets runtime compilation were off. The JSON XHRs used loopback, so the default RequestTracker private-IP exemption applied, not a custom middleware/rate-limit override. Dev Rails/Ember were quiesced; a preexisting detached dev Sidekiq process was left alone and remained on the development database/Redis, not the production fixture. Outbound mail was disabled; AI gists were seeded with synthetic text and a loopback-only model configuration, never generated remotely. This is a small/warm, single-user, single-worker application benchmark on a shared host, not a throughput or tail-latency estimate for a busy production forum.
- The seeded Foundation theme opts into topic excerpts and 320×180 / 640×360 thumbnails. The tiny local `discourse-qsql-bench` plugin only opts into the existing Reactions topic-list hook, normally dormant on a stock list; it does not replace a query or serializer. This deliberately measures a plugin-rich configuration rather than the untouched default install.

## Fixture and response checks

`seed.rb` is deterministic in content, ordering inputs, random selection and fixture dates. `rebuild-phase1.sh` recreates only this benchmark database and its three dedicated Redis DBs. The fixture has **100 topics, 780 posts (1–42 per topic), 30 users** (TL0–TL3, one admin), seven added categories including three subcategories and one group-restricted category (nine topics), 14 tags, 589 like actions, 91 viewer topic-user rows (17 muted, 32 regular, 25 tracking, 17 watching), 15 bookmarks, three pinned topics (two global), 21 topics with real local images (four unique images and 12 thumbnail records), 25 solved topics, 25 assignments, 176 topic votes, eight post votes, 34 reactions, seven polls/21 ballots, nine events, four policy posts, 20 AI gists and 12 board cards. Stock seed records are retained; the stock welcome topic occupies one slot on page 1.

Both pages have 30 distinct topics with no overlap. For pages 1/2 respectively: **2/3** restricted topics, **2/0** global pins, **5/4** bookmarked, **7/6** with optimized thumbnails, **8/9** accepted answers, **5/7** assignment statuses, **13/16** votable, **3/2** post-voting, **3/2** event dates, **6/6** nonempty gists, **2/2** board memberships, and OP Reactions fields on both pages (including 6/6 with non-like emoji). Poll and policy records exercise fixture content but their dedicated fields are on the topic/post view, not this list. Muted topics are deliberately filtered from Latest, not missing from the database.

## Plugins

All **47 bundled plugins loaded**; **35** enabled by site setting. The local benchmark opt-in is the 48th loaded / 36th enabled. **Bold** marks a direct `/latest.json` query, preload, or JSON integration. *Italic* marks a related filter/list or frontend component, not a direct JSON hook in this request. See `artifacts/fixtures.json`, `artifacts/setup.json`, and the pinned-source search in `hooks.log`.

| Enabled plugin | Topic-list behavior |
| --- | --- |
| automation | No direct Latest JSON hook found |
| blog | Blog UI/configuration; no direct Latest JSON hook found |
| **boards** | `TopicList.on_preload` looks up readable boards/ACLs and preloads cards, columns and boards; `board_memberships` |
| chat | Chat navigation, channels and events integration; no Latest list-item hook found |
| checklist | Post rendering |
| *discourse-adplugin* | Client ad outlets (`after-topic-list-item`, topic-list top); no ad credentials or list SQL |
| discourse-affiliate | Post/link processing |
| **discourse-ai** | `:topic_query_create_list_topics` preloads `ai_gist_summaries`; `ai_topic_gist` via agent permission check |
| **discourse-assign** | `TopicList.on_preload` for direct/indirect assignments, assigned users/groups and status; item fields including `can_assign`; separate `:assigned` filter and conditional list-level `assigned_messages_count` |
| discourse-cakeday | No direct list hook found |
| discourse-chat-integration | No direct list hook found |
| discourse-data-explorer | No direct list hook found |
| discourse-details | Post rendering |
| **discourse-events** | Registers three `TopicList` custom fields; `ListableTopicSerializer` emits event dates/all-day; category-only `:order_by_event_date` and event filter not activated by plain Latest |
| discourse-gamification | No direct list hook found |
| discourse-graphviz | Post rendering |
| discourse-lazy-videos | Post rendering |
| discourse-local-dates | Post rendering |
| discourse-math | Post rendering |
| discourse-narrative-bot | No direct list hook found |
| discourse-policy | Post serializer/cooked hook, no direct list hook |
| **discourse-post-voting** | `TopicListItemSerializerExtension` emits `is_post_voting` from the topic subtype |
| discourse-presence | No direct list hook found |
| **discourse-reactions** | `TopicList.on_preload` for first-post reactions; `op_reactions_data` (both gated by the opt-in modifier) |
| discourse-rewind | No direct list hook found |
| discourse-rss-polling | No direct list hook found |
| **discourse-solved** | `register_topic_preloader_associations` for solved rows and answers, `register_topic_list_preload_user_ids` for answer authors, answer mixin and `:solved` filter |
| *discourse-templates* | Adds category/private-template `TopicQuery` methods; not called by Latest |
| **discourse-topic-voting** | `TopicQuery.results_filter_callbacks` add per-viewer vote subquery and vote-count preload; `can_vote`, `vote_count`, `user_voted`; also alternate filters/sorts |
| discourse-user-notes | No direct list hook found |
| *discourse-workflows* | Uses a subclass of `TopicListItemSerializer` in workflow event payloads; no live list hook found |
| footnote | Post rendering |
| live | No direct Latest JSON hook found |
| poll | Post/topic-view fields and loaders, not a direct list hook |
| spoiler-alert | Post rendering |
| **discourse-qsql-bench** (local) | Only registers `:include_discourse_reactions_data_on_topic_list`; no SQL of its own |

Loaded but disabled: `discourse-apple-auth`, `discourse-captcha`, `discourse-github`, `discourse-login-with-amazon`, `discourse-lti`, `discourse-microsoft-auth`, `discourse-oauth2-basic`, `discourse-openid-connect`, `discourse-patreon`, *`discourse-subscriptions`* (client topic-list styling), `discourse-zendesk-plugin`, *`styleguide`* (developer-only topic-list examples). No third-party services were configured.

## Measurement and query evidence

One warm production process (PID in `run.json`), **200 warm-up requests per page**, then **15 rounds × 100 timed requests per page** (1,500 per page, 3,000 total). Page order alternated P1→P2, then P2→P1. These are two page workloads on the **same** existing path, not A/B implementations. Timed requests had no benchmark SQL/cache observers. Latency is end-to-end through the in-process harness, including Rack env/cookie handling, response body consumption and close, but not JSON parsing in the harness. Allocations and GC are process-wide GC counter deltas around each block. All recorded collections were minor. The P1 and P2 response bytes matched their respective before/after captures exactly; the SQL and Redis passes did not change the result.

| GET | Median | p90 | Round medians (min–max; spread) | Allocated objects/request | GC/1,000 requests | PostgreSQL statements/request |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `/latest.json` | **39.68 ms** | **48.70 ms** | 36.40–47.35 ms; 10.95 ms | 63,113 | 66.7 | **61** |
| `/latest.json?page=1` | **39.55 ms** | **49.02 ms** | 35.66–47.68 ms; 12.02 ms | 64,082 | 67.3 | **60** |

A separate lightweight instrumentation pass (20 requests per page, PG call spans only) measured **9.26 ms in PG vs 25.21 ms outside PG** on P1 and **9.53 ms vs 25.62 ms** on P2 (separate medians; they need not sum to the median request). PG is client-side driver wall time, including local round trip and result transfer, not server-only execution time. The lightweight pass also sees incidental off-thread connection checks. The separate full-stack inventory (20 more requests per page) identifies these as bare `;` calls from `Scheduler::Deferrable#do_work`/connection verification (9 P1 windows, 5 P2 windows); no other off-thread SQL was observed during those windows. Counting only request-thread SQL, the full trace measured **10.00/9.45 ms** median PG time on P1/P2 (mean **10.65/10.12 ms**). Its outside-PG residual (34.20/31.96 ms) includes substantial trace/backtrace overhead and is not the timing baseline. Do not subtract one pass's SQL median from another pass's request median.

| Run set | Mini load avg 1 / 5 / 15 min before → after | CPU cap (`cpu.max`) |
| --- | --- | --- |
| Login and smoke | 5.54 / 4.30 / 3.56 → 5.54 / 4.30 / 3.56 | `600000 100000` (6 CPUs) |
| Warmup | 5.54 / 4.30 / 3.56 → 4.82 / 4.21 / 3.55 | same |
| Timed | 4.82 / 4.21 / 3.55 → 3.80 / 4.02 / 3.56 | same |
| SQL split | 3.80 / 4.02 / 3.56 → 3.58 / 3.97 / 3.54 | same |
| SQL inventory | 3.58 / 3.97 / 3.54 → 3.58 / 3.97 / 3.54 | same |
| Redis/cache inventory and final verification | 3.58 / 3.97 / 3.54 → 3.58 / 3.97 / 3.54 | same |

Load is the Mini's `/proc/loadavg` as observed inside the container; CPU cgroup stats showed no added throttled periods during these windows. Four other Mini deflaker leases were active during the benchmark. The round spread is more informative about noise than the small difference between the two page medians.

### Which code sent SQL

Each page hit PostgreSQL via **58/57 uncached Active Record events plus three MiniSql calls**. Active Record also emitted **5/4 request-local query-cache hits** (category/secure-category IDs and one category custom-field lookup on P1), which did not touch PG. The MiniSql calls were core `Tag.top_tags` and two Reactions aggregates. The full inventory includes SQL literally as executed, call sites, chronological ordering and timings for all 40 warm traces. Dynamic literals (e.g. auth cutoff time) can give multiple exact SQL strings at one code location.

| Triggering code | SQL calls P1/P2 | What it did |
| --- | ---: | --- |
| Core | 24 / 24 | `UserAuthToken` and acting user; `ThemeResolver` user options; Guardian category/group and tag permission queries; muted category/tag and per-user topic/category state; posters, first posts, uploads/thumbnails, topic tags, and MiniSql top tags |
| Core `TopicQuery` + AI / Topic Voting | 4 / 4 | Pinned and unpinned branches each do a distinct-ID query and row fetch. AI's included gists appear as `LEFT OUTER JOIN ai_summaries`, enabling this eager-loading shape; Topic Voting adds the correlated per-user vote expression to the row fetch. About 3.12/3.20 ms mean PG time combined. |
| Solved | 11 / 10 | Answer-author lookup, solved and answer association preloads, and 8/7 category custom-field reads triggered by `TopicAnswerMixin`'s category test |
| Reactions | 8 / 8 | First-post action/reaction/user preloads, ignored-user lookup, plus two MiniSql aggregates |
| Assign | 7 / 7 | Assign permission groups, assignments, types/targets and user/group resolution |
| Boards | 4 / 4 | Readable board ACL, cards, board and column loads |
| Topic Voting (standalone preloads) | 2 / 2 | Vote-count preload for the pinned and unpinned fetches |
| Events | 1 / 1 | Core `TopicList` custom-field preload for the three event fields |

Post Voting emits its subtype flag without extra SQL. No warm SELECT against `site_settings` or `ai_agents` was observed. The inventory is about the baseline as run, not a claim about different site settings, themes or cold starts.

### Cache work outside PostgreSQL

- Redis tracing saw **81/84 request-thread commands** (P1/P2) per request: **79/82 GETs**, **1 EXISTS**, **1 LLEN**. **76/80 GETs** were `PostActionTypeView#all_flags` through Discourse's Redis-backed `Cache#fetch` (flag definitions, no corresponding flags SQL). One more P1 GET was `Emoji.denied` for the stock welcome topic's emoji title. The remaining two GETs check staff-write and PG read-only mode; EXISTS checks site read-only mode, and LLEN checks the cookie-auth failure limiter. Summed Redis middleware durations were approximately **1.22/1.14 ms** median; this is a separate trace, not part of the timed runs. There were no Rails `cache_*.active_support` events for these reads because Discourse's `Cache` bypasses Rails cache instrumentation. No anonymous response-body hit was observed. Cache command names and callers, not keys or values, are in the raw trace.
- Warm in-process state visible from source and the absence of matching physical SQL includes the per-site `SiteSetting` map, resolved Foundation theme modifiers in `Theme.cache` (`DistributedCache`'s local copy), Topic Voting's allowed-category distributed cache, AI agent records in `DiscourseAi::MultisiteHash`, and boot-loaded plugin/I18n configuration. Request-local memoization includes current user, Guardian category permissions, featured-user lookups and serializer objects; the first database reads for these are still counted. Periodic secret validation and background Message Bus/cache traffic are not represented as per-request reads in the short request-thread Redis capture.

### Evidence and repeatability

- [Query inventory](QUERY-INVENTORY.md); raw [`sql-requests.jsonl`](artifacts/results/all/sql-requests.jsonl), [`sql-summary.json`](artifacts/results/all/sql-summary.json), [`sql-split-requests.jsonl`](artifacts/results/all/sql-split-requests.jsonl), [`cache-requests.jsonl`](artifacts/results/all/cache-requests.jsonl).
- [Timed raw rounds](artifacts/results/all/timed-rounds.jsonl), [summary](artifacts/results/all/timed-summary.json), [runtime](artifacts/results/all/run.json), and per-stage `*-environment.json` snapshots. [Page 1 body](artifacts/results/all/P1.json) and [page 2 body](artifacts/results/all/P2.json), plus matching `*-after.json` files.
- [Production verification](artifacts/setup.json) and [fixture manifest](artifacts/fixtures.json); `artifacts/phase1.tar.gz` is an export of the raw container evidence. `python3 summarize-phase1.py` reproduces the inventory rollup and cross-checks the protocol, timing statistics and statement counts. `bash run-phase1.sh smoke` and `bash run-phase1.sh all` use the mandatory container lease; `bash collect-phase1.sh` exports results through it. `bash rebuild-phase1.sh` is destructive **only** to the dedicated fixture and is unnecessary for a rerun. Raw files remain private to the workspace.
- The pinned checkout has no tracked code modifications (`git diff --check`, clean `git status --short`). The benchmark files are in the checkout's ignored plugin directory. No commits, pushes, port, or Phase 2 work were performed.
