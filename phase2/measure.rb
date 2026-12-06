# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "time"
require "tmpdir"

if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
  require_relative "adapter"
  require_relative "../bench"
end

module QsqlTopicListMeasure
  USERS = %w[qsql_viewer qsql_steward qsql_newcomer].freeze
  VARIANTS = { "ar" => nil, "prepared" => "prepared", "unprepared" => "unprepared" }.freeze
  MODES = %w[smoke parity inventory timed all].freeze
  WARMUPS = 200
  ROUNDS = 15
  REQUESTS = 100
  INVENTORY_REPEATS = 20
  EXECUTIONS = %i[execute execute_prepared send_execute send_execute_prepared].freeze
  EXECUTION_KINDS = %i[execute execute_prepared].freeze
  SQL_CALLS = (EXECUTION_KINDS + [:prepare]).freeze
  LABEL = %r{\A/\* ((?:[A-Z]\w*::)+[A-Z]\w*(?:\[[^\]\n]+\])?) \*/}
  REDIS_TRACE = :qsql_topic_list_phase2_redis_trace
  REDIS_WRAPPERS = %w[lib/discourse_redis.rb lib/cache.rb].freeze
  HERE = File.expand_path(__FILE__)

  # Include gem/adapter frames (not in the Phase 1 application-only caller list).
  class PGEvents < Array
    def <<(event)
      event[:stack] = caller_locations(1, 40).map(&:to_s)
      super
    end
  end

  class PGSpans < Array
    def <<(span)
      span[:thread] = Thread.current.object_id
      super
    end
  end

  def self.main(argv)
    mode = argv.shift || "smoke"
    abort "Usage: bin/rails runner --skip-executor plugins/discourse-qsql-bench/phase2/measure.rb [#{MODES.join('|')}]" unless
      MODES.include?(mode) && argv.empty?
    Run.new(mode).run
  end

  private_class_method def self.bench
    QsqlTopicListBench
  end

  def self.redis_record(commands, pipelined)
    events = Thread.current[REDIS_TRACE]
    return yield unless events

    began = bench.clock
    yield
  ensure
    if events
      elapsed = bench.clock - began
      stack = caller_locations(1)
      callers = stack.filter_map do |frame|
        path = frame.absolute_path || frame.path
        next if path == HERE || path == bench::BENCH_FILE || !path.start_with?(bench::ROOT)

        file = path.delete_prefix(bench::ROOT)
        next unless file.start_with?("app/", "lib/", "config/", "plugins/")

        { file: file, line: frame.lineno, method: frame.label }
      end
      events << {
        commands: commands.map { |command| command.first.to_s.upcase },
        pipelined: pipelined, duration_ns: elapsed,
        source: callers.find { |frame| !REDIS_WRAPPERS.include?(frame[:file]) },
        caller: callers.first(16),
      }
    end
  end

  class Run
    def initialize(mode)
      raise "Use RAILS_ENV=production" unless Rails.env.production?

      @mode = mode
      @bench = QsqlTopicListBench
      @pages = @bench::PAGES
      @base_url = ENV.fetch("QSQL_BASE_URL") { Discourse.base_url }
      root = ENV.fetch("QSQL_OUTPUT", File.join(__dir__, "results"))
      FileUtils.mkdir_p(root, mode: 0o700)
      @output = Dir.mktmpdir("#{mode}-", root)
    end

    def run
      puts "[qsql-phase2] artifacts: #{@output}"
      stage("boot") { Phase2.boot! }
      users = @mode == "smoke" ? USERS.first(1) : USERS
      stage("login") { login(users) }
      with_prepared_catalog do
        stage("parity") { parity("parity", users) }
        return if %w[smoke parity].include?(@mode)

        stage("warmup") { warmup }
      end
      if %w[inventory all].include?(@mode)
        stage("inventory") { inventory }
        stage("time-split") { time_split }
      end
      if %w[timed all].include?(@mode)
        stage("parity-pre-timed") { parity("parity-pre-timed", users) }
        stage("timed") { timed }
      end
      stage("parity-after") { parity("parity-after", users) }
    end

    private

    def login(users)
      category_scope = Category.where(read_restricted: true)
      if ENV["QSQL_RESTRICTED_CATEGORY_ID"]
        category_scope = category_scope.where(id: Integer(ENV.fetch("QSQL_RESTRICTED_CATEGORY_ID")))
      end
      @restricted_ids = category_scope.pluck(:id)
      raise "No restricted fixture category found" if @restricted_ids.empty?

      fixtures = users.to_h do |username|
        user = User.find_by!(username: username)
        role_ok = username == USERS[1] ? user.admin? : !user.staff?
        role_ok &&= user.trust_level.zero? if username == USERS[2]
        raise "Unexpected role or inactive fixture: #{username}" unless role_ok && user.active? && user.email_confirmed?

        [username, { id: user.id, admin: user.admin?, staff: user.staff?, trust_level: user.trust_level }]
      end
      @clients = users.to_h do |username|
        client = @bench::RackClient.new(@base_url, username: username)
        client.login!
        [username, client]
      end
      pool = ActiveRecord::Base.connection_pool
      write_json(
        "run.json",
        mode: @mode, pid: Process.pid, rails: Rails.version, rails_env: Rails.env.to_s,
        ruby: RUBY_DESCRIPTION, yjit_enabled: defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled? : false,
        eager_load: Rails.application.config.eager_load,
        middleware: Rails.application.middleware.map { |entry| entry.klass.to_s },
        ar_database: pool.db_config.configuration_hash.slice(:adapter, :database, :host, :port, :pool, :prepared_statements),
        ar_prepared_statements_effective: pool.with_connection(&:prepared_statements),
        gems: %w[activerecord pg qsql mini_sql rack redis redis-client].to_h { |name| [name, Gem.loaded_specs[name]&.version&.to_s] },
        plugins_enabled: Discourse.plugins.select(&:enabled?).map(&:name).sort,
        users: fixtures, restricted_category_ids: @restricted_ids, base_url: @base_url,
        paths: @pages, variant_headers: VARIANTS, timed_user: USERS.first, page_size: @bench::PAGE_SIZE,
        warmups_per_variant_per_page: WARMUPS, rounds: ROUNDS, requests_per_variant_per_page_per_round: REQUESTS,
        timed_order: ROUNDS.times.map { |index| order(index).map { |page, variant, _| [page, variant] } },
        inventory_repeats_viewer: INVENTORY_REPEATS, inventory_repeats_other_users: 1,
      )
    end

    def request(username, path, variant, capture: false)
      @clients.fetch(username).call(path, variant: VARIANTS.fetch(variant), capture: capture)
    end

    def assert_page!(username, path, response)
      @clients.fetch(username).assert_page!(response, path)
    end

    def parity(stage_name, users)
      prefix = File.join(@output, stage_name)
      Dir.mkdir(prefix, 0o700)
      errors = []
      @fixture_topics ||= {}
      checks = users.to_h do |username|
        pages = @pages.to_h do |page, path|
          responses = VARIANTS.keys.to_h do |variant|
            name = "#{username}-#{page}-#{variant}.json"
            response = request(username, path, variant, capture: true)
            bytes = response.body
            artifact(File.join(stage_name, name)) { |file| file.write(bytes) }
            verification = {
              raw_body: name, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes),
              status: response.status, username: response.username, content_type: response.header("Content-Type"),
            }
            begin
              assert_page!(username, path, response)
              topics = @clients.fetch(username).json!(response, "GET #{path}").fetch("topic_list").fetch("topics")
              ids = topics.map { |topic| topic.fetch("id") }
              verification[:topic_ids] = ids
              verification[:restricted_topic_ids] = topics.filter_map do |topic|
                topic.fetch("id") if @restricted_ids.include?(topic.fetch("category_id"))
              end
              unless ids.length == @bench::PAGE_SIZE && ids.uniq.length == @bench::PAGE_SIZE
                raise "expected #{@bench::PAGE_SIZE} distinct topics, got #{ids.length}/#{ids.uniq.length}"
              end
            rescue StandardError => error
              errors << "#{username} #{page} #{variant}: #{error.message}"
            end
            [variant, [verification, bytes]]
          end
          pairs = VARIANTS.keys.combination(2).map do |left, right|
            before, before_bytes = responses.fetch(left)
            after, after_bytes = responses.fetch(right)
            equal = before_bytes == after_bytes
            diff = "#{username}-#{page}-#{left}-vs-#{right}.diff"
            exitstatus = unified_diff(stage_name, before.fetch(:raw_body), after.fetch(:raw_body), diff)
            unless exitstatus == (equal ? 0 : 1)
              errors << "#{username} #{page} #{diff}: diff exit status #{exitstatus.inspect} disagrees with byte comparison"
            end
            errors << "#{username} #{page} #{left}/#{right}: bytes differ (#{diff})" unless equal
            { left: left, right: right, byte_equal: equal, unified_diff: diff, diff_exit_status: exitstatus }
          end
          baseline_ids = responses.fetch("ar").first[:topic_ids]
          if baseline_ids
            initial_ids = (@fixture_topics[[username, page]] ||= baseline_ids)
            errors << "#{username} #{page}: fixture topic IDs/order changed since initial parity" unless initial_ids == baseline_ids
          end
          [page, { path: path, variants: responses.transform_values(&:first), comparisons: pairs }]
        end
        VARIANTS.each_key do |variant|
          selected = pages.values.map { |datum| datum[:variants][variant] }
          ids = selected.filter_map { |datum| datum[:topic_ids] }
          restricted_ids = selected.flat_map { |datum| datum.fetch(:restricted_topic_ids, []) }
          errors << "#{username} #{variant}: pages overlap" if ids.length == 2 && (ids[0] & ids[1]).any?
          next if ids.length != @pages.length

          if (username == USERS.last) != restricted_ids.empty?
            errors << "#{username} #{variant}: unexpected restricted-topic visibility"
          end
        end
        [username, pages]
      end
      write_json(File.join(stage_name, "checks.json"), passed: errors.empty?, users: checks, errors: errors)
      raise "#{stage_name} failed (#{errors.length} errors); see #{prefix}/checks.json" unless errors.empty?
    end

    def unified_diff(stage_name, left, right, diff)
      artifact(File.join(stage_name, diff)) do |file|
        files = [left, right].map { |name| File.join(@output, stage_name, name) }
        pid = Process.spawn("diff", "-a", "-u", "--label", left, "--label", right, "--", *files, out: file)
        Process.wait2(pid).last.exitstatus
      end
    end

    # Two complete sets of forward/reverse pairs, then one balanced Latin cycle.
    # At 15 rounds each variant occupies each slot exactly five times on each page.
    def order(index)
      a, b, c = VARIANTS.keys
      permutation = if index < 12
        [[a, b, c], [c, b, a], [b, c, a], [a, c, b], [c, a, b], [b, a, c]][index % 6]
      else
        [[a, b, c], [b, c, a], [c, a, b]][(index - 12) % 3]
      end
      pages = index.even? ? @pages.to_a : @pages.to_a.reverse
      pages.flat_map do |page, path|
        variants = page == @pages.keys.first ? permutation : permutation.reverse
        variants.map { |variant| [page, variant, path] }
      end
    end

    def warmup
      WARMUPS.times do |index|
        order(index).each do |_, variant, path|
          assert_page!(USERS.first, path, request(USERS.first, path, variant))
        end
      end
    end

    def with_prepared_catalog
      # Keep named SQL through parity and warmup, without a full trace.
      # Phase2.prepared_sql is a fallback for preparation before this observer.
      pg = @bench::PhysicalPG
      kinds = %i[prepare send_prepare close_prepared send_close_prepared]
      wrappers = Module.new do
        pg::METHODS.slice(*kinds).each do |kind, methods|
          methods.each do |method|
            next unless PG::Connection.method_defined?(method)

            define_method(method) do |*args, **kwargs, &block|
              result = super(*args, **kwargs, &block)
              name, sql = args
              if %i[prepare send_prepare].include?(kind)
                (@qsql_bench_prepared ||= {})[name] = sql
              elsif method.to_s.end_with?("_prepared")
                @qsql_bench_prepared&.delete(name)
              end
              result
            end
          end
        end
      end
      PG::Connection.prepend(wrappers)
      yield
    ensure
      detach(wrappers)
    end

    def timed
      rows = []
      artifact("timed-rounds.jsonl") do |file|
        artifact("timed-round-environment.jsonl") do |env_file|
          ROUNDS.times do |index|
            before = snapshot
            order(index).each_with_index do |(page, variant, path), slot|
              samples = Array.new(REQUESTS)
              gc_before = GC.stat
              REQUESTS.times do |i|
                start = @bench.clock
                response = request(USERS.first, path, variant)
                samples[i] = @bench.clock - start
                assert_page!(USERS.first, path, response)
              end
              gc_after = GC.stat
              delta = gc_before.to_h { |key, value| [key, gc_after.fetch(key) - value] }
              row = { round: index + 1, position: slot + 1, position_on_page: slot % VARIANTS.size + 1,
                      page: page, variant: variant, request_ns: samples, gc_before: gc_before, gc_after: gc_after,
                      gc_stat_delta: delta }
              jsonl(file, row)
              rows << row
            end
            jsonl(env_file, round: index + 1, before: before, after: snapshot)
          end
        end
      end
      by_page_variant = by_page_variant(rows) do |rounds|
        samples = rounds.flat_map { |row| row.fetch(:request_ns) }
        round_medians = rounds.map { |row| median(row.fetch(:request_ns)) / 1e6 }
        gc = ->(key) { rounds.sum { |row| row.fetch(:gc_stat_delta).fetch(key) } }
        {
          requests: samples.length, median_ms: median(samples) / 1e6, p90_ms: p90(samples) / 1e6,
          round_medians_ms: round_medians, round_median_min_ms: round_medians.min,
          round_median_max_ms: round_medians.max, round_median_spread_ms: round_medians.max - round_medians.min,
          allocated_objects_per_request: gc.call(:total_allocated_objects).fdiv(samples.length),
          gc_per_1000_requests: 1000.0 * gc.call(:count) / samples.length,
          major_gc_per_1000_requests: 1000.0 * gc.call(:major_gc_count) / samples.length,
          minor_gc_per_1000_requests: 1000.0 * gc.call(:minor_gc_count) / samples.length,
        }
      end
      write_json("timed-summary.json", accounting: "Latency includes Rack and response consumption, not harness assertions. GC/allocations are process counter deltas around full blocks, including harness assertions.", by_page: by_page_variant)
    end

    def inventory
      wrappers = @bench::PhysicalPG.install
      write_json("pg-hooks.json", methods: wrappers.instance_methods(false).sort)
      subscriptions = []
      subscriptions << subscribe_sql("sql.active_record", :ar)
      subscriptions << subscribe_sql("sql.mini_sql", :mini_sql)
      raise "RedisClient middleware registration is unavailable" unless defined?(RedisClient) && RedisClient.respond_to?(:register)

      redis_hook = Module.new do
        def call(command, config)
          QsqlTopicListMeasure.redis_record([command], false) { super }
        end

        def call_pipelined(commands, config)
          QsqlTopicListMeasure.redis_record(commands, true) { super }
        end
      end
      RedisClient.register(redis_hook)
      sql_rows = []
      redis_rows = []
      violations = []
      statements = Hash.new { |hash, key| hash[key] = { count: 0, total_ns: 0 } }
      artifact("sql-requests.jsonl") do |sql_file|
        artifact("redis-requests.jsonl") do |redis_file|
          USERS.each do |username|
            repeats = username == USERS.first ? INVENTORY_REPEATS : 1
            repeats.times do |index|
              order(index).each do |page, variant, path|
                keys = { username: username, page: page, variant: variant, repeat: index + 1 }
                sql, redis = observe_request(username, path, variant)
                pg, background_pg = sql.fetch(:pg).partition { |event| !event[:background_semicolon] }
                ar, background_ar = sql.fetch(:ar).partition { |event| !event[:background_semicolon] }
                mini = sql.fetch(:mini_sql)
                reasons = sql_violations(variant, pg, ar, mini)
                violations << keys.merge(reasons: reasons) unless reasons.empty?
                jsonl(sql_file, keys.merge(sql).merge(violations: reasons))
                jsonl(redis_file, keys.merge(events: redis))
                sql_rows << keys.merge(
                  request_ns: sql[:request_ns], pg_calls: pg.size, pg_executions: pg.count { |event| EXECUTION_KINDS.include?(event[:kind]) },
                  prepared_executions: pg.count { |event| event[:kind] == :execute_prepared },
                  pg_wall_ns: span_ns(merge_spans(driver_intervals(pg))),
                  ar_events: ar.size, ar_cached_events: ar.count { |event| event[:cached] }, mini_sql_events: mini.size,
                  background_semicolon_pg_calls: background_pg.size, background_semicolon_ar_events: background_ar.size,
                  background_semicolon_pg_wall_ns: span_ns(merge_spans(driver_intervals(background_pg))),
                )
                pg.each do |event|
                  total = statements[[username, page, variant, event[:kind], event[:label], event[:source]]]
                  total[:count] += 1
                  total[:total_ns] += event[:duration_ns] + event[:result_wait_ns]
                end
                redis_rows << keys.merge(commands: redis_counts(redis), redis_ns: redis.sum { |event| event[:duration_ns] })
              end
            end
          end
        end
      end
      write_json(
        "sql-summary.json",
        passed: violations.empty?, violations: violations,
        accounting: "AR/MiniSql events are logical and are not added to PG calls. Off-request-thread bare semicolons are reported separately; all other observed SQL in the Rack window is checked. PG wall is the union of observed driver call/result spans, not server execution time.",
        by_user: by_user(sql_rows) { |rows| numeric_summary(rows, :repeat) },
        pg_by_label: statements.map do |(username, page, variant, kind, label, source), totals|
          { username: username, page: page, variant: variant, kind: kind, label: label, source: source, **totals }
        end,
      )
      redis_equal = redis_summary(redis_rows)
      raise "SQL/Redis inventory mismatch; see #{@output}/{sql,redis}-summary.json" if !violations.empty? || !redis_equal
    ensure
      subscriptions&.each { |subscriber| ActiveSupport::Notifications.unsubscribe(subscriber) }
      detach(redis_hook)
      detach(wrappers)
    end

    def subscribe_sql(name, target)
      bench = @bench
      ActiveSupport::Notifications.monotonic_subscribe(name) do |_, started, finished, _, payload|
        if trace = bench.sql_trace
          trace.fetch(target) << {
            name: payload[:name], sql: payload[:sql], cached: !!payload[:cached], async: !!payload[:async],
            started_ns: (started * 1e9).round, finished_ns: (finished * 1e9).round,
            duration_ns: ((finished - started) * 1e9).round, thread: Thread.current.object_id,
            caller: bench.frames, stack: caller_locations(1, 40).map(&:to_s),
          }
        end
      end
    end

    def observe_request(username, path, variant)
      sql = { ar: [], mini_sql: [], pg: PGEvents.new, pending: {} }
      redis = []
      rack_thread = Thread.current.object_id
      begin
        Thread.current[REDIS_TRACE] = redis
        @bench.sql_trace = sql
        began = @bench.clock
        response = request(username, path, variant)
        elapsed = @bench.clock - began
      ensure
        @bench.sql_trace = nil
        Thread.current[REDIS_TRACE] = nil
      end
      assert_page!(username, path, response)
      sql.delete(:pending)
      sql.merge!(rack_thread: rack_thread, request_started_ns: began, request_ns: elapsed)
      annotate_sql(sql)
      [sql, redis]
    end

    def annotate_sql(sql)
      rack_thread = sql.fetch(:rack_thread)
      ar, mini, pg = sql.values_at(:ar, :mini_sql, :pg)
      [ar, mini, pg].each do |events|
        events.sort_by! { |event| event[:started_ns] }
        events.each { |event| event[:background_semicolon] = event[:thread] != rack_thread && event[:sql]&.strip == ";" }
      end
      pg.each do |event|
        sql_source = event[:sql] && "driver"
        ar_index = ar.rindex do |logical|
          !logical[:cached] && event[:thread] == logical[:thread] &&
            event[:started_ns].between?(logical[:started_ns], logical[:finished_ns])
        end
        event[:ar_event_index] = ar_index
        stack = event.fetch(:stack)
        from_qsql = stack.any? { |frame| frame.match?(%r{(?:\A|/)qsql/db\.rb:\d+}) }
        from_mini_sql = stack.any? { |frame| frame.match?(%r{(?:\A|/)mini_sql(?:/|\.rb:)}) }
        if !event[:sql] && event[:kind] == :execute_prepared
          if from_qsql && Phase2.respond_to?(:prepared_sql)
            event[:sql] = Phase2.prepared_sql(event[:statement_name])
            sql_source = "Phase2.prepared_sql registry" if event[:sql]
          end
          if !event[:sql] && ar_index
            event[:sql] = ar.fetch(ar_index).fetch(:sql)
            sql_source = "associated AR event"
          end
        elsif event[:kind] == :execute_prepared && event[:sql]
          sql_source = "connection prepared map"
        end
        event[:label] = event[:sql]&.match(LABEL)&.[](1)
        event[:sql_source] = sql_source
        event[:source] = if from_mini_sql
          "mini_sql"
        elsif !ar_index.nil?
          "ar"
        elsif from_qsql
          "qsql"
        else
          "other"
        end
      end
    end

    def sql_violations(variant, pg, ar, mini)
      executes = pg.select { |event| EXECUTION_KINDS.include?(event[:kind]) }
      errors = []
      errors << "no physical PG executions" if executes.empty?
      if variant == "ar"
        errors << "no ActiveRecord SQL events on baseline" if ar.empty?
        errors << "qsql caller on baseline" if pg.any? { |event| event[:source] == "qsql" }
        return errors
      end
      errors << "#{ar.size} ActiveRecord SQL events" unless ar.empty?
      errors << "#{mini.size} MiniSql SQL events" unless mini.empty?
      pg.each_with_index do |event, index|
        errors << "pg[#{index}] #{event[:kind]} called by #{event[:source]}, not qsql" unless event[:source] == "qsql"
        if SQL_CALLS.include?(event[:kind]) && !event[:label]
          errors << "pg[#{index}] #{event[:kind]} missing an actual SQL label (#{event[:statement_name].inspect})"
        end
      end
      if variant == "prepared"
        named_execution = executes.any? { |event| event[:kind] == :execute_prepared && !event[:statement_name].to_s.empty? }
        errors << "no named prepared execution" unless named_execution
      elsif pg.any? { |event| %i[prepare execute_prepared].include?(event[:kind]) }
        errors << "prepare/execute_prepared calls on the prepare:false path"
      end
      errors
    end

    def redis_counts(events)
      counts = Hash.new(0)
      events.each { |event| event[:commands].each { |command| counts[[command, event[:source]]] += 1 } }
      counts
    end

    def redis_summary(rows)
      comparisons = rows.group_by { |row| row.values_at(:username, :page, :repeat) }.flat_map do |(username, page, repeat), variants|
        variants = variants.to_h { |row| [row.fetch(:variant), row] }
        baseline = variants.fetch("ar").fetch(:commands)
        (VARIANTS.keys - ["ar"]).map do |variant|
          current = variants.fetch(variant).fetch(:commands)
          differences = (baseline.keys | current.keys).filter_map do |command, source|
            key = [command, source]
            ar_count = baseline[key]
            qsql_count = current[key]
            { command: command, source: source, ar_count: ar_count, qsql_count: qsql_count } if ar_count != qsql_count
          end
          { username: username, page: page, repeat: repeat, variant: variant, differences: differences,
            equal: differences.empty? && baseline.any? && current.any? && baseline.keys.none? { |_, source| source.nil? } }
        end
      end
      passed = comparisons.all? { |row| row[:equal] }
      write_json(
        "redis-summary.json",
        passed: passed,
        accounting: "Request-fiber command multisets keyed by command and the first application call site above DiscourseRedis/Cache. Entire application caller prefix and pipeline grouping are preserved in raw events, but ordering/pipeline grouping are not part of equality. No Redis keys/values recorded. An empty or unclassified baseline fails comparison.",
        by_user: by_user(rows) do |requests|
          totals = Hash.new(0)
          requests.each { |row| row.fetch(:commands).each { |key, count| totals[key] += count } }
          { requests: requests.size, redis_ns: distribution(requests.map { |row| row.fetch(:redis_ns) }),
            commands_per_request: distribution(requests.map { |row| row.fetch(:commands).values.sum }),
            by_command: totals.each_with_object(Hash.new(0)) { |((command, _), count), aggregate| aggregate[command] += count },
            commands: totals.map { |(command, source), count| { command: command, source: source, count: count } } }
        end,
        comparisons: comparisons,
      )
      passed
    end

    def time_split
      wrappers = @bench::PhysicalPG.install
      rows = []
      artifact("time-split-requests.jsonl") do |file|
        INVENTORY_REPEATS.times do |index|
          order(index).each do |page, variant, path|
            row = time_split_request(page, variant, path, index + 1)
            rows << row
            jsonl(file, row)
          end
        end
      end
      write_json(
        "time-split-summary.json",
        accounting: "Separate instrumented requests. PG is Rack-thread driver wall time (span union), not PostgreSQL server time. Application data and serialization are nested-exclusive. If exclusive intervals were supplied, data/serialization excluding PG plus rest plus PG equals request_ns. Otherwise the application counters can overlap PG and are only reported including PG, with outside-PG/residual views kept separate.",
        by_page: by_page_variant(rows) do |samples|
          numeric_summary(samples, :repeat).merge(
            requests: samples.size,
            phase_hooks_observed: samples.any? { |row| row[:data_including_pg_ns].positive? || row[:serialization_including_pg_ns].positive? },
          )
        end,
      )
    ensure
      detach(wrappers)
    end

    def time_split_request(page, variant, path, repeat)
      trace = { lean: true, spans: PGSpans.new }
      rack_thread = Thread.current.object_id
      began = @bench.clock
      begin
        @bench.sql_trace = trace
        response, phases = Phase2.with_measurements { request(USERS.first, path, variant) }
        ended = @bench.clock
      ensure
        @bench.sql_trace = nil
      end
      assert_page!(USERS.first, path, response)
      own, other = trace.fetch(:spans).partition { |span| span[:thread] == rack_thread }
      pg = merge_spans(driver_intervals(own))
      pg_ns = span_ns(pg)
      execution_count = own.count { |span| EXECUTIONS.include?(span[:kind]) }
      raise "Missing physical PG executions in timing split for #{page}/#{variant}" if execution_count.zero?

      data = phases.fetch(:data_ns)
      serialization = phases.fetch(:serialization_ns) { phases.fetch(:serialize_ns) }
      elapsed = ended - began
      row = {
        page: page, variant: variant, repeat: repeat, request_started_ns: began, request_ns: elapsed,
        pg_wall_ns: pg_ns, outside_pg_ns: elapsed - pg_ns, pg_executions: execution_count,
        off_thread_pg_wall_ns: span_ns(merge_spans(driver_intervals(other))),
        data_including_pg_ns: data, serialization_including_pg_ns: serialization,
        outside_data_and_serialization_ns: elapsed - data - serialization,
        hook_request_ns: phases[:request_ns], hook_rest_ns: phases[:rest_ns],
        pg_call_spans: trace.fetch(:spans),
      }
      data_spans = phases[:data_spans]
      serialization_spans = phases[:serialization_spans] || phases[:serialize_spans]
      if data_spans && serialization_spans
        data_intervals = merge_spans(data_spans)
        serialization_intervals = merge_spans(serialization_spans)
        raise "Application timing intervals overlap or escape Rack window" if
          overlap_ns(data_intervals, serialization_intervals).positive? ||
            (data_intervals + serialization_intervals).any? { |start, finish| start < began || finish > ended }

        raise "Application timing intervals do not match phase counters" unless
          span_ns(data_intervals) == data && span_ns(serialization_intervals) == serialization

        data_exclusive = data - overlap_ns(data_intervals, pg)
        serialization_exclusive = serialization - overlap_ns(serialization_intervals, pg)
        row.merge!(
          data_excluding_pg_ns: data_exclusive, serialization_excluding_pg_ns: serialization_exclusive,
          rest_excluding_pg_ns: elapsed - pg_ns - data_exclusive - serialization_exclusive,
          data_spans: data_spans, serialization_spans: serialization_spans,
        )
      end
      row
    end

    def driver_intervals(events)
      events.flat_map do |event|
        [event, *event.fetch(:result_calls)].map do |call|
          start = call.fetch(:started_ns)
          [start, start + call.fetch(:duration_ns)]
        end
      end
    end

    def merge_spans(spans)
      spans.sort.each_with_object([]) do |(start, finish), merged|
        raise "Invalid monotonic interval" if finish < start

        if merged.empty? || merged.last.last < start
          merged << [start, finish]
        else
          merged.last[1] = [merged.last.last, finish].max
        end
      end
    end

    def span_ns(spans)
      spans.sum { |start, finish| finish - start }
    end

    def overlap_ns(left, right)
      i = j = duration = 0
      while i < left.size && j < right.size
        a_start, a_end = left[i]
        b_start, b_end = right[j]
        duration += [[a_end, b_end].min - [a_start, b_start].max, 0].max
        if a_end < b_end
          i += 1
        else
          j += 1
        end
      end
      duration
    end

    def by_user(rows, &block)
      rows.group_by { |row| row.fetch(:username) }.transform_values { |requests| by_page_variant(requests, &block) }
    end

    def by_page_variant(rows)
      rows.group_by { |row| row.fetch(:page) }.transform_values do |by_page|
        by_page.group_by { |row| row.fetch(:variant) }.transform_values { |by_variant| yield by_variant }
      end
    end

    def median(samples)
      ordered = samples.sort
      (ordered[(ordered.size - 1) / 2] + ordered[ordered.size / 2]) / 2.0
    end

    def p90(samples)
      samples.sort[(samples.size * 0.9).ceil - 1]
    end

    def distribution(samples)
      { min: samples.min, max: samples.max, median: median(samples), p90: p90(samples) }
    end

    def numeric_summary(rows, *ignore)
      fields = rows.flat_map(&:keys).uniq - ignore
      fields.to_h do |key|
        samples = rows.filter_map { |row| row[key] if row[key].is_a?(Numeric) }
        [key, samples.empty? ? nil : distribution(samples)]
      end.compact
    end

    def stage(name)
      before = snapshot
      completed = false
      puts "[qsql-phase2] #{name}"
      yield
      completed = true
    ensure
      write_json("#{name}-environment.json", before: before, after: snapshot, completed: completed)
    end

    def snapshot
      cgroup = read_optional("/proc/self/cgroup")&.lines&.filter_map { |line| line[/\A0::(.*)/, 1] }&.first
      cpu_dir = [File.join("/sys/fs/cgroup", cgroup.to_s), "/sys/fs/cgroup"].find do |path|
        File.readable?(File.join(path, "cpu.max"))
      end
      {
        at_utc: Time.now.utc.iso8601(6), loadavg: read_optional("/proc/loadavg"),
        cgroup_v2: cgroup, cpu_cgroup_dir: cpu_dir, cpu_max: cpu_dir && read_optional(File.join(cpu_dir, "cpu.max")),
        cpu_stat: cpu_dir && read_optional(File.join(cpu_dir, "cpu.stat")),
      }
    end

    def read_optional(path)
      File.read(path).strip
    rescue SystemCallError
      nil
    end

    def detach(wrapper)
      return unless wrapper

      wrapper.module_eval { remove_method(*instance_methods(false)) }
    end

    def artifact(name, &block)
      File.open(File.join(@output, name), File::WRONLY | File::CREAT | File::EXCL, 0o600, &block)
    end

    def jsonl(file, data)
      file.puts(JSON.generate(data))
    end

    def write_json(name, data)
      artifact(name) { |file| file.puts(JSON.pretty_generate(data)) }
    end
  end
end

QsqlTopicListMeasure.main(ARGV) if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
