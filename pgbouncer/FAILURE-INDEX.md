# qsql suite failure index

Each number refers to the Minitest entry in the linked log. The key records the root or immediate cause, not merely the reported exception type. Different orders and previous backend state can make one test fail for more than one reason.

- **Reset bug:** real qsql integration bug: raw `DEALLOCATE ALL` invalidates PgBouncer's client map while qsql still treats the names as live. Direct PostgreSQL's recoverable `26000` is not returned for a missing client-side mapping. Rails `reset!` reproduces this with `DISCARD ALL`.
- **Cascade:** test harness reuses the already-closed global frontend. The socket, rollback, compiler, notifications, shape, and writing failures in this group all went away with per-test isolation (or the pure no-SQL checks ran normally once no longer subject to a poisoned global connection).
- **Temp lifetime:** PgBouncer transaction-pooling limitation and test assumption: the temp table lives on a backend over several transactions, may be seen by another frontend, and may persist after the first frontend disconnects. Pin it in one transaction (`ON COMMIT DROP`) or use a direct/session-bound fixture. Rows with a small cache may instead hit a catalog assertion once isolated.
- **Catalog assumption:** the rewritten physical names and LRU are shared; `pg_prepared_statements` is not an inventory of this qsql frontend's names. `prepare:false` and abandoned pipeline tests should check no named messages were sent by the client, not server emptiness.
- **SQL DEALLOCATE limit:** PgBouncer intentionally does not translate per-name SQL `DEALLOCATE`. This test manually issues it using a client name. qsql's fallback, separately reproduced, is also unsafe when the driver lacks protocol Close.
- **PID assumption:** `PG#backend_pid` is PgBouncer's synthetic cancellation PID, not `SELECT pg_backend_pid()`. Neither backend identity assertions nor an external backend kill using the synthetic PID can work through this proxy.
- **URL/SSL test assumption:** the test expects an invalid `sslmode` from Rails config to take effect, but the URL with `?sslmode=disable` won; it passed using the same network endpoint without the URL option and with `PGSSLMODE=disable`.

## [suite-pooled.log](suite-pooled.log)

