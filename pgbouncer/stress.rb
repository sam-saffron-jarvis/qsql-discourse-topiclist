# frozen_string_literal: true

require "qsql"

module StressQueries
  extend Qsql::Queries

  BackendPrepared = column("SELECT statement FROM pg_prepared_statements WHERE NOT from_sql")

  def self.add_variant(id, custom: false)
    query = one(<<~SQL)
      SELECT pg_backend_pid() AS pid, :token::bigint AS token,
             :token::bigint * 3 + #{id} AS check_value, #{id}::int AS variant
    SQL
    const_set(:"Variant#{id}", query)
    query.custom_plan if custom
    [id, query].freeze
  end
end

class StressClient
  attr_reader :counts, :pids

  def initialize(id, db, clients, variants, fresh, custom, server_cap)
    @id, @db, @clients = id, db, clients
    @variants, @fresh, @custom, @server_cap = variants, fresh, custom, server_cap
    @unnamed = db.unprepared
    @token = id
    @counts = Hash.new(0)
    @pids = Hash.new(0)
  end

  def run(iterations)
    check(@db.pg.respond_to?(:close_prepared), "need protocol Close (pg with libpq 17+) for qsql eviction behind PgBouncer")
    @stage = "LRU probe"
    probe_lrus

    @stage = "first-use pipelines"
    first_use_batch(*@fresh.first(2))
    transaction { first_use_batch(*@fresh.last(2)) }

    iterations.times do |i|
      @stage = "iteration #{i + 1}"
      v = ->(shift) { @variants[(@id + i * 3 + shift) % @variants.length] }
      execute(@db, v.call(0))
      execute(@unnamed, v.call(2))
      batch(@db, v.call(4), @custom, v.call(5), v.call(4))
      batch(@unnamed, v.call(6), v.call(7))
      transaction do
        execute(@db, v.call(8))
        execute(@unnamed, v.call(9))
        batch(@db, v.call(10), @custom, v.call(11))
      end
    end
  end

  private

  def check(condition, message)
    raise "client #{@id} #{@stage}: #{message}" unless condition
  end

  def record_pid(pid)
    @pids[pid] += 1
    @transaction_pids[pid] = true if @transaction_pids
  end

  def verify(view, shape, token, row, path)
    id, query = shape
    want = [token, token * 3 + id, id]
    got = [row.token, row.check_value, row.variant] if row
    check(got == want, "#{query.label} expected #{want.inspect}, got #{got.inspect}")
    pid = row.pid
    check(pid.is_a?(Integer) && pid.positive?, "#{query.label} returned invalid backend PID #{pid.inspect}")
    record_pid(pid)
    mode = view.prepare? && !query.custom_plan? ? :prepared : :unprepared
    @counts[:verified_queries] += 1
    @counts[:transaction_queries] += 1 if @transaction_pids
    @counts[:"#{path}_#{mode}"] += 1
    pid
  end

  def check_cache
    size = @db.prepared.length
    check(size <= @db.max_prepared, "qsql cache has #{size} entries (limit #{@db.max_prepared})")
    @counts[:peak_qsql_cache] = [@counts[:peak_qsql_cache], size].max
  end

  def execute(view, shape)
    _id, query = shape
    token = (@token += @clients)
    verify(view, shape, token, query.call(view, token:), :single)
    check_cache
  end

  def batch(view, *shapes)
    jobs = shapes.map { |shape| [shape, @token += @clients] }
    futures = view.pipeline do |pipeline|
      jobs.map { |(_, query), token| pipeline.call(query, token:) }
    end
    pids = jobs.zip(futures).map do |(shape, token), future|
      verify(view, shape, token, future.value, :pipeline)
    end
    check(pids.uniq.size == 1, "one pipeline ran on multiple backends: #{pids.inspect}")
    @counts[:pipelines] += 1
    @counts[:transaction_pipelines] += 1 if @transaction_pids
    check_cache
  end

  def transaction
    @transaction_pids = {}
    @db.transaction do
      yield
      check(@transaction_pids.size == 1, "transaction used backends #{@transaction_pids.keys.inspect}, expected one")
    end
    @counts[:transactions] += 1
  ensure
    @transaction_pids = nil
  end

  def first_use_batch(first, second)
    names = [first, second].map { |_, query| query.pg_name }
    check((@db.prepared & names).empty?, "first-use batch already has named statements")
    batch(@db, first, @custom, first, second)
    names = [first, second].map { |_, query| query.pg_name }
    check((@db.prepared & names) == names, "first-use names missing or in wrong LRU order")
    check(!@db.prepared.include?(@custom.last.pg_name), "custom_plan was retained as a named statement")
    @counts[:mixed_first_use_pipelines] += 1
    @counts[:named_first_uses_in_pipeline] += names.length
  end

  def probe_lrus
    # More names than the server cache, but still held by qsql. Pin one backend to
    # distinguish a server LRU eviction from a simple switch to a cold backend.
    loaded = @variants.first(@db.max_prepared).map(&:last)
    first, second, third = loaded
    extra = @variants[@db.max_prepared]
    transaction do
      @variants.first(@db.max_prepared).each { |shape| execute(@db, shape) }
      check(@db.prepared == loaded.map(&:pg_name), "unexpected initial qsql LRU order")
      check_server_cache(loaded.last(@server_cap))
      @counts[:pgbouncer_eviction_probes] += 1

      # qsql still has the name; PgBouncer must restore it transparently on the same backend.
      execute(@db, @variants.first)
      check_server_cache((loaded.drop(1) + [first]).last(@server_cap))
      @counts[:pgbouncer_rebind_probes] += 1

      execute(@db, extra)
      order = loaded.drop(2) + [first, extra.last]
      check(@db.prepared == order.map(&:pg_name), "qsql did not evict the LRU (#{second.label})")
      execute(@db, @variants[1])
      check(@db.prepared == (order.drop(1) + [second]).map(&:pg_name), "qsql did not reprepare #{second.label} and evict #{third.label}")
      @counts[:qsql_eviction_probes] += 2
      @counts[:qsql_reprepare_probes] += 1
    end
  end

  def check_server_cache(expected)
    before = @db.prepared
    found = StressQueries::BackendPrepared.call(@unnamed)
    check(found.sort == expected.map(&:sql).sort,
          "unexpected backend named cache (expected #{expected.map(&:label).inspect}, got #{found.inspect})")
    check(@db.prepared == before, "unnamed catalog probe changed the qsql named cache")
    @counts[:verified_backend_cache_snapshots] += 1
  end
