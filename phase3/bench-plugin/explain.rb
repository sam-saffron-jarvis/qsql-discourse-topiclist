# frozen_string_literal: true

require "date"

module QsqlTopicListPhase3
  module Explain
    private

    def explain(users)
      seen = latest_samples(users)
      queries = seen.map { |sample| sample.fetch(:statement).query }.uniq
      variants = queries.flat_map(&:known_statements).map(&:label).sort
      hits = seen.map { |sample| sample.fetch(:statement).label }.uniq.sort
      write_json(
        "variants.json", compiled_statement_count: variants.size, compiled_statements: variants, hit_variants: hits,
        requests: seen.map { |sample| sample.slice(:username, :page, :variant).merge(label: sample.fetch(:statement).label) },
      )
      # Both arms must choose the same SQL for a given user and page. Use one
      # sample per user/page so different values on the same variant are kept.
      groups = seen.group_by { |sample| sample.values_at(:username, :page) }
      groups.each do |keys, samples|
        unless samples.map { |sample| [sample[:statement].label, sample[:binds]] }.uniq.one?
          raise "Latest statement or binds differ between native modes: #{keys.join('/')}"
        end
      end
      ActiveRecord::Base.connection_pool.with_connection do |adapter|
        pg = adapter.raw_connection
        artifact("explain.jsonl") do |file|
          groups.each_value.with_index do |samples, index|
            sample = samples.first
            statement = sample.fetch(:statement)
            values = statement.params.map { |param| sample.fetch(:binds).fetch(param.name.to_sym) }
            plans, repeated, automatic = explain_statement(pg, statement, values, reverse: index.odd?)
            jsonl(file, sample.slice(:username, :page).merge(
              label: statement.label, parameters: statement.params.map(&:to_h), plans:, repeated:, automatic:,
            ))
          end
        end
      end
    end

    def latest_samples(users)
      selected = []
      hook = Module.new do
        define_method(:statement_and_binds) do |db, viewer, guardian, options, per_page|
          result = super(db, viewer, guardian, options, per_page)
          selected << result
          result
        end
      end
      TopicListData::Topics.singleton_class.prepend(hook)
      users.flat_map do |username|
        @pages.flat_map do |page, path|
          %w[native-prepared native-unprepared].map do |arm|
            selected.clear
            assert_page!(username, path, request(username, path, arm))
            raise "Expected one Latest selection for #{username}/#{page}/#{arm}, found #{selected.size}" unless selected.one?

            statement, binds = selected.first
            raise "Latest selection did not compile during the request: #{statement.label}" unless statement.compiled?

            { username: username, page: page, variant: arm, statement: statement, binds: binds }
          end
        end
      end
    ensure
      detach(hook)
    end

    def explain_statement(pg, statement, values, reverse:)
      # Use the real Rails session configuration and exact compiled SQL/binds;
      # all execution, including EXPLAIN ANALYZE, is read-only.
      pg.exec("BEGIN READ ONLY").clear
      pg.exec("SET LOCAL statement_timeout = '5s'").clear
      pg.exec("PREPARE phase3_latest AS #{statement.sql}").clear
      params = values.map { |value| sql_literal(pg, value) }.join(", ")
      execute = "EXECUTE phase3_latest#{"(#{params})" unless params.empty?}"
      modes = %w[force_generic_plan force_custom_plan]
      modes.reverse! if reverse
      plans = {}
      repeated = modes.index_with { [] }
      18.times do |index|
        modes.rotate(index).each do |mode|
          pg.exec("SET LOCAL plan_cache_mode = #{mode}").clear
          doc = pg.exec("EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, SUMMARY ON, FORMAT JSON) #{execute}") do |result|
            JSON.parse(result.getvalue(0, 0)).fetch(0)
          end
          # Discard the first three pairs; retain an entire warmed plan for each mode.
          next if index < 3

          plans[mode] ||= doc
          repeated.fetch(mode) << doc.slice("Planning Time", "Execution Time").merge(
            doc.fetch("Plan").slice("Shared Hit Blocks", "Shared Read Blocks", "Actual Rows"),
          )
        end
      end
      pg.exec("DEALLOCATE phase3_latest").clear
      pg.exec("SET LOCAL plan_cache_mode = auto").clear
      pg.exec("PREPARE phase3_latest AS #{statement.sql}").clear
      12.times { pg.exec(execute).clear }
      automatic = pg.exec("SELECT generic_plans, custom_plans FROM pg_prepared_statements WHERE name = 'phase3_latest'") do |result|
        result[0].transform_values(&:to_i)
      end
      [plans, repeated, automatic]
    ensure
      if pg.transaction_status != PG::PQTRANS_IDLE
        pg.exec("ROLLBACK").clear
      end
      pg.exec("DEALLOCATE phase3_latest").clear unless pg.finished?
    end

    def sql_literal(pg, value)
      case value
      when nil then "NULL"
      when true then "TRUE"
      when false then "FALSE"
      when Integer then value.to_s
      when String then pg.escape_literal(value)
      when Time, DateTime then pg.escape_literal(value.iso8601(6))
      when Date then pg.escape_literal(value.iso8601)
      when Array then pg.escape_literal(PG::TextEncoder::Array.new.encode(value))
      else raise "Unsupported Latest EXPLAIN bind type: #{value.class}"
      end
    end
  end
end
