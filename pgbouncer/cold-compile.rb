# frozen_string_literal: true
require "qsql"

module ColdProbe
  extend Qsql::Queries
  Waiting = value("SELECT 1234 AS n")
  Pinned = value("SELECT 5678 AS n")
end

url = ENV.fetch("DATABASE_URL")
admin_url = ENV.fetch("ADMIN_URL")
clients = Array.new(3) { Qsql.connect(PG.connect(url)) }
a, b, waiting = clients
a.pg.exec("BEGIN").clear
b.pg.exec("BEGIN").clear
pid_a, pid_b = [a, b].map { |db| db.pg.exec("SELECT pg_backend_pid()").getvalue(0, 0) }
raise "expected two pinned backends" if pid_a == pid_b
thread_waiting = Thread.new { ColdProbe::Waiting.call(waiting) }
PG.connect(admin_url) do |admin|
  saw_wait = 100.times.any? do
    row = admin.exec("SHOW POOLS").find { |r| r["database"] == "qsql_dev" }
    row.fetch("cl_waiting").to_i == 1 || (sleep(0.01); false)
  end
  raise "third frontend did not wait for a server" unless saw_wait
end
thread_pinned = Thread.new { ColdProbe::Pinned.call(a) }
raise "pinned frontend did not block on compile lock" if thread_pinned.join(0.20)
puts "Client waiting for server: #{thread_waiting.backtrace.grep(/qsql\/(db|statement)\.rb/).first(3).join('; ')}"
puts "Client already holding server at PID #{pid_a}: #{thread_pinned.backtrace.grep(/qsql\/(db|statement)\.rb/).first(3).join('; ')}"
b.pg.exec("ROLLBACK").clear
puts "Released backend #{pid_b}; waiting result=#{thread_waiting.value}, pinned result=#{thread_pinned.value}"
a.pg.exec("ROLLBACK").clear
clients.each { |db| db.pg.finish }
