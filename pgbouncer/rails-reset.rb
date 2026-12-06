# frozen_string_literal: true
require "active_record"
require "qsql/rails"

module RailsResetProbe
  extend Qsql::Queries
  Add = value("SELECT :n::int + 1 AS n")
end

ActiveRecord::Base.establish_connection(url: ENV.fetch("DATABASE_URL"), prepared_statements: false)
adapter = ActiveRecord::Base.lease_connection
source = Qsql::Rails::Source.new
value = source.with { |db| RailsResetProbe::Add.call(db, n: 4) }
raw = adapter.raw_connection
identity = [raw.object_id, raw.backend_pid]
puts "Before reset: result=#{value} raw=#{identity.inspect} Rails prepares=#{adapter.prepared_statements.inspect}"
adapter.reset!
raise "adapter replaced the libpq connection" unless [adapter.raw_connection.object_id, adapter.raw_connection.backend_pid] == identity
begin
  source.with { |db| RailsResetProbe::Add.call(db, n: 5) }
  puts "First qsql bind after Rails reset succeeded"
rescue PG::Error => e
  puts "First qsql bind after Rails reset: #{e.class}: #{e.message.lines.first.strip}"
end
ActiveRecord::Base.connection_pool.disconnect!