end

url = ENV.fetch("DATABASE_URL")
clients = Integer(ENV.fetch("STRESS_CLIENTS", "8"), 10)
iterations = Integer(ENV.fetch("STRESS_ITERATIONS", "100"), 10)
server_cap = Integer(ENV.fetch("STRESS_SERVER_CACHE", "4"), 10)
qsql_cap = Integer(ENV.fetch("STRESS_QSQL_CACHE", "6"), 10)
abort "need at least three clients and one iteration" unless clients >= 3 && iterations.positive?
abort "need a positive server cache and a qsql cache of at least 4 and larger than the server cache" unless
  server_cap.positive? && qsql_cap >= 4 && qsql_cap > server_cap

variants = Array.new([12, qsql_cap + 4].max) { |i| StressQueries.add_variant(i) }.freeze
fresh = Array.new(4) { |i| StressQueries.add_variant(variants.length + i) }.freeze
custom = StressQueries.add_variant(variants.length + fresh.length, custom: true)

$stdout.sync = true
puts "Stress: #{clients} independent clients, #{iterations} iterations/client, #{variants.length} rotating named variants, " \
     "qsql cache=#{qsql_cap}, expected PgBouncer cache=#{server_cap}; pg=#{PG::VERSION}, libpq=#{PG.library_version}"

# Compile on one connection before threads can pin both backends. Cold Describe
# holds qsql's compilation lock while waiting for a backend; named plans are
# still first-use on each client after boot.
bootstrap = PG.connect(url)
begin
  Qsql.boot!(Qsql.connect(bootstrap))
ensure
  bootstrap.finish unless bootstrap.finished?
end

ready = Queue.new
start = Queue.new
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
workers = Array.new(clients) do |id|
  Thread.new(id + 1) do |client_id|
    begin
      pg = PG.connect(url)
    ensure
      ready << true
    end
    start.pop
    db = Qsql.connect(pg, max_prepared: qsql_cap)
    client = StressClient.new(client_id, db, clients, variants, fresh, custom, server_cap)
    client.run(iterations)
    [client_id, client, nil]
  rescue StandardError => error
    [client_id, client, error]
  ensure
    pg.finish if pg && !pg.finished?
  end
end
clients.times { ready.pop }
clients.times { start << true }

results = workers.map(&:value)
errors = results.select { |_, _, error| error }
totals = Hash.new(0)
by_pid = Hash.new { |hash, pid| hash[pid] = {} }
results.each do |id, client, _|
  next unless client
  client.counts.each do |key, count|
    totals[key] = key == :peak_qsql_cache ? [totals[key], count].max : totals[key] + count
  end
  client.pids.sort.each { |pid, count| by_pid[pid][id] = count }
  puts "client #{id}: #{client.pids.sort.map { |pid, count| "#{pid}=#{count}" }.join(', ')}"
end
puts "Backend observations: #{by_pid.size} distinct PIDs, #{by_pid.count { |_, observations| observations.size > 1 }} shared by multiple clients, " \
     "#{results.count { |_, client, _| client && client.pids.size > 1 }} clients saw multiple PIDs"
by_pid.sort.each do |pid, observations|
  puts "backend #{pid}: clients=#{observations.keys.join(',')} verified_queries=#{observations.values.sum}"
end
puts totals.sort.map { |key, count| "#{key}=#{count}" }.join(" ")
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
puts format("%.3fs elapsed, %d/%d clients completed", elapsed, clients - errors.length, clients)
errors.each do |id, _, error|
  warn "client #{id} failed: #{error.full_message(highlight: false, order: :top)}"
end
exit 1 unless errors.empty?
