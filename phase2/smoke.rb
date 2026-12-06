# frozen_string_literal: true
require_relative "adapter"
require_relative "../bench"
Phase2.boot!
return if ARGV.include?("boot")
QsqlTopicListBench::PhysicalPG.install
client = QsqlTopicListBench::RackClient.new(Discourse.base_url, username: ARGV.first || "qsql_viewer")
client.login!
paths = ["/latest.json", "/latest.json?page=1"]
paths.each do |path|
  ar = client.call(path, capture: true)
  client.assert_page!(ar, path)
  mode = "prepared"
  trace = { ar: [], pg: [], pending: {} }
  QsqlTopicListBench.sql_trace = trace
  qs = client.call(path, capture: true, variant: mode)
  QsqlTopicListBench.sql_trace = nil
  puts "#{path} #{qs.status}: equal=#{ar.body == qs.body}; PG=#{trace[:pg].size}"
  non_qsql = trace[:pg].reject { |e| e[:thread] != Thread.current.object_id || (e[:sql] || Phase2.prepared_sql(e[:statement_name]))&.start_with?("/* Phase2::") }
  puts "Stray queries: #{non_qsql.length}"
  non_qsql.first(12).each do |e|
    next if e[:thread] != Thread.current.object_id
    sql = e[:sql] || Phase2.prepared_sql(e[:statement_name]); next if sql&.start_with?("/* Phase2::")
    sql = sql&.gsub(/((?:prev_)?auth_token\"? = )'[^']*'/i, "\\1'[redacted]'")
    puts "NOT QSQL: #{sql.to_s[0, 450]} #{e[:caller]}"
  end
  p1 = File.join(__dir__, 'ar' + (path.include?('?') ? '2' : '1') + '.json')
  p2 = File.join(__dir__, 'qs' + (path.include?('?') ? '2' : '1') + '.json')
  File.binwrite(p1, ar.body)
  File.binwrite(p2, qs.body)
  if qs.status != 200
    puts JSON.parse(qs.body).transform_values { |x| x.is_a?(Array) ? x.map { |m| m.to_s[0, 300] } : x }
    raise "qsql not 200"
  end
end
