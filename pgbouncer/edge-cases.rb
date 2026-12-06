# frozen_string_literal: true
require "qsql"

module EdgeQueries
  extend Qsql::Queries
  Divide = value("SELECT 6 / :n::int AS n")
  Later = value("SELECT :n::int + 7 AS n")
  Third = value("SELECT :n::int + 11 AS n")
end

url = ENV.fetch("DATABASE_URL")
admin_url = ENV.fetch("ADMIN_URL")

def probe(label, url, **options)
  PG.connect(url) do |pg|
    db = Qsql.connect(pg, **options)
    status = -> { [pg.status, pg.transaction_status, pg.finished?] }
    puts "#{label}: #{yield(pg, db).inspect}; status=#{status.call.inspect}"
  rescue StandardError => e
    puts "#{label}: #{e.class}: #{e.message.lines.first.strip}; cause=#{e.cause.class}; status=#{status.call.inspect}"
  end
end

PG.connect(url) { |pg| Qsql.boot!(Qsql.connect(pg)) }

probe("named Describe and same frontend after RECONNECT", url) do |pg, db|
  before = pg.exec("SELECT pg_backend_pid()").getvalue(0, 0)
  raise "invalid result before reconnect" unless EdgeQueries::Later.call(db, n: 1) == 8
  PG.connect(admin_url) { |admin| admin.exec("RECONNECT qsql_dev").clear }
  description = pg.describe_prepared(EdgeQueries::Later.pg_name)
  after = pg.exec("SELECT pg_backend_pid()").getvalue(0, 0)
  raise "server did not change" if before == after
  raise "wrong Describe metadata" unless [description.paramtype(0), description.ftype(0)] == [23, 23]
  raise "invalid result after reconnect" unless EdgeQueries::Later.call(db, n: 2) == 9
  [before, after, description.paramtype(0), description.ftype(0)]
end

%w[DEALLOCATE\ ALL DISCARD\ ALL].each do |sql|
  probe("#{sql} without clearing qsql cache", url) do |pg, db|
    EdgeQueries::Later.call(db, n: 1)
    pg.exec(sql).clear
    EdgeQueries::Later.call(db, n: 2)
  end
  probe("#{sql} with coordinated qsql clear", url) do |pg, db|
    EdgeQueries::Later.call(db, n: 1)
    pg.exec(sql).clear
    db.clear_statement_cache!
    EdgeQueries::Later.call(db, n: 2)
  end
end

probe("cache-only clear then duplicate Parse", url) do |_pg, db|
  EdgeQueries::Later.call(db, n: 1)
  db.clear_statement_cache!
  EdgeQueries::Later.call(db, n: 2)
end

probe("old-driver emulation (disable protocol Close), then reuse evicted name", url, max_prepared: 1) do |pg, db|
  pg.define_singleton_method(:respond_to?) { |name, *rest| name != :close_prepared && super(name, *rest) }
  EdgeQueries::Later.call(db, n: 1)
  EdgeQueries::Third.call(db, n: 1)
  EdgeQueries::Later.call(db, n: 2)
end

5.times do |i|
  probe("SQL error then later first-use Parse (run #{i + 1})", url) do |_pg, db|
    EdgeQueries::Divide.call(db, n: 2) if i.even?
    futures = []
    begin
      db.pipeline do |p|
        futures << p.call(EdgeQueries::Divide, n: 0)
        futures << p.call(EdgeQueries::Later, n: 1)
      end
    rescue Qsql::PipelineError => e
      puts "  prior pipeline: #{e.cause.class}; later future=#{futures.last.error.class}; local=#{db.prepared.inspect}"
    end
    EdgeQueries::Later.call(db, n: 2)
  end
end

probe("two Sync boundaries sent before reading", url) do |pg, _db|
  pg.enter_pipeline_mode
  pg.send_prepare("edge_a", "SELECT $1::int + 2")
  pg.send_query_prepared("edge_a", [3])
  pg.pipeline_sync
  pg.send_prepare("edge_b", "SELECT $1::int + 3")
  pg.send_query_prepared("edge_b", [4])
  pg.send_query_prepared("edge_a", [5])
  pg.pipeline_sync
  responses = []
  loop do
    next unless (res = pg.get_result)
    res.check
    responses << (res.result_status == PG::PGRES_TUPLES_OK ? res.getvalue(0, 0) : PG::Result.res_status(res.result_status))
    res.clear
    break if responses.count("PGRES_PIPELINE_SYNC") == 2
  end
  pg.exit_pipeline_mode
  expected = %w[PGRES_COMMAND_OK 5 PGRES_PIPELINE_SYNC PGRES_COMMAND_OK 7 7 PGRES_PIPELINE_SYNC]
  raise "unexpected pipeline order" unless responses == expected
  responses
end

probe("remove a physical statement by internal name while pinned", url) do |pg, db|
  pg.exec("BEGIN").clear
  EdgeQueries::Later.call(db, n: 1)
  name = pg.exec_params("SELECT name FROM pg_prepared_statements WHERE statement = $1", [EdgeQueries::Later.sql]).getvalue(0, 0)
  raise "not a PgBouncer statement" unless name.start_with?("PGBOUNCER_")
  pg.exec("DEALLOCATE #{pg.quote_ident(name)}").clear
  begin
    pg.exec_prepared(EdgeQueries::Later.pg_name, [2]).clear
  rescue PG::Error => error
    puts "  stale physical plan: #{error.class}, SQLSTATE=#{error.result.error_field(PG::Result::PG_DIAG_SQLSTATE)}"
  end
  pg.exec("ROLLBACK").clear
  PG.connect(admin_url) { |admin| admin.exec("RECONNECT qsql_dev").clear }
  EdgeQueries::Later.call(db, n: 2)
end