| # | Test | Classification |
|---:|---|---|
| 1 | `ConnectionTest#test_a_lost_prepared_statement_is_prepared_again` | Reset bug |
| 2 | `ConnectionTest#test_custom_plan_queries_are_not_prepared` | Cascade |
| 3 | `ConnectionTest#test_reloaded_queries_replace_the_old_definition_and_reuse_the_prepared_statement` | Cascade |
| 4 | `ConnectionTest#test_a_database_with_a_different_schema_is_refused` | Cascade |
| 5 | `ConnectionTest#test_eviction_inside_a_transaction_leaves_it_usable` | Temp lifetime |
| 6 | `ConnectionTest#test_a_lost_statement_inside_a_transaction_is_not_retried` | Reset bug (and cleanup masks the underlying error) |
| 7 | `ConnectionTest#test_without_protocol_close_eviction_waits_for_an_idle_connection` | Temp lifetime |
| 8 | `ConnectionTest#test_prepare_false_never_prepares` | Temp lifetime |
| 9 | `ConnectionTest#test_statements_are_prepared_once_and_named_in_the_sql` | Cascade |
| 10 | `ConnectionTest#test_describe_reports_errors_and_leaves_the_connection_usable` | Cascade |
| 11 | `ConnectionTest#test_prepared_statements_are_capped_least_recently_used_first` | Temp lifetime |
| 12 | `ShapingTest#test_grouping_handles_null_and_variants_in_pipelines` | Cascade |
| 13 | `ShapingTest#test_bad_result_keys_and_skipped_binds_are_reported_by_check` | Cascade |
| 14 | `ShapingTest#test_indexes_by_a_selected_column_with_last_row_winning` | Cascade |
| 15 | `ShapingTest#test_empty_lists_do_not_execute_sequentially_or_in_a_pipeline` | Cascade |
| 16 | `PipelineTest#test_first_execution_prepares_checks_and_runs_with_one_sync` | Catalog assumption |
| 17 | `PipelineTest#test_unnamed_custom_and_first_compile_work_inside_a_transaction` | Catalog assumption |
| 18 | `PipelineTest#test_a_close_skipped_after_an_error_does_not_change_the_cache` | Catalog assumption in this run (no send_close_prepared; normal post-batch Close) |
| 19 | `PipelineTest#test_eviction_and_repreparation_occur_in_order_inside_a_pipeline_and_transaction` | Catalog assumption |
| 20 | `PipelineTest#test_sql_error_names_the_statement_and_reports_skipped_calls` | Catalog assumption here; actual next-use-after-error bug reproduced separately |
| 21 | `PipelineTest#test_without_pipelined_close_the_cap_is_restored_right_after_the_batch` | SQL DEALLOCATE limit |
| 22 | `PipelineTest#test_first_result_signature_mismatch_is_rejected_in_both_modes` | Temp lifetime |
| 23 | `PipelineTest#test_nested_and_abandoned_pipelines_do_not_execute_the_collecting_blocks_calls` | Catalog assumption |
| 24 | `PipelineTest#test_stale_server_names_are_forgotten_without_replaying_the_batch` | Reset bug |
| 25 | `ExecutionTest#test_notifications_on_execution_error_preserve_the_error` | Cascade |
| 26 | `ExecutionTest#test_a_configured_source_yields_a_db_and_boot_can_use_it` | Cascade |
| 27 | `ExecutionTest#test_unnamed_view_reuses_the_connection_and_does_not_touch_the_prepared_lru` | Catalog assumption |
| 28 | `ExecutionTest#test_notifications_include_unnamed_calls_associations_and_rows_affected` | Cascade |
| 29 | `CheckTest#test_every_combination_of_optional_parts_is_checked` | Cascade |
| 30 | `CheckTest#test_sequential_scans_of_big_tables_warn` | Cascade |
| 31 | `CheckTest#test_associations_are_checked_even_when_no_load_plan_uses_them` | Cascade |
| 32 | `CheckTest#test_every_example_statement_passes` | Cascade |
| 33 | `CheckTest#test_failures_carry_the_postgres_hint_and_the_sql_line` | Cascade |
| 34 | `CheckTest#test_json_describes_every_statement` | Cascade |
| 35 | `ShapeTest#test_association_mistakes_fail_at_compile` | Cascade |
| 36 | `ShapeTest#test_fragments_and_markers_inside_literals_are_left_alone` | Cascade |
| 37 | `ShapeTest#test_variants_compile_on_first_call_in_any_part_order` | Cascade |
| 38 | `ShapeTest#test_a_variant_load_plan_works_before_the_base_query_is_compiled` | Cascade |
| 39 | `ShapeTest#test_has_many_builds_child_rows_and_handles_repeated_parents` | Cascade |
| 40 | `ShapeTest#test_children_nobody_asked_for_are_an_error_and_null_keys_are_skipped` | Cascade |
| 41 | `ShapeTest#test_variants_switch_optional_parts_on` | Cascade |
| 42 | `ShapeTest#test_optional_part_can_replace_multiple_markers_and_use_fragments` | Cascade |
| 43 | `ShapeTest#test_has_many_plucks_values` | Cascade |
| 44 | `ShapeTest#test_unloaded_associations_raise_instead_of_querying` | Cascade |
| 45 | `QsqlRailsTest#test_rake_check_fails_on_bad_queries_and_redacts_db_config_errors` | URL/SSL test assumption |
| 46 | `PoolTest#test_broken_connection_is_replaced_with_empty_prepared_state_without_retrying_block` | PID assumption |
| 47 | `PoolTest#test_child_that_never_uses_pool_cannot_close_the_parent_backend_by_gc` | PID assumption |
| 48 | `PoolTest#test_child_disconnect_and_gc_leave_parent_idle_and_borrowed_backends_untouched` | PID assumption |
| 49 | `WritingTest#test_transactions_do_not_nest_or_take_over_an_open_one` | Cascade |
| 50 | `WritingTest#test_exec_returns_rows_affected_and_value_returns_returning` | Cascade |
| 51 | `WritingTest#test_writes_declare_what_they_return` | Cascade |
| 52 | `WritingTest#test_transactions_commit_only_when_the_block_finishes` | Cascade |
| 53 | `SchemaTest#test_types_and_nullability_come_from_the_catalog` | Cascade |
| 54 | `SchemaTest#test_columns_may_be_ruby_keywords` | Cascade |
| 55 | `SchemaTest#test_columns_need_usable_unique_names` | Cascade |
| 56 | `SchemaTest#test_aliases_override_nullability` | Cascade |
| 57 | `SchemaTest#test_grouping_sets_and_partitions_keep_columns_nullable` | Cascade |
| 58 | `SchemaTest#test_outer_joins_make_columns_nullable` | Cascade |

