# Verification brief: Phase 3 native Latest

You are an independent verifier, not the author. Be skeptical: the claim is large. Read `BRIEF.md` (container rules and the mandatory lease-runner command form, which you must use for every container command), `PHASE3-BRIEF.md`, `REPORT-verify.md` (how the Phase 2 verification was done), `REPORT-phase3.md`, and `phase3/` (harness, `phase3/patches/`, `phase3/bench-plugin/`). The Discourse branch `qsql-topic-list` is checked out in the container at `/var/www/discourse`. A read-only copy with the patches applied is at `/home/agent/worktrees/qsql-phase3-review` on Jarvis.

## The claim

Authenticated `/latest.json` P1/P2: original ActiveRecord 33.4 / 34.1 ms, frozen Phase 2 prepared 17.6 / 17.9 ms, Phase 3 native prepared 4.00 / 4.01 ms, native `prepare: false` 8.25 / 8.50 ms. Serialization went from about 10.2 ms to 1.4 ms. Byte-identical JSON for 3 users × 2 pages × both modes; zero ActiveRecord and MiniSql statements; 32 statements instead of 46.

## What to do

1. **Parity, independently.** Write your own capture, not the author's harness, and compare raw bytes for the three users and both pages, both native modes against ActiveRecord. Then try to break parity cheaply with fixture-preserving request-level changes that the native path claims to support (for example, a different viewer state you can set and fully restore, such as muting a category or tag for the member, a pinned topic dismissed, a cleared pin). Restore every change and prove the restore. Report each case. If the native path fails closed (refuses and falls back or errors) rather than producing wrong JSON, say so; wrong JSON is the serious finding.
2. **Timing, independently.** Your own same-process alternating measurement of the four arms (original AR, frozen Phase 2 prepared, native prepared, native unprepared), both pages, at least 15 rounds × 100 requests after 200 warm-up requests per cell. Report medians, p90, round spread and objects per request, with Mini load and the CPU cap.
3. **Hidden work.** Find anything the native path skips, defers, caches across requests or does off the request thread that the ActiveRecord path does on it. Check Redis reads, background jobs enqueued (thumbnails, etc.), MessageBus, DiscourseEvent triggers, session/cookie refresh, rate limiters, and modifiers. Check that the timing harness measures the full Rack call for every arm in the same way. If 4 ms is partly an artifact, find it.
4. **Code and agent friendliness.** Review the patches as a senior Discourse engineer would. Is the plugin extension API sound? Is there drift risk between the AR and native permission code? Is the 288-variant product for Latest justified, and what does it cost at boot and in prepared statements per connection? Then do one real test of agent friendliness: using only `lib/topic_list_data/AGENTS.md` and the code, add a small new topic list field from one plugin in a scratch commit in the container, run the check and parity commands, note every friction point, then revert it completely and prove the tree is back at `7eac4117acc`.

Write `REPORT-verify3.md` in `/home/agent/work/qsql-topiclist/` with a one-paragraph verdict first, then the evidence, then a short prioritized list of what must be fixed before this could be proposed upstream. Save raw evidence under `artifacts/verify3/`, then commit and push the Jarvis work directory (private repo; `git pull` first). Do not push anywhere else.

## Rules

- Same container, same fixture; do not rebuild or restart the container. Do not modify the `qsql-topic-list` branch except for the scratch commit in step 4, which you must revert. Every container command goes through the lease runner; never bypass it; do not touch other Mini workloads.
- You are a sol-high developer. Helpers may be spawned only with model overrides in `chatgpt:*`, `claude-bin:*`, `opencode-go:*`, `ollama:*`; Claude Sonnet or Opus only generation 5.5. Pass these rules to helpers.
- Honest evidence over speed.
