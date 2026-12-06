# frozen_string_literal: true

require "rack/mock"
require "digest"
require "json"
require "uri"
require "fileutils"
require "time"

# Load only the code under test and its selectors, not bench.rb, inventory.rb,
# run.rb, measure.rb or any prior verifier capture code.
$LOADED_FEATURES << File.expand_path("../vendor/qsql/lib/qsql.rb", __dir__)
require_relative "../phase2/adapter"
require_relative "../phase3/switch"
require_relative "observe"
require_relative "perturb"

module Verify3
  USERS = %w[qsql_viewer qsql_steward qsql_newcomer].freeze
  ARMS = { ar: nil, frozen: "prepared", native: "native-prepared", unprepared: "native-unprepared" }.freeze
  PATHS = { p1: "/latest.json", p2: "/latest.json?page=1" }.freeze
  WARMUP = 200
  ROUNDS = 16
  REQUESTS = 100
  NS = :nanosecond

  def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC, NS)

  class Client
    attr_reader :username

    def initialize(username, login_ip)
      @login_ip = login_ip
      @username = username
      @url = "http://#{GlobalSetting.hostname}"
      @jar = {}
      @cookie = nil
    end

    def login!
      status, _, data = send_request("/session/csrf.json", capture: true)
      raise "csrf #{status}" unless status == 200
      form = URI.encode_www_form(login: username, password: ENV.fetch("QSQL_PASSWORD"))
      status, _, data = send_request("/session.json", capture: true, form:, csrf: JSON.parse(data).fetch("csrf"),
        extra: { "REMOTE_ADDR" => @login_ip })
      raise "login #{username} HTTP #{status}" unless status == 200 && @jar.key?("_t") && !JSON.parse(data)["error"]
    end

    def send_request(path, arm: :ar, capture: false, form: nil, csrf: nil, extra: {})
      env = Rack::MockRequest.env_for(@url + path, method: form ? "POST" : "GET", input: form || "",
        "HTTP_HOST" => GlobalSetting.hostname, "HTTP_ACCEPT" => "application/json", "HTTP_ACCEPT_LANGUAGE" => "en",
        "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest", "HTTP_USER_AGENT" => "Mozilla/5.0 (X11; Linux x86_64) VerifyLatest/3",
        "REMOTE_ADDR" => "127.0.0.1")
      env["HTTP_COOKIE"] = @cookie if @cookie
      header = ARMS.fetch(arm)
      env["HTTP_X_QSQL_BENCH"] = header if header
      if form
        env["CONTENT_TYPE"] = "application/x-www-form-urlencoded"
        env["HTTP_ORIGIN"] = @url
        env["HTTP_REFERER"] = @url + "/login"
        env["HTTP_X_CSRF_TOKEN"] = csrf
      end
      env.merge!(extra)
      status, headers, body = Rails.application.call(env)
      data = +"".b if capture
      bytes = 0
      begin
        body.each do |chunk|
          bytes += chunk.bytesize
          data << chunk if capture
        end
      ensure
        body.close if body.respond_to?(:close)
      end
      @last_cookie_names = [] if capture
      if (cookies = headers["set-cookie"] || headers["Set-Cookie"])
        Array(cookies).each do |entry|
          entry.each_line do |line|
            name, value = line.partition(";").first.strip.split("=", 2)
            next unless value
            @last_cookie_names << name if capture
            value.empty? ? @jar.delete(name) : @jar[name] = value
          end
        end
        @cookie = @jar.map { |name, value| "#{name}=#{value}" }.join("; ")
      end
      [status, headers, data, bytes, @last_cookie_names]
    end

    def valid?(response)
      status, headers, _, bytes = response
      status == 200 && bytes.positive? && headers["x-discourse-username"] == username &&
        headers["content-type"]&.start_with?("application/json")
    end

    def verify!(response)
      raise "#{username}: invalid latest HTTP #{response[0]} (#{response[1]['x-discourse-username'].inspect})" unless valid?(response)
    end
  end

  class Run
    def initialize(mode)
      @mode = mode
      @dir = File.join(__dir__, "v3-#{mode}-#{Process.pid}")
      Dir.mkdir(@dir, 0o700)
      @environment = {}
      @token_ids = []
    end

    def write(name, object) = File.write(File.join(@dir, name), JSON.pretty_generate(object) + "\n")
    def file(name, &block) = File.open(File.join(@dir, name), "w", &block)

    def snapshot
      { utc: Time.now.utc.iso8601(6), loadavg: File.read("/proc/loadavg").strip,
        cpu_max: File.read("/sys/fs/cgroup/cpu.max").strip, cpu_stat: File.read("/sys/fs/cgroup/cpu.stat").lines.to_h { |line| line.split },
        memory_max: File.read("/sys/fs/cgroup/memory.max").strip }
    end

    def stage(name)
      puts "verify3 #{name}"
      before = snapshot
      yield
      passed = true
    ensure
      @environment[name] = { before:, after: snapshot, completed: !!passed }
      write("environment.json", @environment)
    end

    def run
      $stdout.sync = true
      puts "verify3 artifacts: #{File.basename(@dir)}"
      stage("boot") { boot }
      @clients = {}
      stage("login") do
        USERS.each do |user|
          id = User.find_by!(username: user).id
          before = UserAuthToken.where(user_id: id).pluck(:id)
          @clients[user] = Client.new(user, {"smoke" => "127.0.0.31", "full" => "127.0.0.32", "scratch" => "127.0.0.36", "edge" => "127.0.0.37"}.fetch(@mode))
          begin
            @clients[user].login!
          ensure
            @token_ids.concat(UserAuthToken.where(user_id: id).pluck(:id) - before)
          end
        end
      end
      stage("initial-parity") { @baseline = parity("initial", USERS, ARMS.keys, strict: true) }
      if @mode == "full"
        stage("warmup") { cells.each { |page, arm| WARMUP.times { request(page, arm) } } }
        stage("timing") { timed }
        stage("after-timing-parity") { parity("after-timing", USERS, ARMS.keys, strict: true) }
      end
      stage("hidden-work") { observe }
      stage("perturbations") { @mode == "edge" ? edge_cases : perturb } unless @mode == "scratch"
      write("success.json", { completed: true })
    ensure
      if @token_ids.any?
        deleted = UserAuthToken.where(id: @token_ids).delete_all
        write("session-cleanup.json", { verifier_created_token_ids: @token_ids, removed: deleted,
          remaining: UserAuthToken.where(id: @token_ids).pluck(:id) })
      end
    end

    def boot
      probes = []
      hook = Module.new do
        define_method(:describe) do |sql|
          start = Verify3.clock
          super(sql)
        ensure
          probes << [sql[%r{\A/\* (.*?) \*/}, 1], Verify3.clock - start]
        end
      end
      Qsql::DB.prepend(hook)
      start = Verify3.clock
      alloc = GC.stat(:total_allocated_objects)
      QsqlTopicListPhase3.boot!
      wall = Verify3.clock - start
      objects = GC.stat(:total_allocated_objects) - alloc
      hook.remove_method(:describe)
      stmts = Qsql.queries.flat_map(&:known_statements)
      @labels = stmts.to_h { |stmt| [stmt.pg_name, stmt.label] }
      write("boot.json", { ruby: RUBY_DESCRIPTION, yjit: RubyVM::YJIT.enabled?, rails: Rails.version,
        eager_load: Rails.application.config.eager_load, middleware: Rails.application.middleware.map { |e| e.klass.to_s },
        ar_prepared: ActiveRecord::Base.connection_pool.with_connection(&:prepared_statements),
        postgres: ActiveRecord::Base.connection_pool.with_connection { |ar| ar.select_value("SHOW server_version") },
        switch_boot_ns: wall, switch_boot_objects: objects, describe_probes: probes,
        known_latest_statements: stmts.count { |s| s.label.start_with?("TopicListData::TopicsQueries::Latest") },
        declared_latest_variants: TopicListData::TopicsQueries::VARIANTS.length,
        prepared_after_boot: prepared_catalog,
        site_settings: %i[remove_muted_tags_from_latest tagging_enabled max_category_nesting create_thumbnails content_localization_enabled nested_replies_enabled shared_drafts_category].to_h { |key| [key, SiteSetting.public_send(key)] } })
    ensure
      hook.remove_method(:describe) if hook&.instance_methods(false)&.include?(:describe)
    end

    def prepared_catalog
      ActiveRecord::Base.connection_pool.with_connection do |ar|
        ar.select_all("SELECT name, generic_plans, custom_plans FROM pg_prepared_statements ORDER BY name").to_a.map do |row|
          row.merge("label" => @labels[row.fetch("name")])
        end
      end
    end

    def request(page, arm, username = USERS.first, capture: false, strict: true, extra: {})
      client = @clients.fetch(username)
      response = client.send_request(PATHS.fetch(page), arm:, capture:, extra:)
      client.verify!(response) if strict
      response
    end

    def parity(stage, users, arms, strict: false, extra: {})
      stage_dir = File.join(@dir, stage)
      Dir.mkdir(stage_dir, 0o700)
      checks = users.flat_map do |user|
        PATHS.keys.product(arms).map do |page, arm|
          file_name = "#{user}-#{page}-#{arm}.json"
          response = request(page, arm, user, capture: true, strict: false, extra:)
          status, _, data = response
          valid = @clients.fetch(user).valid?(response)
          File.binwrite(File.join(stage_dir, file_name), data)
          topics = valid ? JSON.parse(data).fetch("topic_list").fetch("topics") : []
          { user:, page:, arm:, file: file_name, status:, valid:, bytes: data.bytesize, sha256: Digest::SHA256.hexdigest(data),
            topic_ids: topics.map { |topic| topic.fetch("id") }, restricted_ids: topics.filter_map { |t| t["id"] if t["category_id"] == 11 } }
        end
      end
      checks.group_by { |row| row.values_at(:user, :page) }.each_value do |rows|
        ar = rows.find { |row| row.fetch(:arm) == :ar }
        baseline = File.binread(File.join(stage_dir, ar.fetch(:file)))
        rows.each do |row|
          actual = File.binread(File.join(stage_dir, row.fetch(:file)))
          identical = baseline == actual
          row[:byte_equal] = identical
          row[:first_difference] = (0...[baseline.bytesize, actual.bytesize].min).find { |i| baseline.getbyte(i) != actual.getbyte(i) } || [baseline.bytesize, actual.bytesize].min unless identical
        end
      end
      write("#{stage}.json", checks)
      if strict
        raise "#{stage}: byte parity or authenticated JSON failed" unless checks.all? { |row| row[:byte_equal] && row[:valid] }
        checks.group_by { |r| r.values_at(:user, :arm) }.each do |(user, _arm), (p1, p2)|
          ids = [p1, p2].map { |p| p.fetch(:topic_ids) }
          raise "#{stage}: incorrect page size, duplicates, or overlap" unless ids.all? { |page| page.size == 30 && page.uniq == page } && (ids[0] & ids[1]).empty?
          counts = [p1, p2].map { |p| p.fetch(:restricted_ids).size }
          raise "#{stage}: unexpected restricted counts" unless counts == (user == USERS.last ? [0, 0] : [2, 3])
        end
      end
      checks
    end

    private

    def cells = PATHS.keys.product(ARMS.keys)

    def timed
      file("timings.jsonl") do |io|
        file("round-environment.jsonl") do |context|
          ROUNDS.times do |i|
            before = snapshot
            position = cells.rotate((i / 2) % cells.length)
            position.reverse! if i.odd?
            position.each_with_index do |(page, arm), slot|
              samples = Array.new(REQUESTS)
              gc_before = GC.stat
              client = @clients.fetch(USERS.first)
              path = PATHS.fetch(page)
              REQUESTS.times do |j|
                start = Verify3.clock
                response = client.send_request(path, arm:)
                samples[j] = Verify3.clock - start
                client.verify!(response)
              end
              gc_after = GC.stat
              io.puts(JSON.generate({ round: i + 1, slot: slot + 1, page:, arm:, samples_ns: samples,
                allocated: gc_after.fetch(:total_allocated_objects) - gc_before.fetch(:total_allocated_objects),
                gc: gc_after.fetch(:count) - gc_before.fetch(:count) }))
            end
            context.puts(JSON.generate({ round: i + 1, before:, after: snapshot }))
          end
        end
      end
    end

    include Observation
    include Perturbation
  end
end

Verify3::Run.new(ARGV.fetch(0)).run