## [suite-tree-result.log](suite-tree-result.log)

| # | Test | Classification |
|---:|---|---|
| 1 | `ConnectionTest#test_a_lost_prepared_statement_is_prepared_again` | Reset bug |
| 2 | `ConnectionTest#test_custom_plan_queries_are_not_prepared` | Cascade |
| 3 | `ConnectionTest#test_reloaded_queries_replace_the_old_definition_and_reuse_the_prepared_statement` | Cascade |
| 4 | `ConnectionTest#test_a_database_with_a_different_schema_is_refused` | Cascade |
| 5 | `ConnectionTest#test_eviction_inside_a_transaction_leaves_it_usable` | Temp lifetime |
| 6 | `ConnectionTest#test_a_lost_statement_inside_a_transaction_is_not_retried` | Reset bug (and cleanup masks the underlying error) |
| 7 | `ConnectionTest#test_without_protocol_close_eviction_waits_for_an_idle_connection` | Temp lifetime |
| 8 | `ConnectionTest#test_prepare_false_never_prepares` | Temp lifetime |
| 9 | `ConnectionTest#test_statements_are_prepared_once_and_named_in_the_sql` | Cascade |
| 10 | `ConnectionTest#test_describe_reports_errors_and_leaves_the_connection_usable` | Cascade |
| 11 | `ConnectionTest#test_prepared_statements_are_capped_least_recently_used_first` | Temp lifetime |
| 12 | `ShapingTest#test_grouping_handles_null_and_variants_in_pipelines` | Cascade |
| 13 | `ShapingTest#test_bad_result_keys_and_skipped_binds_are_reported_by_check` | Cascade |
| 14 | `ShapingTest#test_indexes_by_a_selected_column_with_last_row_winning` | Cascade |
| 15 | `ShapingTest#test_empty_lists_do_not_execute_sequentially_or_in_a_pipeline` | Cascade |
| 16 | `PipelineTest#test_first_execution_prepares_checks_and_runs_with_one_sync` | Catalog assumption |
| 17 | `PipelineTest#test_unnamed_custom_and_first_compile_work_inside_a_transaction` | Catalog assumption |
| 18 | `PipelineTest#test_a_close_skipped_after_an_error_does_not_change_the_cache` | Catalog assumption in this run (no send_close_prepared; normal post-batch Close) |
| 19 | `PipelineTest#test_eviction_and_repreparation_occur_in_order_inside_a_pipeline_and_transaction` | Catalog assumption |
| 20 | `PipelineTest#test_sql_error_names_the_statement_and_reports_skipped_calls` | Catalog assumption here; actual next-use-after-error bug reproduced separately |
| 21 | `PipelineTest#test_without_pipelined_close_the_cap_is_restored_right_after_the_batch` | SQL DEALLOCATE limit |
| 22 | `PipelineTest#test_first_result_signature_mismatch_is_rejected_in_both_modes` | Temp lifetime |
| 23 | `PipelineTest#test_nested_and_abandoned_pipelines_do_not_execute_the_collecting_blocks_calls` | Catalog assumption |
| 24 | `PipelineTest#test_stale_server_names_are_forgotten_without_replaying_the_batch` | Reset bug |
| 25 | `ExecutionTest#test_notifications_on_execution_error_preserve_the_error` | Cascade |
| 26 | `ExecutionTest#test_a_configured_source_yields_a_db_and_boot_can_use_it` | Cascade |
| 27 | `ExecutionTest#test_unnamed_view_reuses_the_connection_and_does_not_touch_the_prepared_lru` | Catalog assumption |
| 28 | `ExecutionTest#test_notifications_include_unnamed_calls_associations_and_rows_affected` | Cascade |
| 29 | `CheckTest#test_every_combination_of_optional_parts_is_checked` | Cascade |
| 30 | `CheckTest#test_sequential_scans_of_big_tables_warn` | Cascade |
| 31 | `CheckTest#test_associations_are_checked_even_when_no_load_plan_uses_them` | Cascade |
| 32 | `CheckTest#test_every_example_statement_passes` | Cascade |
| 33 | `CheckTest#test_failures_carry_the_postgres_hint_and_the_sql_line` | Cascade |
| 34 | `CheckTest#test_json_describes_every_statement` | Cascade |
| 35 | `ShapeTest#test_association_mistakes_fail_at_compile` | Cascade |
| 36 | `ShapeTest#test_fragments_and_markers_inside_literals_are_left_alone` | Cascade |
| 37 | `ShapeTest#test_variants_compile_on_first_call_in_any_part_order` | Cascade |
| 38 | `ShapeTest#test_a_variant_load_plan_works_before_the_base_query_is_compiled` | Cascade |
| 39 | `ShapeTest#test_has_many_builds_child_rows_and_handles_repeated_parents` | Cascade |
| 40 | `ShapeTest#test_children_nobody_asked_for_are_an_error_and_null_keys_are_skipped` | Cascade |
| 41 | `ShapeTest#test_variants_switch_optional_parts_on` | Cascade |
| 42 | `ShapeTest#test_optional_part_can_replace_multiple_markers_and_use_fragments` | Cascade |
| 43 | `ShapeTest#test_has_many_plucks_values` | Cascade |
| 44 | `ShapeTest#test_unloaded_associations_raise_instead_of_querying` | Cascade |
| 45 | `PoolTest#test_broken_connection_is_replaced_with_empty_prepared_state_without_retrying_block` | PID assumption |
| 46 | `PoolTest#test_child_that_never_uses_pool_cannot_close_the_parent_backend_by_gc` | PID assumption |
| 47 | `PoolTest#test_child_disconnect_and_gc_leave_parent_idle_and_borrowed_backends_untouched` | PID assumption |
| 48 | `WritingTest#test_transactions_do_not_nest_or_take_over_an_open_one` | Cascade |
| 49 | `WritingTest#test_exec_returns_rows_affected_and_value_returns_returning` | Cascade |
| 50 | `WritingTest#test_writes_declare_what_they_return` | Cascade |
| 51 | `WritingTest#test_transactions_commit_only_when_the_block_finishes` | Cascade |
| 52 | `SchemaTest#test_types_and_nullability_come_from_the_catalog` | Cascade |
| 53 | `SchemaTest#test_columns_may_be_ruby_keywords` | Cascade |
| 54 | `SchemaTest#test_columns_need_usable_unique_names` | Cascade |
| 55 | `SchemaTest#test_aliases_override_nullability` | Cascade |
| 56 | `SchemaTest#test_grouping_sets_and_partitions_keep_columns_nullable` | Cascade |
| 57 | `SchemaTest#test_outer_joins_make_columns_nullable` | Cascade |

