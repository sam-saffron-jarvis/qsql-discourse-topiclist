# frozen_string_literal: true

require "json"

module QsqlTopicListPhase3
  module Experiments
    private

    def experiments
      renderer_alternatives
      switch_cost
    end

    def renderer_alternatives
      payloads = []
      hook = Module.new do
        define_method(:as_json) do
          result = super()
          payloads << result
          result
        end
      end
      TopicListData::Renderer.prepend(hook)
      @pages.each_value do |path|
        response = request(USERS.first, path, "native-prepared", capture: true)
        assert_page!(USERS.first, path, response)
        raise "Captured renderer payload does not match its response" unless MultiJson.dump(payloads.last) == response.body
      end
      detach(hook)
      candidates = {
        multi_json: ->(value) { MultiJson.dump(value) },
        oj_compat: ->(value) { Oj.dump(value, mode: :compat) },
        string_writer: ->(value) do
          writer = Oj::StringWriter.new(mode: :compat)
          writer.push_object
          value.each { |key, child| writer.push_value(child, key.to_s) }
          writer.pop
          writer.to_s
        end,
        rails_json: ->(value) { ActiveSupport::JSON.encode(value) },
        ruby_json: ->(value) { JSON.generate(value) },
      }
      reference = payloads.map { |value| MultiJson.dump(value) }
      parity = candidates.transform_values do |candidate|
        payloads.zip(reference).map do |value, expected|
          actual = candidate.call(value)
          { equal: actual == expected, expected_bytes: expected.bytesize, actual_bytes: actual.bytesize }
        end
      end
      timed = rotated_samples(candidates, 300) do |encode|
        payloads.each { |value| encode.call(value) }
      end
      write_json("renderer-alternatives.json", parity:, seconds_for_300_pairs: timed,
                 note: "Same native ordered field hashes captured from both real Rack responses; two pages per encode block iteration. Only encoding is timed here.")
    ensure
      detach(hook) if hook && hook.instance_methods(false).any?
    end

    def switch_cost
      endpoint = Class.new { def call(_env); end }
      switched = Class.new(endpoint) { prepend RequestSwitch }.new
      control = endpoint.new
      env = {
        "REQUEST_METHOD" => "GET", "PATH_INFO" => "/latest.json", "QUERY_STRING" => "",
        "REMOTE_ADDR" => "127.0.0.1", "HTTP_X_REQUESTED_WITH" => "XMLHttpRequest",
      }.freeze
      native = env.merge("HTTP_X_QSQL_BENCH" => "native-prepared").freeze
      candidates = {
        control: -> { control.call(env) },
        no_header: -> { switched.call(env) },
        native_header: -> { switched.call(native) },
      }
      count = 100_000
      runs = rotated_samples(candidates, count, &:call)
      write_json("switch-cost.json", calls_per_sample: count, seconds_per_sample: runs,
                 median_ns_per_call: runs.transform_values { |samples| median(samples) * 1e9 / count })
    ensure
      ActiveRecord::Base.connection_pool.release_connection
    end

    def rotated_samples(candidates, iterations)
      candidates.each_value { |candidate| 50.times { yield(candidate) } }
      samples = candidates.keys.index_with { [] }
      9.times do |round|
        candidates.to_a.rotate(round).each do |name, candidate|
          began = @bench.clock
          iterations.times { yield(candidate) }
          samples.fetch(name) << (@bench.clock - began) / 1e9
        end
      end
      samples
    end
  end
end
