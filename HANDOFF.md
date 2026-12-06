# Current state — Phase 4 complete

`REPORT-phase4.md` has the two four-arm timing tables, PostgreSQL round-trip proof, correctness gates, and reproduction instructions. The retained `qsql-topic-list` branch is at `1a63b6c582` on `d176082b99`. All 14 numbered patches replay from `ba3bd0d0d4` to the same tree. The staged bench overlay matches the repository; the unmodified qsql vendor pin is `0382310c877af909154d548c945b44b27435d8df`.

Native Latest uses the Railtie's Active Record connection lease, `db.unprepared`, query discovery and `sql.qsql`. Core and plugin loads share a PostgreSQL pipeline; two later pipelines handle dependent Reactions and media reads. On both pages, native went from 32 to 16 round trips with 32 executed statements. Prepared native median was unchanged on Unix to within noise (4.48/4.55 ms versus 4.42/4.45 ms). On TCP with 0.415 ms measured added RTT, prepared native fell from 20.22/20.68 to 12.64/12.96 ms. The sequential control used the Phase 3 Page and plugin code but shared the Phase 4 runtime and qsql pin.

All gates passed: 355 checked statements including 288 Latest shapes; 12 Phase 4 and 6 sequential byte matches; zero AR/MiniSql SQL and zero AR instantiations on 36 traced native requests; all three regressions; 144 focused Rails examples. Keep the explicit qsql policy call for token rotation: the Railtie’s documented pre-send guard does not cover `UPDATE … RETURNING` declared as `one`.

Use `phase1-exec.sh` for every container command. Native remains opt-in. Do not rebuild/restart the fixture, change the login limiter, or touch other Mini workloads. The disposable TCP proxy and login were removed. Do not push to Discourse or qsql. Raw wire traces stay local; timings and gate summaries are under `artifacts/phase4/`.