## [isolated-suite-result.log](isolated-suite-result.log)

| # | Test | Classification |
|---:|---|---|
| 1 | `ConnectionTest#test_a_lost_prepared_statement_is_prepared_again` | Reset bug |
| 2 | `ConnectionTest#test_a_database_with_a_different_schema_is_refused` | Temp lifetime |
| 3 | `ConnectionTest#test_a_lost_statement_inside_a_transaction_is_not_retried` | Reset bug (and cleanup masks the underlying error) |
| 4 | `ConnectionTest#test_without_protocol_close_eviction_waits_for_an_idle_connection` | Catalog assumption |
| 5 | `ConnectionTest#test_prepared_statements_are_capped_least_recently_used_first` | Catalog assumption |
| 6 | `PipelineTest#test_first_execution_prepares_checks_and_runs_with_one_sync` | Catalog assumption |
| 7 | `PipelineTest#test_a_close_skipped_after_an_error_does_not_change_the_cache` | Catalog assumption in this run (no send_close_prepared; normal post-batch Close) |
| 8 | `PipelineTest#test_eviction_and_repreparation_occur_in_order_inside_a_pipeline_and_transaction` | Catalog assumption |
| 9 | `PipelineTest#test_sql_error_names_the_statement_and_reports_skipped_calls` | Catalog assumption here; actual next-use-after-error bug reproduced separately |
| 10 | `PipelineTest#test_without_pipelined_close_the_cap_is_restored_right_after_the_batch` | SQL DEALLOCATE limit |
| 11 | `PipelineTest#test_stale_server_names_are_forgotten_without_replaying_the_batch` | Reset bug |
| 12 | `ExecutionTest#test_unnamed_view_reuses_the_connection_and_does_not_touch_the_prepared_lru` | Catalog assumption |
| 13 | `PoolTest#test_broken_connection_is_replaced_with_empty_prepared_state_without_retrying_block` | PID assumption |
| 14 | `PoolTest#test_child_that_never_uses_pool_cannot_close_the_parent_backend_by_gc` | PID assumption |
| 15 | `PoolTest#test_child_disconnect_and_gc_leave_parent_idle_and_borrowed_backends_untouched` | PID assumption |

