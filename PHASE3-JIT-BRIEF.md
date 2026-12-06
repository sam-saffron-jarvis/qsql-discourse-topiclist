# Brief: switch native Latest to JIT variants and the qsql prepared-statement LRU

Read `BRIEF.md` (container rules and the mandatory lease-runner form), `HANDOFF.md`, `REPORT-phase3-fixes.md`, and `lib/topic_list_data/topics.rb` + `topics_queries.rb` on the container's `qsql-topic-list` branch (at `edd4f0137d`). Keep `HANDOFF.md` current (rewrite, do not append).

Sam: "Swap to jit and lru so we stop over preparing."

## What changed in qsql (already on public qsql `main` at `a024efe`, CI green; do not change qsql)

- `Query#variant(*parts)` is meant to be called per request in any part order; after the first call it is one Hash read. A variant compiles (one describe) on its first call, once per process. `boot!` no longer needs every combination.
- `qsql check` now checks every valid combination of optional parts itself (parts replacing the same marker are alternatives), up to `--max-variants` (default 4096). So the app no longer needs to enumerate a product for check coverage.
- `Qsql::DB.new(pg, prepare:, max_prepared: 1000)` / `Qsql.connect(..., max_prepared:)`: at most that many named statements stay prepared per connection; least recently used is closed (libpq 17 protocol Close, else `DEALLOCATE` when idle). `db.prepared` lists the prepared names, LRU first.

## Do

1. Vendor qsql `a024efe` into the container the same way the current pin is loaded; record the pin.
2. Delete `TopicsQueries::VARIANTS` and the product. `Topics.statement_and_binds` returns `TopicsQueries::Latest.variant(*parts)`. Nothing else in the variant scheme changes.
3. Set `max_prepared` explicitly where the native path wraps the leased Rails connection. Choose the value from evidence: count the distinct named statements one connection prepares across the whole parity + regression workload (all users, pages, mute/pin/ACL perturbations), then pick a cap with headroom and say why. Keep Rails' own `statement_limit` unchanged.
4. Update `lib/topic_list_data/AGENTS.md` if it mentions VARIANTS or the product; keep it short.
5. Re-run the gates: `phase3/check.sh` (must still report every Latest combination, i.e. 288 Latest statements, via qsql's own enumeration), parity (3 users × 2 pages × both modes), zero-SQL, and the three regression checks from the fix pass. All must pass.
6. Evidence for "stop over preparing", in one table: before (`edd4f0137d`) vs after, for one fresh production process: number of Latest statements compiled at boot, boot-time describe count and wall time for the native data layer, and named statements in `pg_prepared_statements` on the request connection after the full workload. Then a forced-eviction check: run the workload with `max_prepared` set small enough to evict (for example 8) and show parity still passes and the prepared count never exceeds the cap.
7. Short same-process re-timing, native prepared vs AR, both pages, at least 8 alternating rounds × 100 after 200 warm-up, with the production cap; also one arm with the small cap to show what eviction thrash costs. Record load and CPU cap.

## Done means

Commits on the container branch on top of `edd4f0137d`; patches re-exported to `phase3/patches/` (replace the set, numbered in order) and the bench plugin copy updated; `REPORT-phase3-jit.md` leading with the before/after table, then gates and timing; Jarvis work dir committed and pushed (private repo only, `git pull` first).

## Rules

Lease runner for every container command; never bypass it; no other Mini workloads; no container rebuild or restart; no pushes except the private repo; do not modify qsql. Use unique synthetic login identities or wait out the login limiter; do not disable it. You are a sol-high developer; helpers only with model overrides in `chatgpt:*`, `claude-bin:*`, `opencode-go:*`, `ollama:*`, Claude Sonnet/Opus only 5.5; pass these rules on. Honest evidence over speed.
