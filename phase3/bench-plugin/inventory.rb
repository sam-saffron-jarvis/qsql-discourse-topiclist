# frozen_string_literal: true

module QsqlTopicListPhase3
  module Inventory
    EXECUTIONS = QsqlTopicListMeasure::EXECUTION_KINDS
    LABEL = QsqlTopicListMeasure::LABEL
    REPEATS = 3

    private

    def zero_sql(users)
      # Check warm requests like the timed runs, with any one-off Rails schema
      # cache and qsql first-execution preparation populated before observing.
      users.each do |username|
        order(0).each { |_, arm, path| assert_page!(username, path, request(username, path, arm)) }
      end
      @server_prepared_sql = QsqlTopicListPhase3.prepared_catalogs.each_with_object({}) do |db, known|
        db.catalog("SELECT name, statement FROM pg_prepared_statements").each do |name, sql|
          raise "Conflicting prepared statement name #{name}" if known.key?(name) && known[name] != sql

          known[name] = sql
        end
      end
      wrapper = @bench::PhysicalPG.install
      subscriptions = []
      subscriptions << subscribe_sql("sql.active_record", :ar)
      subscriptions << subscribe_sql("sql.mini_sql", :mini_sql)
      subscriptions << ActiveSupport::Notifications.subscribe("instantiation.active_record") do |*args|
        if records = Thread.current[:phase3_instantiations]
          records << args.last.slice(:class_name, :record_count)
        end
      end
      write_json("pg-hooks.json", methods: wrapper.instance_methods(false).sort)
      rows = []
      failures = []
      artifact("sql-requests.jsonl") do |file|
        users.each do |username|
          repeats = @mode == "smoke" ? 1 : REPEATS
          repeats.times do |index|
            order(index).each do |page, arm, path|
              keys = { username: username, page: page, variant: arm, repeat: index + 1 }
              records = []
              Thread.current[:phase3_instantiations] = records
              begin
                sql, = observe_request(username, path, arm)
              ensure
                Thread.current[:phase3_instantiations] = nil
              end
              sql[:ar_instantiations] = records
              pg, ar, mini = sql.values_at(:pg, :ar, :mini_sql)
              probes, request_pg = pg.partition { |event| background_probe?(event, sql.fetch(:rack_thread)) }
              errors = statement_errors(arm, sql)
              failures.concat(errors.map { |error| "#{username}/#{page}/#{arm} ##{index + 1}: #{error}" })
              jsonl(file, keys.merge(sql).merge(violations: errors))
              rows << keys.merge(
                pg_executions: request_pg.count { |event| EXECUTIONS.include?(event[:kind]) },
                prepared_executions: request_pg.count { |event| event[:kind] == :execute_prepared },
                ar_events: ar.size, ar_cached_events: ar.count { |event| event[:cached] }, mini_sql_events: mini.size,
                off_thread_pg_calls: pg.count { |event| event[:thread] != sql.fetch(:rack_thread) },
                scheduler_health_probes: probes.size,
                labels: pg.filter_map { |event| event[:label] }.uniq.sort,
                native_labels: pg.filter_map { |event| @native_sql[event[:sql]] }.uniq.sort,
              )
            end
          end
        end
      end
      write_json(
        "sql-summary.json",
        passed: failures.empty?, violations: failures,
        accounting: "Warm Rack windows; exclude only Scheduler::Deferrable PostgreSQLAdapter#active? off-thread semicolon health probes (retained in raw capture); all other threads checked. Includes cached AR notifications. Prepared SQL is resolved from observed prepares or the live PostgreSQL prepared catalog; captures exclude bind arguments but SQL literals can contain secrets.",
        by_user: by_user(rows) do |samples|
          numeric_summary(samples, :repeat).merge(
            requests: samples.size, labels: samples.flat_map { |row| row[:labels] }.uniq.sort,
            native_labels: samples.flat_map { |row| row[:native_labels] }.uniq.sort,
          )
        end,
      )
      fail_gate!("zero-sql", failures)
    ensure
      subscriptions&.each { |subscription| ActiveSupport::Notifications.unsubscribe(subscription) }
      detach(wrapper)
    end

    def annotate_sql(sql)
      # Phase 2's classifier knows how to correlate Rails notifications with
      # wire calls. Preserve actual text already observed by its PG hook. Do
      # not credit a registry-only guess for any unobserved prepared name.
      super
      sql.fetch(:pg).each do |event|
        next unless event[:kind] == :execute_prepared
        next if event[:sql_source] == "connection prepared map"

        event[:sql] = @server_prepared_sql[event[:statement_name]]
        event[:sql_source] = "pg_prepared_statements" if event[:sql]
        event[:sql_source] = nil unless event[:sql]
        event[:label] = event[:sql]&.match(LABEL)&.[](1)
      end
    end

    def background_probe?(event, thread)
      event[:thread] != thread && event[:method] == :query && event[:sql] == ";" &&
        !event[:error_class] &&
        event.fetch(:stack).any? { |frame| frame.include?("PostgreSQLAdapter#active?") } &&
        event.fetch(:stack).any? { |frame| frame.include?("Scheduler::Deferrable#do_work") }
    end

    def statement_errors(arm, sql)
      pg, ar, mini = sql.values_at(:pg, :ar, :mini_sql)
      pg = pg.reject { |event| background_probe?(event, sql.fetch(:rack_thread)) }
      executions = pg.select { |event| EXECUTIONS.include?(event[:kind]) }
      errors = []
      errors << "no physical PG executions" if executions.empty?
      if arm == "ar"
        errors << "no ActiveRecord SQL events on baseline" if ar.empty?
        errors << "qsql caller on baseline" if pg.any? { |event| event[:source] == "qsql" }
        return errors
      end

      if arm.start_with?("native-") && sql.fetch(:ar_instantiations).present?
        errors << "ActiveRecord models instantiated: #{sql.fetch(:ar_instantiations)}"
      end
      errors << "#{ar.size} ActiveRecord SQL events" unless ar.empty?
      errors << "#{mini.size} MiniSql SQL events" unless mini.empty?
      pg.each_with_index do |event, index|
        context = "pg[#{index}] #{event[:kind]} #{event[:thread] == sql[:rack_thread] ? 'Rack thread' : 'off-thread'}"
        errors << "#{context}: origin #{event[:source]}, expected qsql" unless event[:source] == "qsql"
        if QsqlTopicListMeasure::SQL_CALLS.include?(event[:kind]) && !event[:label]
          errors << "#{context}: missing a physical SQL label"
        end
        errors << "#{context}: #{event[:error_class]}" if event[:error_class]
      end

      if arm == "native-unprepared"
        errors << "prepare/execute_prepared calls on prepare:false path" if pg.any? { |event| %i[prepare execute_prepared].include?(event[:kind]) }
      elsif executions.none? { |event| event[:kind] == :execute_prepared && !event[:statement_name].to_s.empty? }
        errors << "no named prepared execution"
      end
      if arm == "phase2-prepared"
        errors << "no Phase 2 executions on frozen arm" unless executions.any? { |event| event[:label]&.start_with?("Phase2::") }
        errors << "native SQL on frozen arm" if executions.any? { |event| @native_sql.key?(event[:sql]) }
      else
        errors << "no native executions on Phase 3 arm" unless executions.any? { |event| @native_sql.key?(event[:sql]) }
        errors << "frozen Phase 2 SQL on native arm" if executions.any? { |event| event[:label]&.start_with?("Phase2::") }
      end
      errors
    end
  end
end