## [suite-current-release.log](suite-current-release.log)

| # | Test | Classification |
|---:|---|---|
| 1 | `ConnectionTest#test_a_lost_prepared_statement_is_prepared_again` | Reset bug |
| 2 | `ConnectionTest#test_custom_plan_queries_are_not_prepared` | Cascade |
| 3 | `ConnectionTest#test_reloaded_queries_replace_the_old_definition_and_reuse_the_prepared_statement` | Cascade |
| 4 | `ConnectionTest#test_a_database_with_a_different_schema_is_refused` | Cascade |
| 5 | `ConnectionTest#test_connect_returns_one_db_per_connection` | Cascade |
| 6 | `ConnectionTest#test_eviction_inside_a_transaction_leaves_it_usable` | Temp lifetime |
| 7 | `ConnectionTest#test_a_lost_statement_inside_a_transaction_is_not_retried` | Reset bug (and cleanup masks the underlying error) |
| 8 | `ConnectionTest#test_without_protocol_close_eviction_waits_for_an_idle_connection` | Temp lifetime |
| 9 | `ConnectionTest#test_prepare_false_never_prepares` | Temp lifetime |
| 10 | `ConnectionTest#test_statements_are_prepared_once_and_named_in_the_sql` | Cascade |
| 11 | `ConnectionTest#test_describe_reports_errors_and_leaves_the_connection_usable` | Cascade |
| 12 | `ConnectionTest#test_max_prepared_must_be_positive` | Cascade |
| 13 | `ConnectionTest#test_prepared_statements_are_capped_least_recently_used_first` | Temp lifetime |
| 14 | `ShapingTest#test_grouping_handles_null_and_variants_in_pipelines` | Cascade |
| 15 | `ShapingTest#test_bad_result_keys_and_skipped_binds_are_reported_by_check` | Cascade |
| 16 | `ShapingTest#test_indexes_by_a_selected_column_with_last_row_winning` | Cascade |
| 17 | `ShapingTest#test_empty_lists_do_not_execute_sequentially_or_in_a_pipeline` | Cascade |
| 18 | `PipelineTest#test_first_execution_prepares_checks_and_runs_with_one_sync` | Catalog assumption |
| 19 | `PipelineTest#test_unnamed_custom_and_first_compile_work_inside_a_transaction` | Catalog assumption |
| 20 | `PipelineTest#test_a_close_skipped_after_an_error_does_not_change_the_cache` | Catalog assumption in this run (no send_close_prepared; normal post-batch Close) |
| 21 | `PipelineTest#test_eviction_and_repreparation_occur_in_order_inside_a_pipeline_and_transaction` | Catalog assumption |
| 22 | `PipelineTest#test_sql_error_names_the_statement_and_reports_skipped_calls` | Catalog assumption here; actual next-use-after-error bug reproduced separately |
| 23 | `PipelineTest#test_without_pipelined_close_the_cap_is_restored_right_after_the_batch` | SQL DEALLOCATE limit |
| 24 | `PipelineTest#test_first_result_signature_mismatch_is_rejected_in_both_modes` | Temp lifetime |
| 25 | `PipelineTest#test_nested_and_abandoned_pipelines_do_not_execute_the_collecting_blocks_calls` | Catalog assumption |
| 26 | `PipelineTest#test_stale_server_names_are_forgotten_without_replaying_the_batch` | Reset bug |
| 27 | `ExecutionTest#test_notifications_on_execution_error_preserve_the_error` | Cascade |
| 28 | `ExecutionTest#test_a_configured_source_yields_a_db_and_boot_can_use_it` | Cascade |
| 29 | `ExecutionTest#test_unnamed_view_reuses_the_connection_and_does_not_touch_the_prepared_lru` | Catalog assumption |
| 30 | `ExecutionTest#test_notifications_include_unnamed_calls_associations_and_rows_affected` | Cascade |
| 31 | `CheckTest#test_every_combination_of_optional_parts_is_checked` | Cascade |
| 32 | `CheckTest#test_sequential_scans_of_big_tables_warn` | Cascade |
| 33 | `CheckTest#test_associations_are_checked_even_when_no_load_plan_uses_them` | Cascade |
| 34 | `CheckTest#test_every_example_statement_passes` | Cascade |
| 35 | `CheckTest#test_failures_carry_the_postgres_hint_and_the_sql_line` | Cascade |
| 36 | `CheckTest#test_json_describes_every_statement` | Cascade |
| 37 | `ShapeTest#test_has_many_builds_child_rows_and_handles_repeated_parents` | Cascade |
| 38 | `ShapeTest#test_variants_compile_on_first_call_in_any_part_order` | Cascade |
| 39 | `ShapeTest#test_association_mistakes_fail_at_compile` | Cascade |
| 40 | `ShapeTest#test_writes_are_classified_from_the_sql_not_the_declaration` | Cascade |
| 41 | `ShapeTest#test_fragments_and_markers_inside_literals_are_left_alone` | Cascade |
| 42 | `ShapeTest#test_children_nobody_asked_for_are_an_error_and_null_keys_are_skipped` | Cascade |
| 43 | `ShapeTest#test_a_variant_load_plan_works_before_the_base_query_is_compiled` | Cascade |
| 44 | `ShapeTest#test_optional_part_can_replace_multiple_markers_and_use_fragments` | Cascade |
| 45 | `ShapeTest#test_variants_switch_optional_parts_on` | Cascade |
| 46 | `ShapeTest#test_has_many_plucks_values` | Cascade |
| 47 | `ShapeTest#test_unloaded_associations_raise_instead_of_querying` | Cascade |
| 48 | `PoolTest#test_broken_connection_is_replaced_with_empty_prepared_state_without_retrying_block` | PID assumption |
| 49 | `PoolTest#test_child_that_never_uses_pool_cannot_close_the_parent_backend_by_gc` | PID assumption |
| 50 | `PoolTest#test_child_disconnect_and_gc_leave_parent_idle_and_borrowed_backends_untouched` | PID assumption |
| 51 | `WritingTest#test_transactions_do_not_nest_or_take_over_an_open_one` | Cascade |
| 52 | `WritingTest#test_exec_returns_rows_affected_and_value_returns_returning` | Cascade |
| 53 | `WritingTest#test_writes_declare_what_they_return` | Cascade |
| 54 | `WritingTest#test_transactions_commit_only_when_the_block_finishes` | Cascade |
| 55 | `SchemaTest#test_types_and_nullability_come_from_the_catalog` | Cascade |
| 56 | `SchemaTest#test_columns_may_be_ruby_keywords` | Cascade |
| 57 | `SchemaTest#test_columns_need_usable_unique_names` | Cascade |
| 58 | `SchemaTest#test_aliases_override_nullability` | Cascade |
| 59 | `SchemaTest#test_grouping_sets_and_partitions_keep_columns_nullable` | Cascade |
| 60 | `SchemaTest#test_outer_joins_make_columns_nullable` | Cascade |
