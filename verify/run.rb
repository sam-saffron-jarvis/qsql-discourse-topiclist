# frozen_string_literal: true

require_relative "capture"
require_relative "ar_executor"
require_relative "adapter"
require_relative "probe"

module QsqlTopicListVerify
  WARMUP = 200
  ROUNDS = 16
  PER_BLOCK = 100
  SPLIT_REPEATS = 20
  INVENTORY_REPEATS = 3

  def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)

  class Run
    def initialize(mode, dir)
      raise "Expected smoke or full and a new output directory" unless %w[smoke full].include?(mode) && dir && !File.exist?(dir)
      @mode = mode
      @dir = dir
      FileUtils.mkdir_p(dir, mode: 0o700)
      @clients = {}
    end

    def run
      puts "verify #{@mode}: #{@dir}"
      stage(:setup) do
        Phase2.boot!
        write("runtime.json", {
          pid: Process.pid, ruby: RUBY_DESCRIPTION, yjit: RubyVM::YJIT.enabled?, rails: Rails.version,
          pg_gem: PG::VERSION, rails_env: Rails.env, page_size: TopicQuery::DEFAULT_PER_PAGE_COUNT,
          warmup_per_arm_page: WARMUP, rounds: ROUNDS, requests_per_block: PER_BLOCK,
          split_repeats: SPLIT_REPEATS, inventory_repeats: INVENTORY_REPEATS,
        })
        write("connections.json", connections)
        USERS.each do |username|
          @clients[username] = Session.new(username)
          @clients[username].login!
        end
        QsqlTopicListVerify.parity!(@dir, @clients, "initial")
      end
      if @mode == "full"
        stage(:warmup) { warmup }
        stage(:timed) { timed }
        stage(:after_timing_parity) { QsqlTopicListVerify.parity!(@dir, @clients, "after-timing") }
      end
      Probe.install # No PG hooks, SQL subscribers or event/registry wrappers during timings.
      stage(:pg_split) { pg_split } if @mode == "full"
      stage(:inventory) { inventory }
      write("success.json", { successful: true, rotations: @clients.transform_values(&:rotations) })
    end

    def connections
      sql = "SELECT current_user, session_user, current_database(), current_schemas(true), pg_backend_pid()"
      settings = "SELECT name, setting, unit, source FROM pg_settings ORDER BY name"
      ar = ActiveRecord::Base.connection
      raise "ActiveRecord prepared unexpectedly enabled" if ar.prepared_statements?
      result = { original_ar_and_rewritten_ar: {
        identity: ar.exec_query(sql).rows.first, prepared: ar.prepared_statements?,
        settings: ar.exec_query(settings).rows.to_h { |name, *info| [name, info] },
      } }
      { qsql_prepared: "prepared", qsql_unprepared: "unprepared" }.each do |arm, mode|
        db = Phase2.connection(mode)
        result[arm] = { identity: db.catalog(sql).first, prepared: db.prepare?,
          settings: db.catalog(settings).to_h { |name, *info| [name, info] } }
      end
      result[:fixture_settings] = SiteSetting.public_methods.grep(/auth_token|last_seen|visit/).select do |name|
        name.to_s.match?(/rotation|verbose_auth|last_seen|visit_tracking/)
      end.select { |name| SiteSetting.method(name).arity == 0 }.to_h { |name| [name, SiteSetting.public_send(name)] }
      result
    end

    def schedule(round)
      arms = ARMS.keys.rotate((round / 2) % 4)
      arms.reverse! if round.odd?
      pages = PAGES.to_a
      pages.reverse! if (round % 2) != (round / 8 % 2)
      pages.flat_map { |page, path| arms.map { |arm| [page, path, arm] } }
    end

    def warmup
      client = @clients.fetch(USERS.first)
      (WARMUP / 20).times do |i|
        schedule(i).each do |_, path, arm|
          20.times { client.assert_latest(client.request(path, arm)) }
        end
      end
    end

    def timed
      client = @clients.fetch(USERS.first)
      jsonl("timed-rounds.jsonl") do |file|
        ROUNDS.times do |round|
          started = snapshot
          schedule(round).each_with_index do |(page, path, arm), position|
            samples = Array.new(PER_BLOCK)
            rotations = client.rotations
            before = GC.stat
            PER_BLOCK.times do |i|
              start = QsqlTopicListVerify.clock
              response = client.request(path, arm)
              samples[i] = QsqlTopicListVerify.clock - start
              client.assert_latest(response)
            end
            after = GC.stat
            delta = %i[count minor_gc_count major_gc_count total_allocated_objects].to_h { |key| [key, after.fetch(key) - before.fetch(key)] }
            emit(file, { round: round + 1, position: position + 1, page:, arm:, duration_ns: samples,
              gc_delta: delta, rotations: client.rotations - rotations, environment_before_round: started })
          end
          puts "round #{round + 1}/#{ROUNDS} load=#{snapshot.fetch(:loadavg)}"
        end
      end
    end

    def pg_split
      client = @clients.fetch(USERS.first)
      jsonl("pg-split.jsonl") do |file|
        SPLIT_REPEATS.times do |repeat|
          schedule(repeat).each do |page, path, arm|
            row = Probe.request(client, path, arm, details: false)
            emit(file, row.merge(page:, arm:, repeat: repeat + 1))
          end
        end
      end
    end

    def inventory
      rows = []
      Probe.with_notifications do
        jsonl("inventory.jsonl") do |file|
          INVENTORY_REPEATS.times do |repeat|
            @clients.each do |user, client|
              schedule(repeat).each do |page, path, arm|
                row = Probe.request(client, path, arm, details: true).merge(user:, page:, arm:, repeat: repeat + 1)
                emit(file, row)
                rows << row
              end
            end
          end
        end
      end
      Probe.validate!(rows)
      puts "inventory: #{rows.size} requests, matching rewritten SQL/protocol and zero qsql AR/MiniSql events"
    end

    def snapshot
      dir = "/sys/fs/cgroup"
      { at_utc: Time.now.utc.iso8601(6), loadavg: File.read("/proc/loadavg").strip,
        cpu_max: File.read("#{dir}/cpu.max").strip, cpu_stat: File.read("#{dir}/cpu.stat").strip,
        memory_max: File.read("#{dir}/memory.max").strip }
    end

    def stage(name)
      before = snapshot
      puts "#{name} start load=#{before[:loadavg]}"
      completed = false
      yield
      completed = true
    ensure
      write("#{name}-environment.json", { before:, after: snapshot, completed: })
    end

    def write(name, data) = File.write("#{@dir}/#{name}", JSON.pretty_generate(data) + "\n")
    def jsonl(name, &block) = File.open("#{@dir}/#{name}", "w", &block)
    def emit(file, data) = file.puts(JSON.generate(data))
  end
end

$stdout.sync = true
QsqlTopicListVerify::Run.new(*ARGV).run
