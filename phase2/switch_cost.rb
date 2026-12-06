# frozen_string_literal: true

require_relative "adapter"
require "json"

Phase2.boot!
class EmptyRackEndpoint
  def call(_env)
    nil
  end
end

class SwitchOnlyEndpoint < EmptyRackEndpoint
  prepend Phase2::RequestSwitch
end

plain = EmptyRackEndpoint.new
switched = SwitchOnlyEndpoint.new
base = {
  "REQUEST_METHOD" => "GET", "PATH_INFO" => "/latest.json", "QUERY_STRING" => "",
  "REMOTE_ADDR" => "127.0.0.1", "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
}.freeze
prepared = base.merge("HTTP_X_QSQL_BENCH" => "prepared").freeze
methods = [[:control, plain, base], [:no_header, switched, base], [:header, switched, prepared]]
count = 500_000
work = ->(n, endpoint, env) { n.times { endpoint.call(env) } }
methods.each { |_, endpoint, env| work.call(50_000, endpoint, env) }
rounds = 9.times.map do |index|
  methods.rotate(index % methods.size).to_h do |mode, endpoint, env|
    started = Phase2.monotonic_ns
    work.call(count, endpoint, env)
    [mode, (Phase2.monotonic_ns - started).to_f / count]
  end
end
medians = methods.to_h do |mode, *_|
  [mode, rounds.map { |row| row.fetch(mode) }.sort[rounds.size / 2]]
end
puts JSON.pretty_generate(calls_per_mode_per_round: count, rounds_ns_per_call: rounds, medians_ns_per_call: medians,
                          loadavg: File.read("/proc/loadavg").strip, cpu_max: File.read("/sys/fs/cgroup/cpu.max").strip)
