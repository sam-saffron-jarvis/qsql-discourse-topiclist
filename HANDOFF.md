# Current state — Phase 3 correctness fix pass complete

Read `REPORT-phase3-fixes.md` for the results. The retained container’s clean `qsql-topic-list` branch is at `edd4f0137d`, three commits on `7eac4117acc`. Both AR and native Latest now break pinned/bump-time ties with descending topic ID before pagination. Native checks for unported list hooks and unsupported shapes before authentication and uses the AR path for those requests. The extension guide now covers all four Post Voting files and extension names/fields are validated.

The qsql checker (355 OK), three-role/two-page/two-mode byte parity, zero-SQL gate, all three new regressions, and 141 focused Rails examples passed. The short same-process prepared-native vs AR rerun gave **4.37/4.45 ms vs 38.40/37.95 ms** (P1/P2 median). The worked guide example passed the checker and parity again and was removed. Evidence is under `artifacts/phase3-fixes/`; the excluded raw SQL trace stays local. The full 12-patch series replayed to the identical container tree.

Use the required lease for every container operation. Keep native opt-in; variants, auth/permission architecture and production rollout remain open. No Discourse or qsql push, rebuild, or restart. The qsql pin is unchanged.
