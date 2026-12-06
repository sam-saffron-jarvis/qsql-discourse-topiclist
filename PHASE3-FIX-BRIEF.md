# Brief: Phase 3 fix pass — no silent wrong responses

Read `BRIEF.md` (container rules and the mandatory lease-runner form), `PHASE3-BRIEF.md`, `REPORT-phase3.md`, `REPORT-verify3.md` and `HANDOFF.md`, then the code on the container's `qsql-topic-list` branch (`/var/www/discourse`, at `7eac4117acc`; patches in `phase3/patches/`). Keep `HANDOFF.md` current (rewrite, do not append).

The independent verifier confirmed the speed (native prepared about 4.05 ms vs AR 34.6 ms) but found three ways the native path returns wrong data or errors instead of falling back. Fix exactly these, plus the guide, and nothing broader:

1. **Tied timestamps.** With 42 topics sharing `bumped_at` across the page boundary, native P2 repeated 12 P1 topics (48 distinct vs AR's 60). Define a total order (for example `bumped_at DESC, id DESC`, and the same for pinned ordering) in **both** the AR path and the native path, applied before `LIMIT`/`OFFSET` in every subquery that selects page members, not by sorting the final 30. Add a regression check to the harness: the tied-timestamp perturbation from `verify3/` must produce identical bytes and no P1/P2 overlap in all modes. Note the AR ordering change in the report as a core behaviour change.
2. **Unported plugin hooks.** A registered `:topic_query_create_list_topics` modifier (and by extension `:topic_query_apply_ordering_result`, `results_filter_callbacks`, and TopicList preload callbacks from any plugin that has no native port) was silently ignored. Before choosing the native path, and before native authentication, detect any such registration that is not owned by a ported extension and fall back to the AR path for that request. The check must be cheap (computed once at boot or on registry change, not per request) and must name the plugin and hook in a log line the first time it triggers. Add the verifier's registry-API filter case as a regression check: it must now produce AR-identical bytes via fallback.
3. **Unsupported shapes return errors.** The OP-like serializer modifier made native return HTTP 500. Any shape the renderer does not support must be detected up front and fall back to AR, never 500. Same regression-check treatment.
4. **Extension guide.** Rewrite `lib/topic_list_data/AGENTS.md` so the verifier's scratch case would have been a one-pass job: it took four files, not three (the legacy serializer declaration, its position and omission rules), plus implicit boot loading, the `defined?(Qsql)` guard and how check discovers `*_queries.rb`. Use `verify3/scratch.patch` as the worked example. Keep it short. Also validate registrations: reject duplicate extension names and fields that collide with core keys or another extension's, and reject undeclared keys returned by `fields` (raise in development/test, at boot where possible).

Do not change the variant scheme, the auth code or the permission architecture in this pass; those are open design questions for Sam.

## Done means

- Container branch commits on top of `7eac4117acc`; patches re-exported to `phase3/patches/` (replace the old set, numbered in order) and the bench plugin copy updated.
- The documented gates pass: `phase3/check.sh`, parity (3 users × 2 pages × both modes), zero-SQL, plus the three new regression checks. Use unique synthetic login identities or wait out the login limiter; do not disable it.
- One short re-timing of native prepared vs AR (same-process, at least 8 alternating rounds × 100 after warm-up) to show the total order and the fallback check did not cost measurable time. Report the numbers.
- `REPORT-phase3-fixes.md`: what changed, gate results, the re-timing, anything you could not fix. Commit and push the Jarvis work directory (private repo, `git pull` first).

## Rules

Same as before: lease runner for every container command, never bypass it, no other Mini workloads, no container rebuild or restart, no pushes except the private repo. You are a sol-high developer; helpers only with model overrides in `chatgpt:*`, `claude-bin:*`, `opencode-go:*`, `ollama:*`, Claude Sonnet/Opus only 5.5; pass these rules on. Honest evidence over speed.
