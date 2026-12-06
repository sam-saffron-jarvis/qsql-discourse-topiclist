# Current state — Phase 3 JIT and prepared-statement LRU complete

Read `REPORT-phase3-jit.md` for the before/after numbers and reproduction steps. The retained `qsql-topic-list` container branch is at `d176082b99`, on top of `edd4f0137d`. The branch uses per-request `Latest.variant(*parts)` and the bench plugin loads unchanged public qsql at `a024efe4d905a54100b5428c6c52415a657b3669`. The qsql wrapper on the Rails lease caps prepared names at 64; Rails’ `statement_limit` is unchanged. All 13 numbered patches replay to the container tree, and the staged bench overlay matches the repository copy.

Fresh native boot compiled 10 instead of 288 Latest statements (77 instead of 355 total describes, 42.88 instead of 347.26 ms). Both versions retained 46 actual prepared names after the full workload; 64 leaves 18 slots of headroom. The cap-8 run passed parity and all perturbations and regressions, with 8 peak/final resident names and 2,178 protocol closes. The checker still covered all 288 Latest combinations (355 OK total), 12/12 native and 6/6 control byte comparisons passed, and the warm zero-SQL gate and all three regressions passed. Focused Rails specs passed (141 examples).

At production cap 64, native P1/P2 medians were 3.88/3.90 ms vs paired AR’s 33.41/33.84 ms. At cap 8, native was 8.71/8.67 ms vs paired AR’s 32.51/34.45 ms. Raw timing, environments, and gate proofs are under `artifacts/phase3-jit/`. Full captures and the raw SQL trace stay local.

Use the mandatory lease runner for every container command. Keep native opt-in; no Discourse or qsql pushes or container rebuild/restart. Larger workloads, PgBouncer and production rollout were not evaluated.
