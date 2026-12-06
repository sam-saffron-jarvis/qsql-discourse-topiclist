# frozen_string_literal: true

require "fileutils"
require "json"
require "rack/mock"
require "time"
require "uri"

module QsqlTopicListBench
  USERNAME = "qsql_viewer"
  DEFAULT_PASSWORD = "QsqlPhaseOne!Bench927"
  PAGES = { "P1" => "/latest.json", "P2" => "/latest.json?page=1" }.freeze
  PAGE_SIZE = 30
  WARMUPS = 200
  ROUNDS = 15
  REQUESTS_PER_ROUND = 100
  INVENTORY_REPEATS = 20
  CACHE_EVENTS = /\Acache_.*\.active_support\z/
  TRACE_KEY = :qsql_topic_list_bench_cache_trace
  PG_GUARD = :qsql_topic_list_bench_pg_guard
  MODES = %w[smoke timed inventory all].freeze
  ROOT = Rails.root.to_s.delete_suffix("/") + "/"
  BENCH_FILE = File.expand_path(__FILE__)

  def self.clock
    Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
  end

  def self.frames
    caller_locations.filter_map do |location|
      path = location.absolute_path || location.path
      next unless path.start_with?(ROOT) && path != BENCH_FILE
      next if path.end_with?("/phase2/adapter.rb")

      relative = path.delete_prefix(ROOT)
      next unless relative.start_with?("app/", "lib/", "config/", "plugins/")

      component = relative.start_with?("plugins/") ? relative.split("/", 3)[1] : "core"
      { component: component, file: relative, line: location.lineno, method: location.label }
    end.first(6)
  end

  # Used only for a single configured origin. Keep Set-Cookie values URL-encoded as sent.
  class CookieJar
    def initialize
      @cookies = {}
    end

    def header(uri)
      @cookies.filter_map do |(name, path), (value, secure)|
        next if secure && uri.scheme != "https"
        next unless uri.path == path || uri.path.start_with?(path.end_with?("/") ? path : "#{path}/")

        [path.length, "#{name}=#{value}"]
      end.sort_by { |length, _| -length }.map(&:last).join("; ")
    end

    def update(set_cookie, uri)
      Array(set_cookie).each do |value|
        value.each_line do |line|
          pair, *attributes = line.strip.split(/;\s*/)
          name, value = pair.to_s.split("=", 2)
          next unless value

          attrs = attributes.to_h do |attribute|
            key, val = attribute.split("=", 2)
            [key.downcase, val || true]
          end
          domain = attrs["domain"].to_s.downcase.delete_prefix(".")
          host = uri.host.downcase
          next unless domain.empty? || domain == host || host.end_with?(".#{domain}")
          next if attrs["secure"] && uri.scheme != "https"

          default_path = uri.path.sub(%r{/[^/]*\z}, "")
          default_path = "/" if default_path.empty?
          path = attrs["path"].to_s.start_with?("/") ? attrs["path"] : default_path
          key = [name, path]
          expired =
            if attrs["max-age"]
              attrs["max-age"].to_i <= 0
            elsif attrs["expires"]
              begin
                Time.httpdate(attrs["expires"]) <= Time.now
              rescue ArgumentError
                false
              end
            end
          if value.empty? || expired
            @cookies.delete(key)
          else
            @cookies[key] = [value, attrs["secure"]]
          end
        end
      end
    end

    def names
      @cookies.keys.map(&:first).uniq
    end
  end

  class RackClient
    Response = Struct.new(:status, :headers, :body, keyword_init: true) do
      def header(name)
        headers[name] || headers[name.downcase] ||
          headers.find { |key, _| key.casecmp?(name) }&.last
      end

      def username
        header("X-Discourse-Username") || header("Discourse-Username")
      end
    end

    attr_reader :base_url

    def initialize(base_url, username: USERNAME, variant: nil)
      @username = username
      @variant = variant
      @base_url = base_url.sub(%r{/+\z}, "")
      uri = URI(@base_url)
      unless %w[http https].include?(uri.scheme) && uri.host && !uri.userinfo && !uri.query && !uri.fragment
        raise "QSQL_BASE_URL must be a Discourse HTTP(S) base URL without credentials or query"
      end
      @origin = "#{uri.scheme}://#{uri.authority}"
      @host = uri.authority
      @ip = ENV.fetch("QSQL_REMOTE_ADDR", "127.0.0.1")
      @cookies = CookieJar.new
      @app = Rails.application
    end

    def call(path, method: "GET", form: nil, csrf: nil, capture: false, variant: @variant)
      uri = URI(@base_url + path)
      env = Rack::MockRequest.env_for(
        uri.to_s,
        method: method,
        input: form ? URI.encode_www_form(form) : "",
        "HTTP_HOST" => @host,
        "HTTP_ACCEPT" => "application/json",
        "HTTP_ACCEPT_LANGUAGE" => "en",
        "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
        "HTTP_USER_AGENT" => "Mozilla/5.0 (X11; Linux x86_64) QsqlTopicListBench/1.0",
        "REMOTE_ADDR" => @ip,
      )
      cookie_header = @cookies.header(uri)
      env["HTTP_COOKIE"] = cookie_header unless cookie_header.empty?
      if form
        env["CONTENT_TYPE"] = "application/x-www-form-urlencoded"
        env["HTTP_ORIGIN"] = @origin
        env["HTTP_REFERER"] = @base_url + "/login"
      end
      env["HTTP_X_CSRF_TOKEN"] = csrf if csrf
      env["HTTP_X_QSQL_BENCH"] = variant if variant && method == "GET" && uri.path.end_with?("/latest.json")

      status, headers, body = @app.call(env)
      bytes = +"".b if capture
      begin
        body.each { |part| bytes << part if capture }
      ensure
        body.close if body.respond_to?(:close)
      end
      response = Response.new(status: status, headers: headers, body: bytes)
      if set_cookie = headers["set-cookie"] || headers["Set-Cookie"]
        @cookies.update(set_cookie, uri)
      end
      response
    end

    def login!
      csrf_response = call("/session/csrf.json", capture: true)
      token = json!(csrf_response, "GET /session/csrf.json")["csrf"]
      raise "GET /session/csrf.json returned no CSRF token" unless token.is_a?(String) && !token.empty?

      response = call(
        "/session.json",
        method: "POST",
        form: { login: @username, password: ENV.fetch("QSQL_PASSWORD", DEFAULT_PASSWORD) },
        csrf: token,
        capture: true,
      )
      data = json!(response, "POST /session.json")
      cookie_name = Auth::DefaultCurrentUserProvider::TOKEN_COOKIE
      unless data.is_a?(Hash) && !data["error"] && @cookies.names.include?(cookie_name)
        rejection!(response, "POST /session.json (expected Discourse auth cookie)", data)
      end
    end

    def json!(response, label)
      data = JSON.parse(response.body)
      unless response.status == 200 && json_content_type?(response)
        rejection!(response, label, data)
      end
      data
    rescue JSON::ParserError
      rejection!(response, label)
    end

    def assert_page!(response, path)
      unless response.status == 200 && response.username == @username && json_content_type?(response)
        rejection!(response, "GET #{path} (expected HTTP 200 JSON as #{@username})")
      end
    end

    private

    def json_content_type?(response)
      response.header("Content-Type")&.start_with?("application/json")
    end

    def rejection!(response, label, data = nil)
      # Never print raw bodies, credentials, CSRF, Set-Cookie, or auth headers.
      diagnostic =
        if data.is_a?(Hash)
          "json_keys=#{data.keys.sort.inspect}, reason=#{data['reason'].to_s[/\A[a-z0-9_ -]{1,50}\z/i].inspect}"
        elsif data == ["BAD CSRF"]
          "BAD CSRF"
        else
          "matching_username_header=#{response.username == @username}"
        end
      redirect = response.header("Location") ? ", redirect present" : ""
      raise "#{label}: HTTP #{response.status}, #{response.header('Content-Type').inspect}#{redirect}; #{diagnostic}"
    end
  end

  # Track physical PostgreSQL calls independently of Active Record's logical events.
  module PhysicalPG
    METHODS = {
      execute: %i[exec query exec_params async_exec async_query async_exec_params sync_exec sync_query sync_exec_params],
      execute_prepared: %i[exec_prepared async_exec_prepared sync_exec_prepared],
      prepare: %i[prepare async_prepare sync_prepare],
      describe: %i[describe_prepared async_describe_prepared sync_describe_prepared describe_portal async_describe_portal sync_describe_portal],
      close_prepared: %i[close_prepared async_close_prepared sync_close_prepared close_portal async_close_portal sync_close_portal],
      send_execute: %i[send_query send_query_params],
      send_execute_prepared: %i[send_query_prepared],
      send_prepare: %i[send_prepare],
      send_describe: %i[send_describe_prepared send_describe_portal],
      send_close_prepared: %i[send_close_prepared send_close_portal],
      result: %i[get_result async_get_result sync_get_result get_last_result async_get_last_result sync_get_last_result block consume_input flush async_flush sync_flush],
    }.freeze

    def self.install
      wrappers = Module.new do
        METHODS.each do |kind, names|
          names.each do |name|
            next unless PG::Connection.method_defined?(name)

            define_method(name) do |*args, **kwargs, &block|
              trace = QsqlTopicListBench.sql_trace
              if trace && !Thread.current[PG_GUARD]
                if trace[:lean]
                  PhysicalPG.record_lean(trace, kind) { super(*args, **kwargs, &block) }
                else
                  PhysicalPG.record(trace, self, kind, name, args) { super(*args, **kwargs, &block) }
                end
              else
                super(*args, **kwargs, &block)
              end
            end
          end
        end
      end
      PG::Connection.prepend(wrappers)
      wrappers
    end

    # Separate minimal observer for the time split: no AR notifications or stacks.
    def self.record_lean(trace, kind)
      Thread.current[PG_GUARD] = true
      started = QsqlTopicListBench.clock
      yield
    ensure
      finished = QsqlTopicListBench.clock
      trace[:spans] << { kind: kind, started_ns: started, duration_ns: finished - started, result_calls: [] }
      Thread.current[PG_GUARD] = nil
    end

    def self.record(trace, connection, kind, name, args)
      Thread.current[PG_GUARD] = true
      started_ns = QsqlTopicListBench.clock
      result = yield
    rescue Exception => error
      error_class = error.class.name
      raise
    ensure
      finished_ns = QsqlTopicListBench.clock
      begin
        pending = trace[:pending]
        if kind == :result
          if event = pending[connection]
            event[:result_wait_ns] += finished_ns - started_ns
            event[:result_calls] << { method: name, started_ns: started_ns, duration_ns: finished_ns - started_ns }
            if (name.to_s.end_with?("get_result") && result.nil?) || name.to_s.end_with?("get_last_result")
              pending.delete(connection)
            end
          end
        else
          base_kind = kind.to_s.delete_prefix("send_").to_sym
          prepared = connection.instance_variable_get(:@qsql_bench_prepared) || {}
          statement = args[0] unless base_kind == :execute
          sql =
            case base_kind
            when :execute then args[0]
            when :prepare then args[1]
            when :execute_prepared then prepared[statement]
            end
          if !error_class && base_kind == :prepare
            prepared[statement] = sql
            connection.instance_variable_set(:@qsql_bench_prepared, prepared)
          elsif !error_class && base_kind == :close_prepared && name.to_s.end_with?("_prepared")
            prepared.delete(statement)
          end
          event = {
            method: name,
            kind: base_kind,
            sql: sql,
            statement_name: statement,
            started_ns: started_ns,
            duration_ns: finished_ns - started_ns,
            result_wait_ns: 0,
            result_calls: [],
            error_class: error_class,
            thread: Thread.current.object_id,
            caller: QsqlTopicListBench.frames,
          }
          trace[:pg] << event
          if kind.to_s.start_with?("send_") && !error_class
            event[:nonblocking] = true
            pending[connection] = event
          end
        end
      ensure
        Thread.current[PG_GUARD] = nil
      end
    end
  end

  # The process runs one Rack request at a time. Include possible worker-thread
  # SQL during that window and retain its thread ID so attribution is visible.
  class << self
    attr_accessor :sql_trace
  end

  module RedisTrace
    def call(command, config)
      trace = Thread.current[TRACE_KEY]
      return super unless trace

      RedisTrace.record(trace, [command], false) { super }
    end

    def call_pipelined(commands, config)
      trace = Thread.current[TRACE_KEY]
      return super unless trace

      RedisTrace.record(trace, commands, true) { super }
    end

    def self.record(trace, commands, pipelined)
      started_ns = QsqlTopicListBench.clock
      yield
    ensure
      duration_ns = QsqlTopicListBench.clock - started_ns
      trace << {
        backend: "redis",
        commands: commands.map { |command| command.first.to_s.upcase },
        pipelined: pipelined,
        duration_ns: duration_ns,
        caller: QsqlTopicListBench.frames,
      }
    end
  end

  class Run
    def initialize(mode)
      raise "Use RAILS_ENV=production" unless Rails.env.production?

      @mode = mode
      @output = File.join(ENV.fetch("QSQL_OUTPUT", Rails.root.join("plugins/discourse-qsql-bench/results").to_s), mode)
      FileUtils.mkdir_p(@output, mode: 0o700)
      @client = RackClient.new(ENV.fetch("QSQL_BASE_URL") { Discourse.base_url })
    end

    def run
      write_json("run.json", runtime)
      measure_set("smoke") do
        @client.login!
        verify_pages!("P1.json", "P2.json")
      end
      return if @mode == "smoke"

      measure_set("warmup") { warmup }
      measure_set("timed") { timed } if %w[timed all].include?(@mode)
      if %w[inventory all].include?(@mode)
        measure_set("sql_split") { sql_time_split }
        measure_set("sql") { sql_inventory }
        measure_set("cache") { cache_inventory }
      end
      measure_set("verify_after") { verify_pages!("P1-after.json", "P2-after.json") }
    end

    private

    def runtime
      viewer = User.find_by!(username: USERNAME)
      raise "#{USERNAME} is not an active regular member" unless viewer.active? && !viewer.staff? && viewer.email_confirmed?

      restricted = Category.where(read_restricted: true)
      if ENV["QSQL_RESTRICTED_CATEGORY_ID"]
        restricted = restricted.where(id: Integer(ENV.fetch("QSQL_RESTRICTED_CATEGORY_ID")))
      end
      @restricted_ids = restricted.pluck(:id)
      raise "No restricted category matched; check fixture and QSQL_RESTRICTED_CATEGORY_ID" if @restricted_ids.empty?

      config = ActiveRecord::Base.connection_pool.db_config.configuration_hash
      prepared = ActiveRecord::Base.connection_pool.with_connection(&:prepared_statements)
      {
        mode: @mode,
        pid: Process.pid,
        rails: Rails.version,
        rails_env: Rails.env.to_s,
        ruby: RUBY_DESCRIPTION,
        yjit_enabled: defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled? : false,
        eager_load: Rails.application.config.eager_load,
        rack_miniprofiler: GlobalSetting.load_mini_profiler,
        middleware: Rails.application.middleware.map { |entry| entry.klass.to_s },
        database: config.slice(:adapter, :database, :host, :port, :pool, :checkout_timeout, :prepared_statements, :advisory_locks),
        prepared_statements_effective: prepared,
        gems: %w[activerecord pg mini_sql rack redis redis-client].to_h do |name|
          [name, Gem.loaded_specs[name]&.version&.to_s]
        end,
        plugins_loaded: Discourse.plugins.map(&:name).sort,
        plugins_enabled: Discourse.plugins.select(&:enabled?).map(&:name).sort,
        base_url: @client.base_url,
        username: USERNAME,
        user_id: viewer.id,
        trust_level: viewer.trust_level,
        restricted_category_ids: @restricted_ids,
        paths: PAGES,
        page_size: PAGE_SIZE,
        warmups_per_page: WARMUPS,
        rounds: ROUNDS,
        requests_per_page_per_round: REQUESTS_PER_ROUND,
        inventory_repeats_per_page: INVENTORY_REPEATS,
      }
    end

    def snapshot
      cgroup = File.read("/proc/self/cgroup").lines.filter_map { |line| line[/\A0::(.*)/, 1] }.first
      cpu_dir = [File.join("/sys/fs/cgroup", cgroup.to_s), "/sys/fs/cgroup"].find do |path|
        File.readable?(File.join(path, "cpu.max"))
      end
      {
        at_utc: Time.now.utc.iso8601(6),
        loadavg: read_optional("/proc/loadavg"),
        cgroup_v2: cgroup,
        cpu_cgroup_dir: cpu_dir,
        cpu_max: cpu_dir && read_optional(File.join(cpu_dir, "cpu.max")),
        cpu_stat: cpu_dir && read_optional(File.join(cpu_dir, "cpu.stat")),
      }
    end

    def read_optional(path)
      File.read(path).strip
    rescue SystemCallError
      nil
    end

    def measure_set(name)
      start = snapshot
      completed = false
      puts "[qsql-bench] #{name} -> #{@output}"
      result = yield
      completed = true
      result
    ensure
      write_json("#{name}-environment.json", before: start, after: snapshot, completed: completed)
    end

    def verify_pages!(*filenames)
      checks = PAGES.map do |page, path|
        response = @client.call(path, capture: true)
        @client.assert_page!(response, path)
        artifact(filenames.shift) { |file| file.write(response.body) }
        list = @client.json!(response, "GET #{path}").fetch("topic_list")
        topics = list.fetch("topics")
        ids = topics.map { |topic| topic.fetch("id") }
        unless ids.length == PAGE_SIZE && ids.uniq.length == PAGE_SIZE
          raise "#{page}: expected #{PAGE_SIZE} distinct topics, got #{ids.length} rows / #{ids.uniq.length} distinct"
        end
        restricted_topics = topics.select { |topic| @restricted_ids.include?(topic.fetch("category_id")) }
        [page, { topic_ids: ids, restricted_topic_ids: restricted_topics.map { |t| t.fetch("id") } }]
      end.to_h
      overlap = checks.fetch("P1").fetch(:topic_ids) & checks.fetch("P2").fetch(:topic_ids)
      raise "Pages overlap: #{overlap.inspect}" unless overlap.empty?
      if checks.values.all? { |row| row.fetch(:restricted_topic_ids).empty? }
        raise "No restricted fixture topic in either page; check member permissions, age/order and category ID"
      end
      if @initial_checks && checks != @initial_checks
        raise "Topic IDs/order changed during the run; do not compare this measurement set"
      end
      write_json(@initial_checks ? "verification-after.json" : "verification.json", checks)
      @initial_checks ||= checks
    end

    def order(index)
      index.even? ? PAGES : PAGES.to_a.reverse
    end

    def warmup
      WARMUPS.times do |index|
        order(index).each do |_, path|
          @client.assert_page!(@client.call(path), path)
        end
      end
    end

    def timed
      rounds = PAGES.keys.to_h { |page| [page, []] }
      artifact("timed-rounds.jsonl") do |file|
        ROUNDS.times do |index|
          order(index).each_with_index do |(page, path), slot|
            samples = Array.new(REQUESTS_PER_ROUND)
            before_gc = GC.stat
            REQUESTS_PER_ROUND.times do |i|
              start = QsqlTopicListBench.clock
              response = @client.call(path)
              samples[i] = QsqlTopicListBench.clock - start
              @client.assert_page!(response, path)
            end
            after_gc = GC.stat
            delta = before_gc.to_h { |key, value| [key, after_gc.fetch(key) - value] }
            row = { round: index + 1, position: slot + 1, page: page, request_ns: samples, gc_stat_delta: delta }
            rounds.fetch(page) << row
            file.puts(JSON.generate(row))
          end
        end
      end
      summary = rounds.transform_values do |rows|
        samples = rows.flat_map { |row| row.fetch(:request_ns) }
        round_medians = rows.map { |row| median(row.fetch(:request_ns)) }
        gc = ->(key) { rows.sum { |row| row.fetch(:gc_stat_delta).fetch(key) } }
        {
          requests: samples.length,
          median_ms: median(samples) / 1e6,
          p90_ms: p90(samples) / 1e6,
          round_medians_ms: round_medians.map { |ns| ns / 1e6 },
          round_median_min_ms: round_medians.min / 1e6,
          round_median_max_ms: round_medians.max / 1e6,
          round_median_spread_ms: (round_medians.max - round_medians.min) / 1e6,
          allocated_objects_per_request: gc.call(:total_allocated_objects).fdiv(samples.length),
          gc_per_1000_requests: 1000.0 * gc.call(:count) / samples.length,
          major_gc_per_1000_requests: 1000.0 * gc.call(:major_gc_count) / samples.length,
          minor_gc_per_1000_requests: 1000.0 * gc.call(:minor_gc_count) / samples.length,
        }
      end
      write_json("timed-summary.json", summary)
    end

    def sql_time_split
      wrappers = PhysicalPG.install
      rows = PAGES.keys.to_h { |page| [page, []] }
      artifact("sql-split-requests.jsonl") do |file|
        INVENTORY_REPEATS.times do |index|
          order(index).each do |page, path|
            trace = { lean: true, spans: [] }
            began = QsqlTopicListBench.clock
            begin
              QsqlTopicListBench.sql_trace = trace
              response = @client.call(path)
            ensure
              elapsed = QsqlTopicListBench.clock - began
              QsqlTopicListBench.sql_trace = nil
            end
            @client.assert_page!(response, path)
            pg_wall = pg_wall_ns(trace[:spans])
            executions = trace[:spans].count { |span| %i[execute execute_prepared send_execute send_execute_prepared].include?(span[:kind]) }
            raise "Missing physical PG calls in time split" if executions.zero?

            row = { page: page, repeat: index + 1, request_ns: elapsed, pg_wall_ns: pg_wall,
                    outside_pg_ns: elapsed - pg_wall, pg_executions: executions }
            rows.fetch(page) << row
            file.puts(JSON.generate(row))
          end
        end
      end
      summary = rows.transform_values do |requests|
        %i[request_ns pg_wall_ns outside_pg_ns pg_executions].to_h do |key|
          values = requests.map { |row| row.fetch(key) }
          [key, { min: values.min, max: values.max, median: median(values), p90: p90(values) }]
        end
      end
      write_json("sql-split-summary.json", summary)
    ensure
      wrappers&.class_eval { remove_method(*instance_methods(false)) }
    end

    def sql_inventory
      wrappers = PhysicalPG.install
      write_json("pg-hooks.json", methods: wrappers.instance_methods(false).sort)
      subscriber = ActiveSupport::Notifications.monotonic_subscribe("sql.active_record") do |_, started, finished, _, payload|
        if trace = QsqlTopicListBench.sql_trace
          trace[:ar] << {
            name: payload[:name],
            sql: payload[:sql],
            cached: !!payload[:cached],
            async: !!payload[:async],
            started_ns: (started * 1e9).round,
            finished_ns: (finished * 1e9).round,
            duration_ns: ((finished - started) * 1e9).round,
            thread: Thread.current.object_id,
            caller: QsqlTopicListBench.frames,
          }
        end
      end
      rows = PAGES.keys.to_h { |page| [page, []] }
      artifact("sql-requests.jsonl") do |file|
        INVENTORY_REPEATS.times do |index|
          order(index).each do |page, path|
            trace = { ar: [], pg: [], pending: {} }
            began = QsqlTopicListBench.clock
            begin
              QsqlTopicListBench.sql_trace = trace
              response = @client.call(path)
            ensure
              elapsed = QsqlTopicListBench.clock - began
              QsqlTopicListBench.sql_trace = nil
            end
            @client.assert_page!(response, path)
            trace[:ar].sort_by! { |event| event[:started_ns] }
            trace[:pg].sort_by! { |event| event[:started_ns] }
            trace[:pg].each do |pg|
              active_record_index = trace[:ar].rindex do |ar|
                !ar[:cached] && pg[:thread] == ar[:thread] &&
                  pg[:started_ns].between?(ar[:started_ns], ar[:finished_ns])
              end
              pg[:ar_event_index] = active_record_index
              if pg[:sql].nil? && pg[:kind] == :execute_prepared && active_record_index
                pg[:sql] = trace[:ar].fetch(active_record_index).fetch(:sql)
                pg[:sql_source] = "associated AR event"
              end
            end
            row = { page: page, repeat: index + 1, request_started_ns: began, request_ns: elapsed, rack_thread: Thread.current.object_id, ar: trace[:ar], pg: trace[:pg] }
            rows.fetch(page) << row
            file.puts(JSON.generate(row))
          end
        end
      end
      write_json("sql-summary.json", rows.transform_values { |requests| sql_summary(requests) })
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      wrappers&.class_eval { remove_method(*instance_methods(false)) }
    end

    def pg_wall_ns(events)
      # Unlike a sum, the union does not double-count concurrent driver calls.
      intervals = events.flat_map { |event| [event, *event[:result_calls]] }.map do |call|
        [call[:started_ns], call[:started_ns] + call[:duration_ns]]
      end
      right = 0
      intervals.sort.sum do |start, finish|
        contribution = [finish - [start, right].max, 0].max
        right = [right, finish].max
        contribution
      end
    end

    def sql_summary(requests)
      metrics = requests.map do |row|
        ar = row.fetch(:ar)
        pg = row.fetch(:pg)
        ar_cached = ar.count { |event| event[:cached] }
        pg_time = pg.sum { |event| event[:duration_ns] + event[:result_wait_ns] }
        pg_wall = pg_wall_ns(pg)
        {
          instrumented_request_ms: row[:request_ns] / 1e6,
          ar_events: ar.length,
          ar_cached_events: ar_cached,
          ar_uncached_events: ar.length - ar_cached,
          ar_logical_ms: ar.sum { |event| event[:duration_ns] } / 1e6,
          pg_calls: pg.length,
          pg_execution_calls: pg.count { |event| %i[execute execute_prepared].include?(event[:kind]) },
          pg_calls_without_associated_ar_event: pg.count { |event| event[:ar_event_index].nil? },
          pg_call_ms: pg_time / 1e6,
          pg_call_wall_ms: pg_wall / 1e6,
          instrumented_request_minus_pg_wall_ms: (row[:request_ns] - pg_wall) / 1e6,
        }
      end
      return {} if metrics.empty?

      ar = requests.flat_map { |row| row.fetch(:ar) }
      pg = requests.flat_map { |row| row.fetch(:pg) }
      raise "SQL trace missing AR or PG events" if ar.empty? || pg.empty?

      {
        requests: metrics.length,
        accounting: "AR events are logical, including query-cache hits; do not add them to PG calls. PG wall time is the union of observed driver-call spans, including waits for nonblocking results, not server execution time. The residual includes inventory overhead. Prepared SQL from before tracing may be identifiable only by statement name.",
        per_request: metrics.first.keys.to_h do |key|
          values = metrics.map { |metric| metric.fetch(key) }
          [key, { min: values.min, max: values.max, median: median(values), p90: p90(values) }]
        end,
        ar_by_statement: ar.group_by { |event| event.values_at(:name, :cached, :sql) }.map do |(name, cached, sql), events|
          { name: name, cached: cached, sql: sql, count: events.length, total_ms: events.sum { |event| event[:duration_ns] } / 1e6 }
        end,
        pg_by_statement: pg.group_by { |event| event.values_at(:kind, :sql, :statement_name) }.map do |(kind, sql, name), events|
          { kind: kind, sql: sql, statement_name: name, count: events.length, total_ms: events.sum { |event| event[:duration_ns] + event[:result_wait_ns] } / 1e6 }
        end,
      }
    end

    def cache_inventory
      redis_hook = defined?(RedisClient) && RedisClient.respond_to?(:register)
      RedisClient.register(RedisTrace) if redis_hook
      subscriber = ActiveSupport::Notifications.monotonic_subscribe(CACHE_EVENTS) do |name, started, finished, _, payload|
        if events = Thread.current[TRACE_KEY]
          events << {
            backend: "active_support",
            event: name,
            store: payload[:store],
            hit: payload[:hit],
            duration_ns: ((finished - started) * 1e9).round,
            caller: QsqlTopicListBench.frames,
          }
        end
      end
      counts = PAGES.keys.to_h { |page| [page, Hash.new(0)] }
      artifact("cache-requests.jsonl") do |file|
        INVENTORY_REPEATS.times do |index|
          order(index).each do |page, path|
            events = []
            began = QsqlTopicListBench.clock
            begin
              Thread.current[TRACE_KEY] = events
              response = @client.call(path)
            ensure
              elapsed = QsqlTopicListBench.clock - began
              Thread.current[TRACE_KEY] = nil
            end
            @client.assert_page!(response, path)
            events.each do |event|
              (event[:commands] || [event[:event]]).each { |name| counts.fetch(page)[name] += 1 }
            end
            file.puts(JSON.generate(page: page, repeat: index + 1, request_ns: elapsed, events: events))
          end
        end
      end
      write_json(
        "cache-summary.json",
        redis_middleware_registered: !!redis_hook,
        coverage: "Request-fiber Redis commands and Rails cache notifications; excludes uninstrumented process-local lookups. No keys, command arguments, or cache values recorded.",
        counts: counts,
      )
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      RedisTrace.module_eval { remove_method(:call, :call_pipelined) } if redis_hook
    end

    def median(samples)
      ordered = samples.sort
      (ordered[(ordered.size - 1) / 2] + ordered[ordered.size / 2]) / 2.0
    end

    def p90(samples)
      samples.sort[(samples.size * 0.9).ceil - 1]
    end

    def artifact(name, &block)
      File.open(File.join(@output, name), "wb", 0o600, &block)
    end

    def write_json(name, data)
      artifact(name) { |file| file.puts(JSON.pretty_generate(data)) }
    end
  end
end

unless defined?(Phase2)
  mode = ARGV.shift || "smoke"
  unless QsqlTopicListBench::MODES.include?(mode) && ARGV.empty?
    abort "Usage: bin/rails runner plugins/discourse-qsql-bench/bench.rb [smoke|timed|inventory|all]"
  end
  QsqlTopicListBench::Run.new(mode).run
end
