Byte parity passed before and after timing: three users × two pages × three alternate arms.
Statement origin passed: 72 requests, 90 qsql labels, no AR/MiniSql or unlabeled physical SQL on qsql arms.

### Timed requests (uninstrumented, ms)
| Page | Arm | Median | p90 | Round median min–max (spread) | Objects/request | GC/1k | SQL executions |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| P1 | Active Record + MiniSql | 33.39 | 39.92 | 32.24–36.14 (3.90) | 63,130 | 75.00 | 61 |
| P1 | Frozen Phase 2 prepared | 17.62 | 22.09 | 17.14–17.99 (0.85) | 45,738 | 58.75 | 46 |
| P1 | Phase 3 prepared | 4.00 | 4.85 | 3.75–4.33 (0.58) | 9,625 | 14.38 | 32 |
| P1 | Phase 3 unprepared | 8.25 | 9.31 | 7.81–8.98 (1.16) | 9,624 | 13.12 | 32 |
| P2 | Active Record + MiniSql | 34.06 | 40.36 | 32.49–37.09 (4.60) | 64,114 | 71.25 | 60 |
| P2 | Frozen Phase 2 prepared | 17.91 | 22.36 | 17.50–18.35 (0.85) | 47,142 | 60.62 | 46 |
| P2 | Phase 3 prepared | 4.01 | 4.74 | 3.80–4.35 (0.55) | 10,136 | 15.00 | 32 |
| P2 | Phase 3 unprepared | 8.50 | 9.49 | 7.90–9.05 (1.14) | 10,138 | 15.00 | 32 |

### Separately instrumented time split (medians, ms)
| Page | Arm | Data excluding PG | PG driver wall | Serialization + JSON excluding PG | Other | Total |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| P1 | Active Record + MiniSql | 12.93 | 10.82 | 12.30 | 1.19 | 37.56 |
| P1 | Frozen Phase 2 prepared | 4.35 | 2.36 | 10.23 | 1.27 | 18.37 |
| P1 | Phase 3 prepared | 0.51 | 1.77 | 1.36 | 1.14 | 4.78 |
| P1 | Phase 3 unprepared | 0.65 | 6.16 | 1.41 | 1.14 | 9.40 |
| P2 | Active Record + MiniSql | 12.57 | 10.76 | 12.09 | 1.30 | 36.49 |
| P2 | Frozen Phase 2 prepared | 4.44 | 2.66 | 10.34 | 1.33 | 18.71 |
| P2 | Phase 3 prepared | 0.55 | 1.77 | 1.26 | 1.23 | 4.93 |
| P2 | Phase 3 unprepared | 0.58 | 6.12 | 1.35 | 1.19 | 9.19 |

### Mini load averages and CPU cap
| Stage | Load (1/5/15 min), before → after | cgroup cpu.max |
| --- | --- | --- |
| boot | 0.21 / 0.49 / 1.17 → 0.21 / 0.49 / 1.17 | 600000 100000 |
| login | 0.21 / 0.49 / 1.17 → 0.21 / 0.49 / 1.17 | 600000 100000 |
| parity-after | 0.93 / 0.76 / 1.11 → 0.94 / 0.77 / 1.11 | 600000 100000 |
| parity | 0.21 / 0.49 / 1.17 → 0.27 / 0.50 / 1.17 | 600000 100000 |
| split | 0.93 / 0.76 / 1.11 → 0.93 / 0.76 / 1.11 | 600000 100000 |
| timed | 0.43 / 0.52 / 1.15 → 0.93 / 0.76 / 1.11 | 600000 100000 |
| warmup | 0.27 / 0.50 / 1.17 → 0.43 / 0.52 / 1.15 | 600000 100000 |
| zero-sql | 0.27 / 0.50 / 1.17 → 0.27 / 0.50 / 1.17 | 600000 100000 |

Latest: 4 exercised / 288 compiled variant(s).
| User | Page | Variant | Generic planning / execution ms | Custom planning / execution ms | Buffers G/C | Auto generic/custom |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| qsql_viewer | P1 | `TopicListData::TopicsQueries::Latest[first_page,no_definitions,restricted_categories,visible_only]` | 0.007 / 0.231 | 0.331 / 0.225 | 310 / 310 | 7 / 5 |
| qsql_viewer | P2 | `TopicListData::TopicsQueries::Latest[no_definitions,restricted_categories,visible_only]` | 0.005 / 0.171 | 0.306 / 0.187 | 310 / 310 | 7 / 5 |
| qsql_steward | P1 | `TopicListData::TopicsQueries::Latest[first_page,no_definitions]` | 0.005 / 0.158 | 0.255 / 0.175 | 306 / 306 | 7 / 5 |
| qsql_steward | P2 | `TopicListData::TopicsQueries::Latest[no_definitions]` | 0.003 / 0.146 | 0.235 / 0.142 | 306 / 306 | 7 / 5 |
| qsql_newcomer | P1 | `TopicListData::TopicsQueries::Latest[first_page,no_definitions,restricted_categories,visible_only]` | 0.007 / 0.210 | 0.327 / 0.172 | 278 / 278 | 7 / 5 |
| qsql_newcomer | P2 | `TopicListData::TopicsQueries::Latest[no_definitions,restricted_categories,visible_only]` | 0.005 / 0.160 | 0.304 / 0.141 | 278 / 278 | 7 / 5 |
EXPLAIN ANALYZE: three discarded pairs, 15 alternating warmed samples per plan mode; auto is a fresh statement on the same lease.
