# Discourse topic list without ActiveRecord

An experiment: serve Discourse's authenticated `/latest.json` through [qsql](https://github.com/sam-saffron-jarvis/qsql) instead of ActiveRecord and ActiveModel serializers, with the JSON byte-identical to stock Discourse.

- Discourse branch: [sam-saffron-jarvis/discourse `qsql-topic-list`](https://github.com/sam-saffron-jarvis/discourse/compare/ba3bd0d0d4...qsql-topic-list). Start with `lib/topic_list_data/AGENTS.md`.
- This repo: the benchmark harness, the briefs each phase was built from, the reports, and the evidence.

## Results

Production config with YJIT, about 45 bundled plugins enabled, a 100-topic fixture, a logged-in member, alternating arms in one process. Medians, page 1:

| | Unix socket | TCP, ~0.43 ms RTT | Round trips |
|---|---:|---:|---:|
| Stock ActiveRecord | 38.7 ms | 68.5 ms | 61 |
| qsql, prepared | 4.5 ms | 12.6 ms | 16 |
| qsql, unprepared | 9.3 ms | 17.4 ms | 16 |

JSON matched stock Discourse byte for byte for three users (member, admin, new user) on two pages, in both modes. The qsql path issued no ActiveRecord or MiniSql statements and built no ActiveRecord models. Requests that use plugin hooks the native path has not ported fall back to ActiveRecord.

These are fixture numbers on a shared machine, not production. See the reports for method, confounders and what is not covered.

## Reports, in order

1. [`REPORT-phase1.md`](REPORT-phase1.md): fixture, plugins, ActiveRecord baseline, [query inventory](QUERY-INVENTORY.md).
2. [`REPORT-phase2.md`](REPORT-phase2.md): every query ported, still hydrating ActiveRecord models for the old serializers. [Independent verification](REPORT-verify.md): about 60% of that gain was the query rewrite, not qsql.
3. [`REPORT-phase3.md`](REPORT-phase3.md): a real integration with a plugin extension API and a renderer that writes JSON from qsql rows. [Verification](REPORT-verify3.md) found three wrong-response cases, [fixed here](REPORT-phase3-fixes.md). [Variants compiled on first use and a prepared-statement LRU](REPORT-phase3-jit.md).
4. [`REPORT-phase4.md`](REPORT-phase4.md): moved onto qsql's Rails integration and pipelined reads; timed over a delayed TCP link.
5. [`pgbouncer/REPORT.md`](pgbouncer/REPORT.md): qsql's prepared statements through PgBouncer 1.26 transaction pooling.

The `*-BRIEF.md` files are the instructions the coding agents worked from.
