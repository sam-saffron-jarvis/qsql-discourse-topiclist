# Current state — Phase 3 independently verified, not upstream-ready

Read `REPORT-verify3.md` first and `REPORT-phase3.md` for the implementation. On the retained fixture, independent P1/P2 medians were 34.61/34.12 ms AR, 18.37/18.49 ms frozen Phase 2, 4.05/4.05 ms native prepared, and 8.25/8.24 ms native unprepared. Baseline bytes match and the member's native pages each issue 32 labeled qsql statements with no AR or MiniSql. Most removed Redis calls are repeated flag cache reads.

Both native modes return 12 P1/P2 duplicates on equal bump timestamps, and silently ignore an enabled legacy list filter. OP-like output is rejected with HTTP 500; presence is refused at the harness with HTTP 400. The verifier restored all fixture perturbations. A scratch Post Voting field passed the checker and both parity gates; the container's `qsql-topic-list` is clean at `7eac4117acc644e5ab87259c508f6d95eebb65fb` again. No container rebuild or restart, and no Discourse or qsql pushes.

Raw verification evidence is under `artifacts/verify3/`, reproduction under `verify3/`. Use the required lease for every container command. Keep the native path opt-in pending stable pagination, explicit fallback for incompatible plugins/settings, and authorization regression tests. The original frozen qsql pin is unchanged.
