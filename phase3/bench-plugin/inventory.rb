# frozen_string_literal: true

module QsqlTopicListPhase3
  module Inventory
    LABEL = QsqlTopicListMeasure::LABEL
    TRACE = :phase4_sql_trace
    REPEATS = 3
    DRIVER_METHODS = QsqlTopicListBench::PhysicalPG::METHODS.except(:result).merge(sync: [:pipeline_sync], wait: %i[get_result get_last_result async_get_last_result sync_get_last_result]).freeze

    private

    # sql.qsql is the native statement inventory. Observe the wire boundary as
    # an independent completeness check and to count Sync, not one RTT per send.
    def with_sql_capture
      bridge = Qsql::Rails.install_notifications unless Rails.application.config.qsql.notifications
      wrapper = Module.new do
        DRIVER_METHODS.each do |kind, methods|
          methods.each do |method|
            next unless PG::Connection.method_defined?(method)

            define_method(method) do |*args, **kwargs, &block|
              if (trace = QsqlTopicListBench.sql_trace) && !Thread.current[TRACE]
                Thread.current[TRACE] = true
                pipelined = pipeline_status != PG::PQ_PIPELINE_OFF
                started = QsqlTopicListBench.clock
                begin
                  result = super(*args, **kwargs, &block)
                ensure
                  elapsed = QsqlTopicListBench.clock - started
                  sql = if kind == :prepare || kind == :send_prepare
                    args[1]
                  elsif kind == :execute || kind == :send_execute
                    args[0]
                  end
                  name = args[0] if %i[prepare send_prepare execute_prepared send_execute_prepared].include?(kind)
                  prepared = trace.fetch(:prepared)[self]
                  prepared[name] = sql if name && sql && (result || kind == :send_prepare)
                  sql ||= prepared[name] if name
                  background = sql == ";" && Thread.current != trace[:rack_thread] &&
                    caller_locations(1, 36).any? { |frame| frame.to_s.include?("PostgreSQLAdapter#active?") } &&
                    caller_locations(1, 36).any? { |frame| frame.to_s.include?("Scheduler::Deferrable#do_work") }
                  trace[:pg] << { kind:, method:, pipelined:, label: sql&.[](LABEL, 1),
                    connection: object_id, started:, elapsed:, background: !!background, own: Thread.current == trace[:rack_thread] }
                  Thread.current[TRACE] = nil
                end
                result
              else
                super(*args, **kwargs, &block)
              end
            end
          end
        end
      end
      PG::Connection.prepend(wrapper)
      subscriptions = []
      subscriptions << ActiveSupport::Notifications.subscribe("sql.qsql") do |event|
        if trace = QsqlTopicListBench.sql_trace
          payload = event.payload
          trace[:qsql] << { label: payload.fetch(:label), prepared: payload.fetch(:prepared),
            duration_ns: (payload.fetch(:duration) * 1e9).round, rows: payload[:rows],
            error: payload[:error]&.class&.name, connection: payload.fetch(:connection).object_id }
        end
      end
      %i[ar mini instantiations].zip(%w[sql.active_record sql.mini_sql instantiation.active_record]).each do |key, name|
        subscriptions << ActiveSupport::Notifications.subscribe(name) do |_event|
          if trace = QsqlTopicListBench.sql_trace
            trace[key] += 1
          end
        end
      end
      yield
    ensure
      subscriptions&.each { |id| ActiveSupport::Notifications.unsubscribe(id) }
      Qsql.unsubscribe(bridge) if bridge
      detach(wrapper)
    end

    def observe(username, path, arm)
      prepared = Hash.new { |all, pg| all[pg] = {} }
      # Hold the chosen Rails lease across the priming query and Rack call.
      # Snapshot only its live names, before the trace and the measured split.
      pool = ActiveRecord::Base.connection_pool
      pg = pool.lease_connection.raw_connection
      result = pg.exec("SELECT name, statement FROM pg_prepared_statements")
      prepared[pg] = result.values.to_h
      result.clear
      trace = { rack_thread: Thread.current, pg: [], qsql: [], ar: 0, mini: 0, instantiations: 0, prepared: }
      begin
        @bench.sql_trace = trace
        started = @bench.clock
        response = request(username, path, arm)
        elapsed = @bench.clock - started
      ensure
        @bench.sql_trace = nil
        pool.release_connection
      end
      assert_page!(username, path, response)
      probes, pg = trace.fetch(:pg).partition { |event| event[:background] }
      calls = pg.select { |event| %i[execute execute_prepared send_execute send_execute_prepared].include?(event[:kind]) }
      trips = pg.count { |event| event[:kind] == :sync || (!event[:pipelined] && event[:kind] != :wait) }
      pipelined = pg.count { |event| event[:kind] == :sync }
      qsql = trace.fetch(:qsql)
      errors = []
      errors << "No physical statements" if calls.empty?
      if arm == "ar"
        errors << "No ActiveRecord events" if trace[:ar].zero?
        errors << "qsql statements on AR" if qsql.any?
      else
        errors << "AR/MiniSql SQL or AR instantiations" if trace.values_at(:ar, :mini, :instantiations).any?(&:positive?)
        errors << "Unlabeled execution or mismatched sql.qsql events" unless
          calls.map { |event| [event[:label], event[:connection]] }.tally ==
            qsql.map { |event| [event[:label], event[:connection]] }.tally
        errors << "Unlabeled PostgreSQL prepare or catalog read" if pg.any? do |event|
          %i[prepare send_prepare execute send_execute].include?(event[:kind]) && !event[:label]
        end
        errors << "qsql notification had an error" if qsql.any? { |event| event[:error] }
        errors << "Wrong preparation mode" unless qsql.any? { |event| event[:prepared] } == (arm != "native-unprepared")
        errors << "Wrong paging path" unless qsql.any? { |event| event[:label].start_with?("#{Legacy.name}::") } == (arm == "phase3-native")
        errors << "Wrong number of pipeline batches" unless arm == "phase3-native" ? pipelined.zero? : pipelined.positive?
      end
      pg_wall = span_ns(merge_spans(pg.select { |event| event[:own] }.map { |event|
        [event[:started], event[:started] + event[:elapsed]]
      }))
      trace.except(:rack_thread, :prepared).merge(statements: calls.size, round_trips: trips, pipeline_syncs: pipelined,
        background_probes: probes.size, errors:, request_ns: elapsed, pg_wall_ns: pg_wall, outside_pg_ns: elapsed - pg_wall,
        # qsql pipeline durations overlap; sum would charge the same RTT many times.
        # Attribute time by consuming the underlying driver waits as well.
        qsql_statement_duration_sum_ns: qsql.sum { |event| event[:duration_ns] })
    end

    def sql_samples(users, arms:, label:, repeats: REPEATS)
      rows = []
      with_sql_capture do
        # Capture prepares first; no timing windows include connection setup or JIT Describe.
        users.each { |user| order(0, arms:).each { |_, arm, path| observe(user, path, arm) } }
        artifact("#{label}-requests.jsonl") do |out|
          users.each do |user|
            repeats.times do |repeat|
              order(repeat, arms:).each do |page, arm, path|
                data = observe(user, path, arm).merge(username: user, page:, variant: arm, repeat: repeat + 1)
                rows << data
                jsonl(out, data)
              end
            end
          end
        end
      end
      errors = rows.flat_map do |row|
        row.fetch(:errors).map { |error| "#{row.values_at(:username, :page, :variant, :repeat).join('/')}: #{error}" }
      end
      write_json("#{label}-summary.json", passed: errors.empty?, errors:,
        by_user: by_user(rows) { |samples|
          numeric_summary(samples.map { |row| row.except(:pg, :qsql, :errors) }, :repeat).merge(
            requests: samples.size, labels: samples.flat_map { |row| row[:qsql].map { |event| event[:label] } }.uniq.sort,
          )
        })
      fail_gate!(label, errors)
    end
  end
end
