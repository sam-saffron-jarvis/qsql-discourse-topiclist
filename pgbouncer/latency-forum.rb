# frozen_string_literal: true
require "qsql"
require_relative "suite-tree/examples/forum"

mono = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) }
PG.connect(ENV.fetch("DATABASE_URL")) do |pg|
  raise "use qsql_test fixture search_path" unless pg.exec("SELECT current_schema()").getvalue(0, 0) == "qsql_test"
  db = Qsql.connect(pg)
  Qsql.boot!(db)
  views = [db, db.unprepared]
  samples = [[], []]
  2_200.times do |i|
    viewer, limit = ([1, 2, 3, 5][(i / 2) % 4]), 30
    result = []
    [i % 2, 1 - (i % 2)].each do |mode|
      start = mono.call
      result[mode] = Forum::TopicList.call(views[mode], viewer:, limit:)
      samples[mode] << (mono.call - start) if i >= 200
    end
    lhs, rhs = result.map { |rows| rows.map { |row| [row.to_h, row.tags] } }
    raise "wrong/unequal results" unless lhs.size == limit && lhs == rhs
  end
  puts "qsql_test (200 seeded topics), Forum::TopicList with tags (two SQL calls), limit 30, viewers 1/2/3/5, 200 warmup then 2000 paired AB/BA samples per mode; units µs/list"
  samples.each_with_index do |list, mode|
    sorted = list.sort
    puts format("%s p50=%.2f p95=%.2f mean=%.2f", %w[prepared unprepared][mode], sorted[999] / 1000.0, sorted[1899] / 1000.0, list.sum.fdiv(list.length * 1000))
  end
end
