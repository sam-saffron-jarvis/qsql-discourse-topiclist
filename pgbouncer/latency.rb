# frozen_string_literal: true

require "qsql"

module LatencyQueries
  extend Qsql::Queries

  Scalar = value("SELECT :n::bigint * 7 + 3 AS score")

  Lookup = one(<<~SQL)
    SELECT input.id, 'item-' || input.id::text AS label, (input.id % 2 = 0) AS active
    FROM (VALUES (:n::int), (:n::int + 1), (:n::int + 2)) AS input(id)
    WHERE input.id = :n::int
  SQL

  SmallList = many(<<~SQL)
    SELECT bucket, :n::int + bucket * 7 AS score, 'tag-' || bucket::text AS label
    FROM generate_series(1, :width::int) AS buckets(bucket)
    ORDER BY bucket
  SQL
end

class LatencyBenchmark
  QUERIES = {
    scalar: LatencyQueries::Scalar,
    one_row: LatencyQueries::Lookup,
    small_list: LatencyQueries::SmallList
  }.freeze

  def initialize(db)
    @views = { prepared: db, unprepared: db.unprepared }
    prepared_first = @views.to_a.freeze
    @orders = [prepared_first, prepared_first.reverse.freeze].freeze
    @samples = QUERIES.transform_values { { prepared: [], unprepared: [] } }
  end

  def run(blocks, measure:)
    # Each block runs two rounds of the mix, with both orders for each query.
    blocks.times do |block|
      2.times do |round|
        QUERIES.each_with_index do |(shape, query), index|
          n = ((block * 2 + round) * 131 + index) % 10_000 + 1
          width = 3 + n % 6
          binds = shape == :small_list ? { n:, width: } : { n: }
          first, second = @orders[(round + index + block) % 2]
          first_result = call(first, shape, query, binds, measure)
          second_result = call(second, shape, query, binds, measure)
          # Check the values after both calls, so checking one arm never delays the other.
          expected = expected_result(shape, n, width)
          verify(first.first, shape, n, expected, first_result)
          verify(second.first, shape, n, expected, second_result)
        end
      end
    end
  end

  def report
    groups = {
      overall: {
        prepared: @samples.values.flat_map { |modes| modes[:prepared] },
        unprepared: @samples.values.flat_map { |modes| modes[:unprepared] }
      }
    }.merge(@samples)
    puts format("%-12s %-12s %8s %12s %12s %12s", "query", "mode", "calls", "p50_us", "p95_us", "mean_us")
    groups.each do |query, modes|
      modes.each do |mode, durations|
        sorted = durations.sort
        p50 = sorted[(sorted.length * 50 + 99) / 100 - 1] / 1_000.0
        p95 = sorted[(sorted.length * 95 + 99) / 100 - 1] / 1_000.0
        mean = sorted.sum.fdiv(sorted.length) / 1_000
        puts format("%-12s %-12s %8d %12.2f %12.2f %12.2f", query, mode, sorted.length, p50, p95, mean)
      end
    end
  end

  private

  def call(arm, shape, query, binds, measure)
    mode, view = arm
    return query.call(view, **binds) unless measure

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
    result = query.call(view, **binds)
    duration = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - started
    @samples[shape][mode] << duration
    result
  end

  def expected_result(shape, n, width)
    case shape
    when :scalar then n * 7 + 3
    when :one_row then { id: n, label: "item-#{n}", active: n.even? }
    when :small_list
      (1..width).map { |bucket| { bucket:, score: n + bucket * 7, label: "tag-#{bucket}" } }
    end
  end

  def verify(mode, shape, n, expected, result)
    actual = case shape
    when :scalar then result
    when :one_row then result&.to_h
    when :small_list then result.map(&:to_h)
    end
    return if actual == expected
    raise "#{mode} #{shape} n=#{n}: expected #{expected.inspect}, got #{actual.inspect}"
  end
end

url = ENV.fetch("DATABASE_URL")
blocks = Integer(ENV.fetch("LATENCY_BLOCKS", "200"), 10)
warmup = Integer(ENV.fetch("LATENCY_WARMUP_BLOCKS", "20"), 10)
abort "LATENCY_BLOCKS and LATENCY_WARMUP_BLOCKS must be positive" unless blocks.positive? && warmup.positive?

pg = PG.connect(url)
begin
  db = Qsql.connect(pg)
  Qsql.boot!(db)
  benchmark = LatencyBenchmark.new(db)
  expected = LatencyBenchmark::QUERIES.values.map(&:pg_name).sort
  pairs_per_block = 2 * expected.length
  puts "#{RUBY_DESCRIPTION}; qsql=#{Qsql::VERSION}, pg=#{PG::VERSION}, libpq=#{PG.library_version}, PostgreSQL=#{pg.server_version}"
  puts "1 connection; autocommit; no pipelines; qsql cache limit=#{db.max_prepared}; #{expected.length} SQL texts"
  puts "Mix: scalar, one-row lookup, and 3–8 generated rows (equal weight); paired AB/BA per query and block, identical binds within pairs"
  puts "Warmup: #{warmup * pairs_per_block} pairs; measured: #{blocks * pairs_per_block} pairs (#{blocks * 2} pairs/query)"
  puts "Wall clock: CLOCK_MONOTONIC; includes qsql execution and decoding, excludes bind generation and verification; nearest-rank percentiles"
  benchmark.run(warmup, measure: false)
  raise "the named cache did not warm to the expected #{expected.length} statements" unless db.prepared.sort == expected
  benchmark.run(blocks, measure: true)
  raise "the named cache contents changed during measurement" unless db.prepared.sort == expected
  benchmark.report
ensure
  pg.finish unless pg.finished?
end
