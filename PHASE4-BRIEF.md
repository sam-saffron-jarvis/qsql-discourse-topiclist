# Brief: Phase 4 — move native Latest onto qsql `main` (pool/Rails/instrumentation/pipelines)

Read `BRIEF.md` (container rules and the mandatory lease-runner form), `HANDOFF.md`, `REPORT-phase3-jit.md`, the container branch `qsql-topic-list` (at `d176082b99`, patches in `phase3/patches/`), and the qsql README at public `main` `0382310` (local clone `/home/agent/source/qsql`; do not modify qsql). Keep `HANDOFF.md` current (rewrite, do not append).

qsql `main` now has, in short:
- `require "qsql/rails"`: Railtie; `Qsql.with { |db| }` leases ActiveRecord's connection; write guard (`ActiveRecord::ReadOnlyError`); query discovery by `config.qsql.query_globs`; boot after initialize; `rake qsql:check` / `qsql:check:json` without booting the app.
- `Qsql.subscribe` events, bridged to `ActiveSupport::Notifications` as `sql.qsql`.
- `db.unprepared`: unnamed execution on the same connection and shared state.
- `db.pipeline { |p| h = p.call(Q, ...) }` then `h.value`: independent statements in one round trip.
- `many(...).index_by(:col)` / `.group_by(:col)` build the Hash while reading; `.skip_if_empty(:ids)`.
- `Qsql::Pool` (not for this Rails app; Rails uses the AR lease).

## Do

1. Vendor qsql `0382310` the same way as the current pin; record it.
2. Replace the branch's home-grown equivalents with qsql's:
   - Use `qsql/rails` with globs covering `lib/topic_list_data/*_queries.rb` and the plugins' `*_queries.rb`. Remove the 26 `if defined?(Qsql)` guards, `TopicListData.load_queries!`, and the hand-written read-only handling in `auth.rb` where qsql's guard now covers it.
   - Replace `phase3/check.sh`'s `git grep` discovery with `rake qsql:check:json` (keep a thin wrapper script for the lease runner).
   - The bench plugin's SQL proof and time split must use `sql.qsql` / `Qsql.subscribe`, not prepends on `Qsql::DB`.
   - Replace the bench's second unprepared wrapper (`WeakKeyMap`) with `db.unprepared`.
   - Use `index_by` / `group_by` / `skip_if_empty` where it removes code; don't force it.
3. Pipeline `Page.load`: after the Latest query, send every independent read (topic users, dismissed, first posts, categories, category users, tags, nested, and each plugin loader's reads where they depend only on page ids) in as few round trips as is clean. Plugin loaders need a way to contribute pipelined reads through the extension API (for example a `queue(page, pipeline)` phase returning handles, then a `load` phase reading them); keep the API small and document it in `AGENTS.md`. Count round trips per request before and after.
4. Gates: `rake qsql:check:json` (all statements incl. 288 Latest combinations), parity (3 users × 2 pages × both modes), zero-SQL (now via `sql.qsql`), the three regression checks, focused Rails specs. All must pass.
5. Measure, same process, alternating, ≥200 warm-up and ≥8 rounds × 100 per arm per page: AR, Phase 3 native (`d176082b99` behaviour if you can keep it loadable; otherwise say so), Phase 4 native prepared, Phase 4 native unprepared. Then the same four arms with PostgreSQL reached over TCP through a small delay proxy injecting a realistic RTT (0.3 ms; report what you measured), since production Postgres is not on a Unix socket — that is where pipelining should matter. Report medians, p90, round trips and statements per request, and load/CPU cap.

## Done means

Container branch commits on top of `d176082b99`; patches re-exported to `phase3/patches/` (replace the set, numbered); bench plugin copy updated; `REPORT-phase4.md` leading with the Unix-socket and TCP+RTT tables, then round trips, gates, and code removed (line counts); Jarvis work dir committed and pushed (private repo only, `git pull` first).

## Rules

Lease runner for every container command; never bypass it; no other Mini workloads; no container rebuild or restart; no pushes except the private repo; do not modify qsql (if qsql has a bug, write a minimal repro in `REPORT-phase4.md` and work around it locally, clearly marked). Use unique synthetic login identities or wait out the login limiter; do not disable it. You are a sol-high developer; helpers only with model overrides in `chatgpt:*`, `claude-bin:*`, `opencode-go:*`, `ollama:*`, Claude Sonnet/Opus only 5.5; pass these rules on. Honest evidence over speed.
