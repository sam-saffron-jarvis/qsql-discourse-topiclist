# Verification brief: qsql topic list port

You are an independent verifier, not the author. Be skeptical. Read in order: `BRIEF.md` (the original task and the mandatory lease-runner command form, which you must follow for every container command), `REPORT-phase1.md`, `REPORT-phase2.md`, `HANDOFF.md`, and the code in `phase2/` (it mirrors the container's `plugins/discourse-qsql-bench/`). All of these are in `/home/agent/work/qsql-topiclist/`. Same container (`qsql-topiclist` on Jarvis Mini), same fixture. Do not rebuild the fixture.

## Claims to test

The author claims that on authenticated `/latest.json`, qsql prepared cut the median from about 41 ms to 22 ms and qsql `prepare: false` to about 27 ms. They also claim byte-identical JSON for three users and two pages, and zero ActiveRecord and zero MiniSql statements on the qsql paths.

## What to do

1. **Parity, independently.** Re-run your own byte comparison for the three users and both pages, for both qsql modes against ActiveRecord. Use a capture you write yourself, not the author's harness, for at least one user and page.
2. **Hidden work differences.** Read the adapter and look for anything the qsql path skips that the ActiveRecord path does, or anything it caches that ActiveRecord would not. Candidates include auth token rotation and `seen_at` writes, `UserAuthToken` updates, `last_seen` or visit tracking, DiscourseEvent triggers, modifiers and plugin callbacks, `Guardian` checks, and request-local memoization. Also check whether qsql uses a different connection, a different `search_path` or different session settings. Report each difference with file and line, and say whether it matters for timing.
3. **Attribute the gain (the most important part).** The port also rewrote the SQL: 61 statements became 46, with merged and batched queries. Add a fourth arm, **"same SQL through ActiveRecord"**: the author's adapter, with the same rewritten SQL text and the same model hydration, but executing each statement through ActiveRecord's connection (`ActiveRecord::Base.connection.exec_query` or `select_all` with binds, with prepared statements off as in production) instead of qsql. Keep everything else identical. It must still produce byte-identical JSON. This arm separates the effect of the query rewrite from the effect of qsql itself.
4. **Re-measure all four arms** in one warm process, alternating per the protocol in `BRIEF.md`: ActiveRecord original, same SQL through ActiveRecord, qsql `prepare: false`, qsql prepared. Use at least 15 rounds of at least 100 requests per arm per page, with warmup. Report median, p90, round spread, allocations, statement counts and Mini load.
5. **Verdict.** State which of the author's claims held, which did not, and how much of the gain belongs to (a) the query rewrite and (b) qsql versus ActiveRecord on the same SQL, plus (c) prepared versus unprepared.

Write `REPORT-verify.md` in `/home/agent/work/qsql-topiclist/` with raw results under `artifacts/verify/`, and finish with a concise report.

## Rules

Same rules as `BRIEF.md`. You are a sol-high developer; any helpers may only use `chatgpt:*`, `claude-bin:*` (Sonnet or Opus generation 5.5 only), `opencode-go:*` or `ollama:*`. Nothing is committed or pushed. Do not touch anything outside the `qsql-topiclist` container and this directory. Do not modify the author's Phase 2 files in place; copy anything you change into a separate `verify/` area, in the container and on Jarvis.
