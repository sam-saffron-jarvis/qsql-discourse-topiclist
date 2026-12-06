# frozen_string_literal: true

# Only the proof normalizes the one cache caller moved by the qsql port. Keep
# the physical caller and hash the actual Redis key arguments, never values.
module Phase2RedisProof
  module Recorder
    def redis_record(commands, pipelined, &operation)
      trace = Thread.current[QsqlTopicListMeasure::REDIS_TRACE]
      before = trace&.length
      super
    ensure
      if trace && trace.length > before
        event = trace.last
        event[:source] = event.fetch(:caller).find do |frame|
          frame[:file] != "plugins/discourse-qsql-bench/phase2/redis_proof.rb" &&
            !QsqlTopicListMeasure::REDIS_WRAPPERS.include?(frame[:file])
        end
        event[:read_key_fingerprints] = commands.map do |command|
          case command.first.to_s.upcase
          when "GET", "MGET", "EXISTS", "LLEN"
            Digest::SHA256.hexdigest(JSON.generate(command.drop(1)))
          end
        end
      end
    end
  end

  module Compare
    private

    def redis_counts(events)
      counts = Hash.new(0)
      events.each do |event|
        source = event[:source]
        if source && source[:file] == "plugins/discourse-qsql-bench/phase2/plugin_data.rb" &&
           source[:method] == "Phase2::PluginData::FlagCache#all_flags"
          source = { file: "lib/post_action_type_view.rb", line: 22, method: "PostActionTypeView#all_flags" }
        end
        event[:commands].each_with_index do |command, index|
          counts[[command, source, event.fetch(:read_key_fingerprints)[index]]] += 1
        end
      end
      counts
    end

    def redis_summary(rows)
      comparisons = rows.group_by { |row| row.values_at(:username, :page, :repeat) }.flat_map do |(username, page, repeat), variants|
        variants = variants.to_h { |row| [row.fetch(:variant), row] }
        baseline = variants.fetch("ar").fetch(:commands)
        (QsqlTopicListMeasure::VARIANTS.keys - ["ar"]).map do |variant|
          current = variants.fetch(variant).fetch(:commands)
          differences = (baseline.keys | current.keys).filter_map do |key|
            command, source, fingerprint = key
            a = baseline[key]
            b = current[key]
            { command: command, source: source, read_key_fingerprint: fingerprint, ar_count: a, qsql_count: b } if a != b
          end
          { username: username, page: page, repeat: repeat, variant: variant, differences: differences,
            equal: differences.empty? && baseline.any? && current.any? && baseline.keys.none? { |_, source| source.nil? } }
        end
      end
      passed = comparisons.all? { |row| row[:equal] }
      write_json(
        "redis-summary.json",
        passed: passed,
        accounting: "Request-fiber command multisets keyed by command, call site, and SHA256 of actual read key arguments. Normalizes only Phase2::PluginData::FlagCache#all_flags to the stock PostActionTypeView#all_flags site; its actual caller remains in raw events. No command values or raw Redis keys recorded. Ordering and pipelining are not part of equality.",
        by_user: by_user(rows) do |requests|
          totals = Hash.new(0)
          requests.each { |row| row.fetch(:commands).each { |key, count| totals[key] += count } }
          { requests: requests.size, redis_ns: distribution(requests.map { |row| row.fetch(:redis_ns) }),
            commands: totals.map do |(command, source, key), count|
              { command: command, source: source, read_key_fingerprint: key, count: count }
            end }
        end,
        comparisons: comparisons,
      )
      passed
    end
  end
end

QsqlTopicListMeasure.singleton_class.prepend(Phase2RedisProof::Recorder)
QsqlTopicListMeasure::Run.prepend(Phase2RedisProof::Compare)
