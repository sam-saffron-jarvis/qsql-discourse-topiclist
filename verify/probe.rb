# frozen_string_literal: true

module QsqlTopicListVerify
  module Probe
    SIMPLE = %i[exec query async_exec async_query sync_exec sync_query exec_params async_exec_params sync_exec_params send_query send_query_params].freeze
    PREPARED = %i[exec_prepared async_exec_prepared sync_exec_prepared send_query_prepared].freeze
    SETUP = %i[prepare async_prepare sync_prepare send_prepare describe_prepared async_describe_prepared send_describe_prepared].freeze
    WAITS = %i[get_result async_get_result sync_get_result get_last_result block].freeze
    LABEL = %r{\A/\* Phase2::[\w:]+ \*/}

    def self.install
      wrapper = Module.new
      (SIMPLE + PREPARED + SETUP + WAITS).each do |method|
        next unless PG::Connection.method_defined?(method)
        prepared = PREPARED.include?(method)
        kind = prepared || SIMPLE.include?(method) ? :execution : (SETUP.include?(method) ? :setup : :wait)
        wrapper.define_method(method) do |*args, **kwargs, &block|
          trace = Thread.current[:qsql_verify_trace]
          return super(*args, **kwargs, &block) unless trace && !trace[:inside_pg]
          trace[:inside_pg] = true
          began = QsqlTopicListVerify.clock
          begin
            super(*args, **kwargs, &block)
          ensure
            trace[:pg_ns] += QsqlTopicListVerify.clock - began
            trace[:inside_pg] = false
            unless kind == :wait
              trace[:count][kind] += 1
              if trace[:details]
                sql = prepared ? Phase2.prepared_sql(args.first) : args.first
                sql = Probe.clean(sql)
                trace[:pg] << { kind:, method:, backend_pid:, sql:, bind_count: args[1].is_a?(Array) ? args[1].size : 0 }
              end
            end
          end
        end
      end
      PG::Connection.prepend(wrapper)
      DiscourseEvent.singleton_class.prepend(EventLog)
      DiscoursePluginRegistry.singleton_class.prepend(ModifierLog)
    end

    module EventLog
      def trigger(event, ...)
        if (trace = Thread.current[:qsql_verify_trace]) && trace[:details]
          trace[:events] << event
        end
        super
      end
    end

    module ModifierLog
      def apply_modifier(name, ...)
        if (trace = Thread.current[:qsql_verify_trace]) && trace[:details]
          trace[:modifiers] << name
        end
        super
      end
    end

    def self.clean(sql)
      sql.is_a?(String) ? sql.gsub(/'[0-9a-f]{32,128}'/i, "'[redacted]'" ) : nil
    end

    def self.with_notifications
      subs = %w[sql.active_record sql.mini_sql].map do |name|
        ActiveSupport::Notifications.subscribe(name) do |event, _, _, _, payload|
          if (trace = Thread.current[:qsql_verify_trace]) && trace[:details]
            key = event == "sql.active_record" ? :ar : :mini
            trace[key] << { cached: !!payload[:cached], name: payload[:name], sql: clean(payload[:sql]) }
          end
        end
      end
      yield
    ensure
      subs&.each { |sub| ActiveSupport::Notifications.unsubscribe(sub) }
    end

    def self.request(client, path, arm, details:)
      trace = { details:, pg_ns: 0, count: Hash.new(0), pg: [], ar: [], mini: [], events: [], modifiers: [] }
      started = QsqlTopicListVerify.clock
      begin
        Thread.current[:qsql_verify_trace] = trace
        response = client.request(path, arm)
      ensure
        Thread.current[:qsql_verify_trace] = nil
      end
      trace[:request_ns] = QsqlTopicListVerify.clock - started
      trace[:outside_pg_ns] = trace[:request_ns] - trace[:pg_ns]
      client.assert_latest(response)
      trace.except(:details, :inside_pg)
    end

    def self.validate!(rows)
      rows.group_by { |r| [r[:user], r[:page], r[:repeat]] }.each do |group, samples|
        execution_traces = samples.to_h { |r| [r.fetch(:arm), r.fetch(:pg).select { |e| e[:kind] == :execution }] }
        arms = samples.index_by { |r| r.fetch(:arm) }
        samples.each do |r|
          arm = r.fetch(:arm)
          physical = execution_traces.fetch(arm)
          raise "No PostgreSQL execution: #{group}/#{arm}" if physical.empty?
          next if arm == :original_ar
          expected_method = arm == :qsql_prepared ? :exec_prepared : :exec_params
          raise "Unexpected protocol/label: #{group}/#{arm}" unless physical.all? do |e|
            # ActiveRecord takes simple protocol for empty bind lists.
            (e[:method] == expected_method || (arm == :rewritten_ar && e[:method] == :async_exec && e[:bind_count].zero?)) &&
              e[:sql]&.match?(LABEL)
          end
          raise "Unexpected PREPARE/DESCRIBE during warm inventory: #{group}/#{arm}" unless r[:count].fetch(:setup, 0).zero?
          raise "Unexpected MiniSql execution: #{group}/#{arm}" unless r[:mini].empty?
          if arm == :rewritten_ar
            raise "AR logical/physical SQL mismatch: #{group}/#{arm}" unless r[:ar].none? { |e| e[:cached] } &&
              r[:ar].map { |e| e[:sql] } == physical.map { |e| e[:sql] }
          else
            raise "Unexpected AR execution: #{group}/#{arm}" unless r[:ar].empty?
          end
        end
        rewritten = %i[rewritten_ar qsql_unprepared qsql_prepared].map do |arm|
          execution_traces.fetch(arm).map { |e| [e[:sql], e[:bind_count]] }
        end
        raise "Rewritten SQL text, order or bind arity differs: #{group}" unless rewritten.uniq.size == 1
      end
    end
  end
end
