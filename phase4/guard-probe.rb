# frozen_string_literal: true

module Phase4GuardProbe
  extend Qsql::Queries
  Rotate = one("UPDATE qsql_guard_probe SET n = n + 1 RETURNING n")
end

Qsql.with do |db|
  db.pg.exec("CREATE TEMP TABLE qsql_guard_probe (n int); INSERT INTO qsql_guard_probe VALUES (0)").clear
  ActiveRecord::Base.connected_to(role: ActiveRecord.writing_role, prevent_writes: true) do
    puts "qsql one UPDATE RETURNING with logical write prevention: #{Phase4GuardProbe::Rotate.call(db).n}"
    begin
      db.check_write!(Phase4GuardProbe::Rotate)
      abort "expected policy to block the second UPDATE"
    rescue ActiveRecord::ReadOnlyError => error
      puts "explicit qsql write policy: #{error.class}"
    end
  end
ensure
  db.pg.exec("DROP TABLE IF EXISTS pg_temp.qsql_guard_probe").clear
end
