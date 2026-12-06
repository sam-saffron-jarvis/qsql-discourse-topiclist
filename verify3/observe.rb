# frozen_string_literal: true

module Verify3
  module Observation
    PG_SQL = %i[exec query exec_params async_exec async_query async_exec_params sync_exec sync_query sync_exec_params send_query send_query_params].freeze
    PG_NAMED = %i[exec_prepared async_exec_prepared sync_exec_prepared send_query_prepared].freeze
    PG_CONTROL = %i[prepare async_prepare sync_prepare send_prepare describe_prepared async_describe_prepared sync_describe_prepared send_describe_prepared].freeze
    PG_RESULT = %i[get_result async_get_result sync_get_result get_last_result async_get_last_result sync_get_last_result block consume_input].freeze

    module RedisTrace
      def call(command, config, &block)
        super.tap { Verify3::Observation.redis([command], config, false) }
      end

      def call_pipelined(commands, config, &block)
        super.tap { Verify3::Observation.redis(commands, config, true) }
      end
    end

    def self.source
      caller_locations(2, 30).filter_map do |loc|
        path = loc.absolute_path || loc.path
        next if path.include?("/discourse-qsql-bench/verify3/") || path.include?("/vendor/")
        "#{path.delete_prefix(Rails.root.to_s + '/')}:#{loc.lineno}:#{loc.base_label}"
      end.first(5)
    end

    def self.redis(commands, config, pipelined)
      trace = Thread.current[:v3_trace]
      return unless trace
      origin = source
      commands.each do |command|
        verb = command.first.to_s.upcase
        first_arg = command[1].to_s
        kind = case first_arg
        when /generate_topic_thumbnail_enqueue_/ then "thumbnail-gate"
        when /all_flags|post_action_type/ then "flag-definitions"
        when /denied.*emoji|emoji.*denied/ then "denied-emoji"
        when /auth.*token|token.*auth|cookie/ then "auth"
        end
        trace[:redis] << [verb, config.respond_to?(:db) ? config.db : nil,
          Digest::SHA256.hexdigest(first_arg), kind, pipelined, origin]
      end
    end

    def trace_hooks
      created = []
      [[Jobs.singleton_class, :enqueue, :job], [MessageBus.singleton_class, :publish, :message_bus],
       [DiscourseEvent.singleton_class, :trigger, :event], [Scheduler::Defer.singleton_class, :later, :defer],
       [RateLimiter, :performed!, :rate_performed], [RateLimiter, :can_perform?, :rate_check],
       [Auth::DefaultCurrentUserProvider, :refresh_session, :refresh_session],
       [DiscoursePluginRegistry.singleton_class, :apply_modifier, :modifier]].each do |target, meth, kind|
        next unless target.method_defined?(meth)
        hook = Module.new do
          define_method(meth) do |*args, **kwargs, &block|
            if (trace = Thread.current[:v3_trace])
              first = [:job, :event, :message_bus, :defer, :modifier].include?(kind) ? args.first.to_s : nil
              trace[:effects] << [kind, first, Verify3::Observation.source]
            end
            super(*args, **kwargs, &block)
          end
        end
        target.prepend(hook)
        created << hook
      end
      labels = @labels
      request_thread = Thread.current
      outside = @outside
      pg = Module.new do
        (PG_SQL + PG_NAMED + PG_CONTROL + PG_RESULT).each do |meth|
          next unless PG::Connection.method_defined?(meth)
          define_method(meth) do |*args, **kw, &block|
            trace = Thread.current[:v3_trace]
            profile = Thread.current[:v3_pg_spans]
            off = !Thread.current.equal?(request_thread) && !PG_RESULT.include?(meth)
            return super(*args, **kw, &block) unless trace || profile || off
            return super(*args, **kw, &block) if Thread.current[:v3_pg_guard]
            tracked = Thread.current[:v3_pg_guard] = true
            start = Verify3.clock
            super(*args, **kw, &block)
          ensure
            if tracked
              finish = Verify3.clock
              profile << [start, finish] if profile
              if (trace || off) && !PG_RESULT.include?(meth)
                sql = if PG_NAMED.include?(meth)
                  labels[args.first]
                elsif PG_SQL.include?(meth)
                  args.first.to_s[%r{\A/\* (.*?) \*/}, 1]
                end
                info = [meth, sql, args.first == ";", Verify3::Observation.source]
                (trace ? trace[:pg] : outside) << info
              end
              Thread.current[:v3_pg_guard] = nil
            end
          end
        end
      end
      PG::Connection.prepend(pg)
      created << pg
      created
    end

    def observe
      @outside = []
      hooks = trace_hooks
      RedisClient.register(RedisTrace)
      subscriptions = %w[sql.active_record sql.mini_sql instantiation.active_record cache_read.active_support].map do |name|
        ActiveSupport::Notifications.subscribe(name) do |*args|
          if (trace = Thread.current[:v3_trace])
            payload = args.last
            trace[:notifications] << [name, payload[:name], payload[:cached], payload[:record_count], payload[:class_name]]
          end
        end
      end
      file("request-work.jsonl") do |io|
        USERS.each do |username|
          PATHS.each_key do |page|
            ARMS.each_key do |arm|
              trace = { username:, page:, arm:, redis: [], pg: [], notifications: [], effects: [] }
              begin
                Thread.current[:v3_trace] = trace
                response = request(page, arm, username, capture: true)
                trace[:response_cookie_names] = response.last
                trace[:response_hash] = Digest::SHA256.hexdigest(response[2])
              ensure
                Thread.current[:v3_trace] = nil
                io.puts(JSON.generate(trace))
              end
            end
          end
        end
      end
      write("prepared-after-baseline.json", prepared_catalog)
      split if @mode == "full"
    ensure
      subscriptions&.each { |subscription| ActiveSupport::Notifications.unsubscribe(subscription) }
      hooks&.each { |hook| hook.remove_method(*hook.instance_methods(false)) }
      write("off-thread-pg.json", @outside)
    end

    def split
      hooks = [[TopicListData::Page.singleton_class, :load, :data],
               [TopicListData::Renderer.singleton_class, :dump, :serialization],
               [TopicListData::Auth::CookieToken.singleton_class, :lookup, :data],
               [Qsql::DB, :exec, :data]].map do |target, method_name, kind|
        hook = Module.new do
          define_method(method_name) do |*args, **kwargs, &block|
            Phase2.measure(kind) { super(*args, **kwargs, &block) }
          end
        end
        target.prepend(hook)
        hook
      end
      file("split.jsonl") do |io|
        20.times do |i|
          ordered = i.odd? ? cells.reverse : cells
          ordered.each do |page, arm|
            pg = []
            begin
              Thread.current[:v3_pg_spans] = pg
              _, times = Phase2.with_measurements { request(page, arm) }
            ensure
              Thread.current[:v3_pg_spans] = nil
            end
            pg_total = pg.sum { |a, b| b - a }
            data = times.fetch(:data_ns) - overlap(times.fetch(:data_spans), pg)
            serialization = times.fetch(:serialization_ns) - overlap(times.fetch(:serialization_spans), pg)
            total = times.fetch(:request_ns)
            raise "missing split spans #{arm}/#{page}" unless data.positive? && serialization.positive? && pg_total.positive?
            io.puts(JSON.generate({ page:, arm:, repeat: i + 1, data_ns: data, serialization_ns: serialization,
              pg_ns: pg_total, other_ns: total - pg_total - data - serialization, total_ns: total }))
          end
        end
      end
    ensure
      hooks&.each { |hook| hook.remove_method(*hook.instance_methods(false)) }
    end

    def overlap(spans, driver)
      spans.sum do |a, b|
        driver.sum { |x, y| [[b, y].min - [a, x].max, 0].max }
      end
    end
  end
end
