# Brief: Discourse topic list, ActiveRecord baseline vs qsql port

Read all of this before doing anything. Keep `/home/agent/work/qsql-topiclist/HANDOFF.md` up to date at every phase boundary: one short current-state page, rewritten (not appended), plain sentences, written for a fresh model with no context.

## What Sam asked for

"On jarvis mini in a dv container, benchmark a real looking topic list (you can swap the container to prod config first). First baseline, then re-implemented in qsql. You will need to populate 100 topics and enable a lot of plugins. I want to know before/after. Every query needs to be ported to qsql, and plugin interfaces may need hacking."

qsql is Sam's new data access layer: https://github.com/sam-saffron-jarvis/qsql. A local clone with README, examples and tests is at `/home/agent/source/qsql`. Read its README first. Its founding rules are that it is the fastest and that it is made for agents.

## The container

- Host: Jarvis Mini (`sam@jarvis-mini`). Container: **`qsql-topiclist`**, image `ai_agent` (dv). It is already started and capped at **6 CPUs and 12 GiB**. `nproc` inside says 32; ignore that and use at most 6 workers.
- Inside: Discourse at `/var/www/discourse`, commit `ba3bd0d0d4`, Ruby 4.0.10, user `discourse`, PostgreSQL and Redis run under runit. Around 45 plugins are bundled in `plugins/`. Network access works.
- This container belongs to this task. You may change anything inside it. Do not touch any other container, the host, images, or other Mini workloads. Do not remove or restart the container; ask the parent if you think that is needed.

## How to run commands in it (mandatory)

Mini is a shared machine with a cooperative lease system. Every command in the container must go through the lease runner. Use exactly this form from your shell on Jarvis:

```bash
DV=/home/agent/.config/term-llm/skills/dv/scripts
"$DV/dv-mini" task --resource container:qsql-topiclist --cpu 1 --ram-gib 1 \
  --purpose "qsql topic list: SHORT DESCRIPTION" -- \
  docker exec -u discourse -w /var/www/discourse qsql-topiclist bash -lc 'COMMAND'
```

- Use `-u root` only when you truly need root inside the container.
- The lease is exclusive per container. If you get a "busy" result, another command of this task is still running: wait and retry. Never bypass the runner with raw ssh/docker, never edit lease state, never use `jarvis-mini-ops resolve` or `interrupt`.
- To move files, use `docker exec -i ... bash -lc 'cat > /path'` with stdin from your Jarvis shell, or `git clone` from GitHub inside the container. Keep your scripts in the container under `/var/www/discourse/plugins/discourse-qsql-bench/` (or similar) and keep copies of anything important on Jarvis under `/home/agent/work/qsql-topiclist/`.
- Shell calls have a 3600 second ceiling. Split long work into steps.
- Mini is shared with other jobs (currently four Discourse deflaker containers using about 20 CPUs). Timing will be noisy. That is why the measurement protocol below alternates A and B in the same process.

## Phase 1: production setup, data, baseline

1. **Production config.** Run Discourse with `RAILS_ENV=production` against a dedicated production database in the container's PostgreSQL, fully migrated, with every bundled plugin loaded. Use production settings the way a real self-hosted Discourse runs them: eager loading, class caching, YJIT on (`RUBY_YJIT_ENABLE=1`), no rack-mini-profiler, no development middleware. Precompiled frontend assets are not needed if JSON endpoints work without them; say what you did. Record exactly what differs from a real production install. Record the ActiveRecord database config in effect, especially `prepared_statements`.
2. **Plugins.** Enable a lot of plugins through their site settings, prioritising every plugin that touches the topic list (for example solved, assign, topic voting, reactions, AI gists or summaries, events or calendar, policy, post voting, chat if it adds anything, data explorer is irrelevant). Find out which plugins add topic list serializer fields, preloads (`TopicList.preloaded_custom_fields`, `register_topic_preloader_associations`, `add_to_serializer(:topic_list_item, ...)`, `TopicQuery` modifiers, `on(:topic_list_...)` and similar). List them in the report.
3. **Data.** About 100 topics that look real: several categories including subcategories and one restricted category, tags, roughly 30 users at different trust levels, a realistic spread of posts per topic, likes, read state and notification levels for the benchmark user, bookmarks, pinned topics, solved answers, assignments, votes, polls, events and whatever else the enabled plugins show in the list. Some topics should have images so thumbnails appear. Make the data deterministic and scripted so it can be rebuilt.
4. **The request.** `GET /latest.json` for a logged-in regular member (not admin, not anonymous), authenticated by a real session cookie, through the full Rack stack in process (`Rails.application.call(env)`), with the default page size. Also capture page 2. Anonymous is out of scope because production serves it from the anonymous cache.
5. **Query inventory.** Capture every SQL statement the warm request runs: the SQL, the count, the time, and a short Ruby backtrace showing which code (core or which plugin) issued it. This includes authentication, current user, site settings, category, tag, group and plugin lookups. Save it as a file. Also note what the request reads from in-process caches or Redis without touching PostgreSQL.
6. **Baseline numbers.** Use the measurement protocol below. Stop after Phase 1, write `REPORT-phase1.md` next to this brief, update `HANDOFF.md`, and report back to the parent with the numbers, the plugin list and the query inventory summary.

## Phase 2: port every query to qsql (only when the parent says go)

- Put qsql into the container from GitHub (pin the commit) and load it in production. If qsql itself needs a change, make it in the container copy and save the change as a patch file on Jarvis. Do not push anything.
- Implement a qsql path for the same request. It goes through the same Rack stack and middleware. A request header or parameter may select the path, but the switch must cost nothing measurable.
- **Every SQL statement in the qsql request must be issued through qsql.** Prove it with the same capture as Phase 1: zero statements from ActiveRecord, every statement carrying a `/* Module::Name */` qsql label. Authentication and plugin queries count. Hack plugin interfaces where needed and list each hack.
- Reuse existing serializers if row objects can satisfy them. Otherwise write a renderer. Either way the JSON must be **byte-identical** to the ActiveRecord path for the benchmark user on page 1 and page 2, and for at least two other users (an admin and a new user without access to the restricted category). Diff the actual bytes and store the comparison.
- Do not cache results that ActiveRecord would not cache. Same freshness, same permissions.

## Measurement protocol (both phases)

- One warm production process. Warm each path with at least 200 requests first.
- Alternate the two paths in rounds within the same process (A then B, then B then A), at least 15 rounds of at least 100 requests each. In Phase 1, where there is only one path, still use rounds.
- Report per path: median and p90 request time in milliseconds, the spread of round medians, objects allocated per request, GC count per 1000 requests, SQL statement count, and SQL time versus everything else. Get the SQL time split from a separate instrumented run, not from the timed run.
- Measure qsql both with prepared statements and with `Qsql.connect(pg, prepare: false)`. Discourse production commonly runs behind pgbouncer with prepared statements disabled, so both numbers matter.
- Record the Mini load average and the container CPU cap with every run. Keep raw results files.
- Before interpreting any number, make sure the two paths do identical work (same JSON, same permissions, same data). If something differs, name it.

## Rules

- You are a sol-high developer. You may spawn helpers if it truly helps, but never set a model override outside `chatgpt:*`, `claude-bin:*`, `opencode-go:*` and `ollama:*`. Any Claude Sonnet or Opus helper must be generation 5.5. Pass these rules on to any helper.
- Nothing is committed or pushed anywhere. No public posting. No changes outside the `qsql-topiclist` container and `/home/agent/work/qsql-topiclist/` on Jarvis.
- Honest evidence over speed. If something cannot be ported or measured fairly, say so plainly rather than papering over it.
