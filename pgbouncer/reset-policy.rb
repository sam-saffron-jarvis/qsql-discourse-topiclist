# frozen_string_literal: true
require "pg"
url = ENV.fetch("DATABASE_URL")
PG.connect(url) do |pg|
  pg.prepare("reset_probe", "SELECT $1::int * 3 AS reset_probe").clear
  a = pg.exec_prepared("reset_probe", [2]).getvalue(0, 0)
  b = pg.exec_prepared("reset_probe", [3]).getvalue(0, 0)
  names = pg.exec("SELECT name FROM pg_prepared_statements WHERE statement = 'SELECT $1::int * 3 AS reset_probe'").column_values(0)
  puts "prepared results #{[a, b].inspect}, next transaction sees physical names #{names.inspect}"
end
