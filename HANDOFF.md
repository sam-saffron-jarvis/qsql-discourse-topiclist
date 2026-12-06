# Current state — Phase 3 design and qsql milestone

The Phase 3 design is in `phase3/DESIGN.md`. The local qsql `topiclist` branch is at `0f1f04b570a255db96e9650721008884c52a400e`; no qsql push. One optional part can now replace multiple markers and reuse fragments. The local qsql suite passed 51 tests / 386 assertions.

Core page selection, page projections and extension registration are in a dedicated local Discourse worktree (`../qsql-topiclist-core-p3`), based on `ba3bd0d0d4`. The initial query set passed local PostgreSQL checking against the Discourse schema (303 statements); this is not the fixture check. Separate local patches are being integrated for auth/access, plugin fields and the renderer. No parity or Phase 3 measurements yet.

The independent verifier is still completing its work. Do not mutate the existing `qsql-topiclist` container until `VERIFY-DONE` exists. Every container operation uses `phase1-exec.sh` per `BRIEF.md`. Do not rebuild the fixture or restart the container. Phase 2 results and raw evidence remain in `REPORT-phase2.md` and `artifacts/phase2/`.
