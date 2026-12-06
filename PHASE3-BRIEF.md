# Brief: Phase 3 — a real qsql integration of the Discourse topic list

Read this whole file first, then `BRIEF.md` (container rules and the mandatory lease-runner command form), `REPORT-phase2.md`, `HANDOFF.md`, the Phase 2 code in `phase2/`, and the qsql README at `/home/agent/source/qsql/README.md`. If `REPORT-verify.md` exists, read it too. Keep `HANDOFF.md` current: one short page, rewritten at each milestone, plain sentences, for a fresh model with no context.

## Why this phase exists

Phase 2 proved the speed: authenticated `/latest.json` went from about 41 ms to 22 ms with prepared statements and 27 ms without. But it is a benchmark fork, not code anyone would be proud of. Sam's words: "I want to be proud of this. It must be fastest and super agent friendly." The Phase 2 problems, which this phase fixes:

1. **The CTE.** `LatestTopics` is an 80-line query that re-implements TopicQuery with about 25 switch binds in the style `NOT :flag OR ...`. It is hard to change, it ignores qsql's own optional-part mechanism, and it risks bad generic plans under prepared statements.
2. **It is a fork, not an integration.** Prepends patch Guardian, User, PluginStore, SpamRule, Assign, Solved, Reactions, Boards and PostActionTypeView. Each copies logic that drifts the day upstream changes.
3. **Serialization still pays AR costs.** Rows are turned into AR models (`instantiate`, `association(...).target =`) so the old ActiveModel serializers keep working. With prepared qsql, serialization (about 10.4 ms) now costs more than data access (about 8 ms).
4. **Smaller issues.** `Phase2.measure` timing spans woven into data code; `SELECT *` child queries; `instance_variable_set` on custom fields and ignored-user ids; the `@all_flags` memoization needs checking against the original.

## The goal

The authenticated Latest topic list, pages 1 and 2, served by a qsql-native code path that lives in Discourse and its plugins as if it had been merged: a proper data layer, a proper extension API for plugins, and a renderer that writes the JSON from qsql rows. It must be measurably faster than Phase 2, and it must be the kind of code an agent can open, understand and change correctly on the first try.

Same container (`qsql-topiclist` on Jarvis Mini), same fixture, same request, same three users (TL2 member, admin, TL0 newcomer), same two pages. Do not rebuild the fixture.

### 1. The Latest query, done properly

- Build the Latest query from qsql optional parts (`/*marker*/` + `.variant`) and fragments, so each viewer situation runs one static statement that contains only the clauses it needs. No `NOT :flag OR ...` switches. A handful of binds per statement, not 25.
- Decide variants from what changes the plan (logged in or not, has muted categories, has muted tags, tags enabled, and so on). Show the full list of variants the three users hit and a bounded total.
- Check plans: for each variant, run `EXPLAIN` with the generic plan and with custom plans against the fixture and record that prepared execution does not pick a worse plan. Put the evidence in the report.
- If qsql lacks something you need (for example composing several optional parts cleanly, choosing a variant from a hash, typed array binds), change qsql itself. See "qsql changes" below. Do not work around a qsql gap in Discourse code.

### 2. An integration, not prepends

- Work in the container's Discourse checkout (`/var/www/discourse`) on a local branch named `qsql-topic-list`. The bundled plugins live in the same repo; change them on the same branch.
- Put the core data layer in one clearly named place (for example `lib/topic_list_data/` or `app/data/`), with one module per domain (auth, access/permissions, topics, users, categories and tags) and named qsql queries in each.
- Give plugins a small, explicit extension API for the topic list, for example: register queries that load data for a page of topic ids, attach the result to topic rows, and declare the JSON fields they contribute. Port every plugin that Phase 2 touched (Solved, Assign, Topic Voting, Reactions, Boards, Events, AI gists, Policy and any others in the Phase 2 report) to that API in its own `plugin.rb` or files. A plugin should need no knowledge of qsql internals beyond writing its queries.
- Permission logic (category access, tag visibility, group membership and similar) should be a single qsql implementation that core calls, not a copy that lives next to the AR one in a prepend. Where AR and qsql versions must both exist during the benchmark, have them in the same file, next to each other, so drift is visible.
- The request switch for A/B timing stays (a header is fine) and must still cost nothing measurable. All benchmark-only code (switch, timing, capture) stays in the benchmark plugin `plugins/discourse-qsql-bench/`, not in the data layer.
- Leftover prepends are allowed only where Discourse has no seam and adding one would be out of proportion. List every one that remains and why.

### 3. Serialization, ported properly

- Render the topic list JSON straight from qsql rows. Do not instantiate AR models on the qsql path. Choose the fastest correct technique (for example a hand-written renderer per object type with precomputed field lists, writing hashes or JSON directly) and measure it against the alternatives you considered.
- Plugins contribute their fields through the extension API, with their include conditions, in the same order the existing serializers produce them.
- The JSON must stay **byte-identical** to the ActiveRecord path for 3 users × 2 pages × both qsql modes. This is the hard gate. Diff the real bytes and save the results.

