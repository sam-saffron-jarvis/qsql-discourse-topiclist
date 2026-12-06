# Diagnostic only: no assertions changed. Use a fresh frontend and backend pool per test.
module IsolateTestConnections
  def run
    old = Object.const_get(:DB)
    old.pg.finish unless old.pg.finished?
    PG.connect(host: "127.0.0.1", port: 6437, user: "agent", dbname: "pgbouncer", options: "", sslmode: "disable") do |admin|
      admin.exec("RECONNECT qsql_dev").clear
    end
    pg = PG.connect(ENV.fetch("DATABASE_URL"))
    Object.send(:remove_const, :DB)
    Object.const_set(:DB, Qsql.connect(pg))
    pg.exec("SET client_min_messages = warning").clear
    super
  end
end
QsqlTest.prepend(IsolateTestConnections)
QsqlRailsTest.prepend(IsolateTestConnections) if defined?(QsqlRailsTest)
