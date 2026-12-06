# Current state — Phase 3 parity passed, four-arm timing underway

The existing `qsql-topiclist` container was handed off by the verifier and has not been rebuilt or restarted. Every container command uses the lease runner via `phase1-exec.sh`. Discourse is on local `qsql-topic-list`, currently `0f0d0e7a1b6`, with the native core, renderer and plugin ports. qsql is local-only on `topiclist`, `0f1f04b570a255db96e9650721008884c52a400e` (51 tests, 386 assertions); the pinned copy is under the benchmark plugin. There are no changes to the frozen Phase 2 adapter.

The member smoke and three-user byte comparison passed; the final same-process run `all-20261206-23726-260l0y` has already passed its initial parity and zero SQL checks. The native arms use the Rails PG lease. The timed blocks use the same TL2 cookie, fixture and endpoints across AR, frozen Phase 2 prepared, and Phase 3 prepared/unprepared. When the lease finishes, collect the run and run the final fixture qsql check, plan comparison and encoding alternatives before writing `REPORT-phase3.md`.

Reproduction is in `phase3/bench-plugin/README.md`. The container patch series is exported under `phase3/patches/`. Keep raw SQL and Redis captures private and Git-ignored. `REPORT-verify.md` has the independent Phase 2 comparison and gaps; `VERIFY-DONE` contains the parent’s final integration notes.