### 4. Smaller issues

- Timing and capture instrumentation live only in the benchmark plugin. Use notifications or a qsql hook, not code inside data methods.
- Explicit column lists in every query. No `SELECT *`.
- No `instance_variable_set` or `instance_variable_get` on other objects.
- Check the `PostActionTypeView#all_flags` memoization against the original and fix it if it caches anything the original does not.
- Every remaining Phase 2 hack in `REPORT-phase2.md` is either gone or listed with a reason.

## Agent friendly, concretely

- `qsql check --json` passes for every query in the data layer and the plugins against the fixture database. Provide one command that runs it.
- One short `AGENTS.md` in the data layer directory: where things live, how a request flows, and a worked example of adding a field to the topic list from a plugin (query, attachment, JSON field, parity check). Keep it short; examples over prose.
- One command runs the parity gate (bytes for 3 users × 2 pages × both modes) and one checks that a qsql request issues zero AR and zero MiniSql statements. Both exit non-zero on failure and print what differed.
- Names say what things are. A fresh agent reading only the data layer, `AGENTS.md` and a plugin should be able to explain how the solved fields get into the JSON.

## qsql changes

- Make them in `/home/agent/source/qsql` on a local branch `topiclist` (not `main`), with tests in `test/qsql_test.rb` and README updates when behaviour changes. Run the test suite. Keep the qsql design rules: fastest, agent first, SQL is never built per call.
- In the container, load qsql from that branch (copy or clone it; pin the commit you used and record it).
- Do not push qsql. The parent reviews and pushes.

## Measurement

Use the Phase 1/2 protocol in `BRIEF.md` (one warm process, 200 warm-up requests per arm, at least 15 alternating rounds of 100 requests, medians, p90, round spread, objects, GC, statement counts, separate instrumented time split, load average and CPU cap recorded). Four arms in the same process, for both pages:

1. Original ActiveRecord path.
2. Phase 2 qsql, prepared (keep the Phase 2 code loadable as a frozen arm so the comparison is real).
3. Phase 3 qsql, prepared.
4. Phase 3 qsql, `prepare: false`.

The time split must show data access, PG only, serialization + JSON, and other for each arm. Name anything that differs between arms. The goal is that Phase 3 beats Phase 2 on both modes, with the largest gain expected in serialization. If something you tried was slower, keep it out and say what it was.

## Saving the work

- Commit to the `qsql-topic-list` branch in the container often. At each milestone, export `git format-patch` from `ba3bd0d0d4` to `/home/agent/work/qsql-topiclist/phase3/patches/` on Jarvis, copy the benchmark plugin to `phase3/bench-plugin/`, and commit and push the Jarvis work directory. That directory is a git repo whose remote is the **private** repo `sam-saffron-jarvis/qsql-discourse-topiclist`. Pushing to that repo is allowed. Pushing anywhere else is not. Do not commit raw `sql-requests.jsonl` or `redis-requests.jsonl` captures; `.gitignore` already excludes them.
- Never put credentials in that repo. Fixture cookies for the local dev users are fine.

## Order and milestones

1. Design first. Write `phase3/DESIGN.md` (one page at most): the data layer layout, the plugin extension API with one plugin example, the Latest variant scheme, the renderer approach, and the qsql changes you expect. Then build. Do not wait for approval; the parent reads it while you work.
2. Core path working with byte parity for the member on page 1, plugins disabled where they would change output only if needed for bring-up. Then plugins. Then all users and pages.
3. Measurement and `REPORT-phase3.md`: the four-arm tables, the time split, plan evidence, the variant list, remaining prepends and hacks, qsql changes, and what was slower and dropped. Lead with the before/after numbers.

## Rules

- **Container concurrency.** An independent verifier may still be running benchmarks in this container when you start. Until `/home/agent/work/qsql-topiclist/VERIFY-DONE` exists, do not modify anything in the container or restart processes in it; reading files through the lease runner is fine, and so is all work on Jarvis (design, qsql changes and tests). Check for the file before your first container change.
- Every container command goes through the lease runner exactly as in `BRIEF.md`. If it says busy, wait and retry. Never bypass it. Do not touch any other container or Mini workload. Do not remove or restart the container.
- You are a sol-high developer. You may spawn helpers if they genuinely speed things up (for example porting independent plugins in parallel once the extension API exists). Never set a model override outside `chatgpt:*`, `claude-bin:*`, `opencode-go:*` and `ollama:*`; any Claude Sonnet or Opus helper must be generation 5.5. Pass these rules on to every helper. Helpers must not run container commands at the same time as each other on the same files; coordinate.
- Run the cheapest real check first (Ruby syntax, qsql check, the parity command) before anything expensive.
- No public posting. No pushes except the private repo above.
- Honest evidence over speed. If something cannot be done properly, say so plainly instead of papering over it.
