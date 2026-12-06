# frozen_string_literal: true

# The benchmark launcher loads the pinned Phase 3 qsql before Rails loads the plugins. Alias
# the frozen adapter's absolute require_relative without loading a second copy.
abort "Load the Phase 3 qsql before booting Rails" unless defined?(Qsql::DB)
frozen_qsql = File.expand_path("../vendor/qsql/lib/qsql.rb", __dir__)
$LOADED_FEATURES << frozen_qsql unless $LOADED_FEATURES.include?(frozen_qsql)

require_relative "../phase2/adapter"
require_relative "../bench"
require_relative "../phase2/measure"
require_relative "switch"
require_relative "explain"
require_relative "inventory"
require_relative "experiments"
require_relative "regressions"
require_relative "prepared_workload"

module QsqlTopicListPhase3
  USERS = QsqlTopicListMeasure::USERS
  ARMS = {
    "ar" => nil,
    "phase2-prepared" => "prepared",
    "native-prepared" => "native-prepared",
    "native-unprepared" => "native-unprepared",
  }.freeze
  REGRESSIONS = %w[regression-ties regression-hook regression-shape].freeze
  MODES = (%w[smoke parity zero-sql timed retime split explain experiments prepared-workload all] + REGRESSIONS).freeze
  RETIME_ARMS = %w[ar native-prepared].freeze
  RETIME_ROUNDS = 8

  class RackClient < QsqlTopicListBench::RackClient
    def login!
      latest_ip = @ip
      # Give synthetic logins their own loopback limiter buckets. Latest stays
      # on the standard address; do not flush or disable rate limiting.
      @ip = [127, *SecureRandom.random_bytes(3).bytes].join(".")
      super
    ensure
      @ip = latest_ip
    end
  end
  WARMUPS = QsqlTopicListMeasure::WARMUPS
  ROUNDS = 16 # Four forward/reverse cycles; four visits to each slot on each page.
  REQUESTS = QsqlTopicListMeasure::REQUESTS

  # Share Phase 2's Rack client, raw PG and notification observers, split/span
  # accounting, load/CPU snapshots and artifact writer without editing that arm.
  class Run < QsqlTopicListMeasure::Run
    include Explain
    include Inventory
    include Experiments
    include Regressions
    include PreparedWorkload

    def run
      $stdout.sync = true
      puts "[qsql-phase3] artifacts: #{@output}"
      stage("boot") do
        @mode == "prepared-workload" ? audit_boot : QsqlTopicListPhase3.boot!
        refresh_native_statements
        raise "No Phase 3 statements loaded at boot" if @native_sql.empty?
      end
      member_only = %w[smoke retime].include?(@mode) || REGRESSIONS.include?(@mode)
      users = member_only ? USERS.first(1) : USERS
      stage("login") { login(users) }
      if @mode == "prepared-workload"
        stage(@mode) { prepared_workload }
        write_json("success.json", passed: true, mode: @mode)
        return
      end
      if REGRESSIONS.include?(@mode)
        stage(@mode) { regression }
        write_json("success.json", passed: true, mode: @mode)
        return
      end
      stage("zero-sql") { zero_sql(users) } if %w[smoke zero-sql all].include?(@mode)
      stage("parity") { parity("parity", users) } unless %w[zero-sql explain experiments].include?(@mode)
      if %w[timed retime split all].include?(@mode)
        stage("warmup") { warmup }
        stage("timed") { timed } if %w[timed retime all].include?(@mode)
        stage("split") { split } if %w[split all].include?(@mode)
        stage("parity-after") { parity("parity-after", users) }
      end
      stage("explain") { explain(users) } if @mode == "explain"
      stage("experiments") { experiments } if @mode == "experiments"
      write_json("success.json", passed: true, mode: @mode)
    end

    private

    def refresh_native_statements
      @native_statements = Qsql.queries.flat_map(&:known_statements).select do |stmt|
        path = stmt.query.location.to_s
        stmt.compiled? &&
          (path.match?(%r{(?:\A|/)lib/topic_list_data/}) || path.match?(%r{(?:\A|/)plugins/[^/]+/.*_queries\.rb:\d+}))
      end
      @native_sql = @native_statements.to_h { |stmt| [stmt.sql, stmt.label] }
    end

    def login(users)
      restricted = Category.where(read_restricted: true)
      restricted = restricted.where(id: Integer(ENV.fetch("QSQL_RESTRICTED_CATEGORY_ID"))) if ENV["QSQL_RESTRICTED_CATEGORY_ID"]
      @restricted_ids = restricted.pluck(:id)
      raise "No restricted fixture category" if @restricted_ids.empty?

      fixtures = users.to_h do |username|
        user = User.find_by!(username: username)
        role_ok = case username
        when USERS[0] then !user.staff? && user.trust_level == 2
        when USERS[1] then user.admin?
        when USERS[2] then !user.staff? && user.trust_level.zero?
        end
        raise "Unexpected role or inactive fixture: #{username}" unless role_ok && user.active? && user.email_confirmed?

        [username, { id: user.id, admin: user.admin?, staff: user.staff?, trust_level: user.trust_level }]
      end
      @clients = users.to_h do |username|
        client = RackClient.new(@base_url, username: username)
        client.login!
        [username, client]
      end
      pool = ActiveRecord::Base.connection_pool
      ar_prepared = pool.with_connection(&:prepared_statements)
      raise "Fixture AR prepared_statements should be disabled" if ar_prepared

      write_json(
        "run.json",
        mode: @mode, pid: Process.pid, rails: Rails.version, rails_env: Rails.env.to_s,
        ruby: RUBY_DESCRIPTION, yjit_enabled: defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?,
        eager_load: Rails.application.config.eager_load,
        middleware: Rails.application.middleware.map { |entry| entry.klass.to_s },
        ar_database: pool.db_config.configuration_hash.slice(:adapter, :database, :socket, :host, :port, :pool, :prepared_statements),
        ar_prepared_statements_effective: ar_prepared, native_max_prepared: MAX_PREPARED,
        gems: %w[activerecord pg qsql mini_sql rack redis redis-client].to_h { |name| [name, Gem.loaded_specs[name]&.version&.to_s] },
        qsql_db_source: Qsql::DB.instance_method(:exec).source_location.fetch(0), qsql_version: Qsql::VERSION,
        qsql_file_digests: qsql_file_digests,
        plugins_enabled: Discourse.plugins.select(&:enabled?).map(&:name).sort,
        users: fixtures, restricted_category_ids: @restricted_ids, paths: @pages, variant_headers: ARMS,
        timed_user: USERS.first, page_size: @bench::PAGE_SIZE, warmups_per_variant_per_page: WARMUPS,
        rounds: timed_rounds, requests_per_variant_per_page_per_round: REQUESTS,
        timed_order: timed_rounds.times.map { |index| order(index, arms: timed_arms).map { |page, arm, _| [page, arm] } },
        split_repeats: QsqlTopicListMeasure::INVENTORY_REPEATS, inventory_repeats: Inventory::REPEATS,
        native_statement_labels: @native_statements.map(&:label).sort,
      )
    end

    def qsql_file_digests
      library = File.dirname(File.dirname(Qsql::DB.instance_method(:exec).source_location.fetch(0)))
      $LOADED_FEATURES.select do |file|
        file.start_with?("#{library}/qsql/") || file == "#{library}/qsql.rb"
      end.sort.to_h { |file| [file, Digest::SHA256.file(file).hexdigest] }
    end

    def request(username, path, arm, capture: false)
      @clients.fetch(username).call(path, variant: ARMS.fetch(arm), capture: capture)
    end

    def parity(stage_name, users)
      Dir.mkdir(File.join(@output, stage_name), 0o700)
      errors = []
      @initial_topic_ids ||= {}
      checks = users.to_h do |username|
        pages = @pages.to_h do |page, path|
          responses = ARMS.keys.to_h do |arm|
            name = "#{username}-#{page}-#{arm}.json"
            response = request(username, path, arm, capture: true)
            bytes = response.body
            artifact(File.join(stage_name, name)) { |file| file.write(bytes) }
            check = {
              file: name, bytes: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes),
              status: response.status, username: response.username, content_type: response.header("Content-Type"),
            }
            begin
              assert_page!(username, path, response)
              topics = JSON.parse(bytes).fetch("topic_list").fetch("topics")
              ids = topics.map { |topic| topic.fetch("id") }
              check[:topic_ids] = ids
              check[:restricted_topic_ids] = topics.filter_map { |topic| topic["id"] if @restricted_ids.include?(topic.fetch("category_id")) }
              raise "Expected #{@bench::PAGE_SIZE} distinct topic IDs" unless ids.size == @bench::PAGE_SIZE && ids.uniq == ids
            rescue StandardError => error
              # Keep bodies/diffs only in the private run directory, not stdout.
              errors << "#{username}/#{page}/#{arm}: invalid page (#{error.class}); see #{name}"
            end
            [arm, [bytes, check]]
          end
          baseline, original = responses.fetch("ar")
          checks_by_arm = responses.transform_values(&:last)
          ARMS.keys.drop(1).each do |arm|
            actual, actual_check = responses.fetch(arm)
            diff = "#{username}-#{page}-ar-vs-#{arm}.diff"
            equal = baseline == actual
            status = unified_diff(stage_name, original.fetch(:file), actual_check.fetch(:file), diff)
            actual_check.merge!(byte_equal: equal, unified_diff: diff, diff_exit_status: status)
            if status != (equal ? 0 : 1)
              errors << "#{username}/#{page}/#{arm}: diff exit #{status.inspect} disagrees with byte comparison"
            elsif !equal
              limit = [baseline.bytesize, actual.bytesize].min
              offset = (0...limit).find { |i| baseline.getbyte(i) != actual.getbyte(i) } || limit
              actual_check[:first_difference_byte] = offset
              errors << "#{username}/#{page}/#{arm}: bytes differ at offset #{offset}; see #{diff}"
            end
          end
          if ids = original[:topic_ids]
            saved = (@initial_topic_ids[[username, page]] ||= ids)
            errors << "#{username}/#{page}: fixture topic IDs/order changed" unless saved == ids
          end
          [page, checks_by_arm]
        end
        ARMS.each_key do |arm|
          first, second = pages.values.map { |variants| variants.fetch(arm) }
          next unless first[:topic_ids] && second[:topic_ids]

          errors << "#{username}/#{arm}: pages overlap" if (first[:topic_ids] & second[:topic_ids]).any?
          if (first[:restricted_topic_ids] + second[:restricted_topic_ids]).empty? != (username == USERS.last)
            errors << "#{username}/#{arm}: unexpected restricted-topic visibility"
          end
        end
        [username, pages]
      end
      write_json(File.join(stage_name, "checks.json"), passed: errors.empty?, users: checks, errors: errors)
      fail_gate!(stage_name, errors)
    end

    def timed_arms = @mode == "retime" ? RETIME_ARMS : ARMS.keys
    def timed_rounds = @mode == "retime" ? RETIME_ROUNDS : ROUNDS

    def warmup
      return super unless @mode == "retime"

      WARMUPS.times do |index|
        order(index, arms: timed_arms).each do |_, arm, path|
          assert_page!(USERS.first, path, request(USERS.first, path, arm))
        end
      end
    end

    def order(index, arms: ARMS.keys)
      arms = arms.rotate((index / 2) % arms.size)
      arms.reverse! if index.odd?
      pages = @pages.to_a
      pages.reverse! if index.odd? != (index / 8).odd?
      pages.flat_map do |page, path|
        page_arms = page == @pages.keys.first ? arms : arms.reverse
        page_arms.map { |arm| [page, arm, path] }
      end
    end

    def timed
      # Do not install SQL notifications, physical PG wrappers or native split
      # hooks here. The frozen Phase 2 dispatch/profile guards themselves remain.
      raise "SQL observer unexpectedly active" if @bench.sql_trace

      artifact("timed-rounds.jsonl") do |file|
        artifact("timed-round-environment.jsonl") do |env_file|
          timed_rounds.times do |index|
            before = snapshot
            order(index, arms: timed_arms).each_with_index do |(page, arm, path), slot|
              samples = Array.new(REQUESTS)
              gc_before = GC.stat
              REQUESTS.times do |i|
                start = @bench.clock
                response = request(USERS.first, path, arm)
                samples[i] = @bench.clock - start
                assert_page!(USERS.first, path, response)
              end
              gc_after = GC.stat
              jsonl(file, round: index + 1, position: slot + 1, position_on_page: slot % timed_arms.size + 1,
                    page: page, variant: arm, request_ns: samples, gc_before: gc_before, gc_after: gc_after)
            end
            jsonl(env_file, round: index + 1, before: before, after: snapshot)
          end
        end
      end
    end

    def split
      page_hook = Module.new do
        def load(...)
          Phase2.measure(:data) { super }
        end
      end
      renderer_hook = Module.new do
        def dump(...)
          Phase2.measure(:serialization) { super }
        end
      end
      query_hook = Module.new do
        def exec(...)
          Phase2.measure(:data) { super }
        end
      end
      auth_hook = Module.new do
        def lookup(...)
          Phase2.measure(:data) { super }
        end
      end
      native_token = TopicListData::Auth::CookieToken
      Qsql::DB.prepend(query_hook)
      native_token.singleton_class.prepend(auth_hook)
      TopicListData::Page.singleton_class.prepend(page_hook)
      TopicListData::Renderer.singleton_class.prepend(renderer_hook)
      time_split
    ensure
      detach(page_hook)
      detach(renderer_hook)
      detach(query_hook)
      detach(auth_hook)
    end

    def time_split_request(page, arm, path, repeat)
      row = super
      unless row.fetch(:data_including_pg_ns).positive? && row.fetch(:serialization_including_pg_ns).positive?
        raise "Missing data or serialization split hook for #{page}/#{arm}"
      end
      row
    end

    def fail_gate!(name, errors)
      return if errors.empty?

      errors.each { |error| warn error }
      raise "Phase 3 #{name} failed: #{errors.size} difference(s); see #{@output}"
    end

    def stage(name)
      puts "[qsql-phase3] #{name}"
      before = snapshot
      completed = false
      yield
      completed = true
    ensure
      write_json("#{name}-environment.json", before: before, after: snapshot, completed: completed)
    end
  end
end

mode = ARGV.shift || "all"
abort "Expected one mode: #{QsqlTopicListPhase3::MODES.join('|')}" unless QsqlTopicListPhase3::MODES.include?(mode) && ARGV.empty?
QsqlTopicListPhase3::Run.new(mode).run
