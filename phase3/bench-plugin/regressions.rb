# frozen_string_literal: true

module QsqlTopicListPhase3
  module Regressions
    ARMS = %w[ar native-prepared native-unprepared].freeze
    Plugin = Struct.new(:name) do
      def enabled? = true
    end

    private

    def regression
      write_json("regression.json", passed: true, **regression_case(@mode))
    end

    def regression_case(mode, prefix: "")
      initial = regression_capture("#{prefix}initial", native: true)
      first = initial.fetch("ar").values.first.fetch(:ids).first
      evidence =
        case mode
        when "regression-ties"
          tied_bumps(initial, prefix:)
        when "regression-hook"
          with_regression_modifier("qsql-regression-filter", :topic_query_create_list_topics,
            ->(relation, *_) { relation.where.not(topics: { id: first }) }) do
            rows = regression_capture("#{prefix}legacy-filter", native: false)
            raise "Legacy filter did not exclude the fixture topic" if rows.fetch("ar").values.any? { |row| row[:ids].include?(first) }
            { excluded_topic_id: first, responses: rows }
          end
        when "regression-shape"
          with_regression_modifier("qsql-regression-op-likes", :serialize_topic_op_likes_data,
            ->(*) { true }) do
            rows = regression_capture("#{prefix}op-likes", native: false)
            unless rows.fetch("ar").values.all? { |row| row.fetch(:op_likes_fields) }
              raise "OP-like shape did not reach the legacy serializer"
            end
            { responses: rows }
          end
        end
      { initial:, **evidence }
    end

    def tied_bumps(initial, prefix:)
      # Same perturbation as verify3: tie the first 42 existing topic IDs by
      # assigning the maximum bumped_at across the two original pages.
      ids = initial.fetch("ar").values.flat_map { |row| row.fetch(:ids) }.first(42)
      scope = Topic.where(id: ids)
      persisted = scope.reorder(:id)
      before = persisted.pluck(:id, :bumped_at)
      raise "Expected 42 fixture topics" unless before.size == 42

      rows = nil
      timestamp = scope.maximum(:bumped_at)
      Topic.transaction do
        scope.update_all(bumped_at: timestamp)
        rows = regression_capture("#{prefix}equal-bumps", native: true)
        p1, p2 = rows.fetch("ar").values
        raise "Ties did not straddle the page boundary" unless p1[:bumps].last == p2[:bumps].first
        raise ActiveRecord::Rollback
      end
      raise "Tie perturbation did not roll back" unless persisted.pluck(:id, :bumped_at) == before
      restored = regression_capture("#{prefix}restored", native: true)
      raise "Restored response hashes differ" unless hashes(restored) == hashes(initial)

      { tied_topic_ids: ids, tied_bumped_at: timestamp, restored: true, responses: rows }
    end

    def hashes(rows)
      rows.transform_values { |pages| pages.transform_values { |row| row.fetch(:sha256) } }
    end

    def with_regression_modifier(name, hook, modifier)
      output = StringIO.new
      logger = ActiveSupport::Logger.new(output)
      Rails.logger.broadcast_to(logger)
      plugin = Plugin.new(name)
      registrations = DiscoursePluginRegistry.register_modifier(plugin, hook, &modifier)
      evidence = yield
      lines = output.string.lines.grep(/Native Latest falling back to Active Record: #{name} \(#{hook}\)/)
      raise "Expected exactly one fallback log for #{name}/#{hook}: #{lines.size}" unless lines.one?
      evidence.merge(fallback_log: lines.first.strip)
    ensure
      if registrations
        # Production does not expose unregister_modifier. Remove only our own
        # process-local registration from the array returned by register_modifier.
        registrations.delete([plugin, modifier])
        TopicListData::Compatibility.modifier_changed!(hook)
      end
      Rails.logger.stop_broadcasting_to(logger)
    end

    def regression_capture(label, native:, username: USERS.first)
      Dir.mkdir(File.join(@output, label), 0o700)
      auth = Module.new do
        def lookup(...)
          Thread.current[:qsql_regression_trace][:native_auth] += 1
          super
        end
      end
      TopicListData::Auth::CookieToken.singleton_class.prepend(auth)
      qsql = ActiveSupport::Notifications.subscribe("sql.qsql") do |_event|
        if trace = Thread.current[:qsql_regression_trace]
          trace[:qsql] += 1
        end
      end
      sql = ActiveSupport::Notifications.subscribe("sql.active_record") do
        if trace = Thread.current[:qsql_regression_trace]
          trace[:ar] += 1
        end
      end

      original = {}
      ARMS.to_h do |arm|
        pages = @pages.to_h do |page, path|
          active = native && arm != "ar"
          trace = { native_auth: 0, qsql: 0, ar: 0 }
          begin
            Thread.current[:qsql_regression_trace] = trace
            response = request(username, path, arm, capture: true)
          ensure
            Thread.current[:qsql_regression_trace] = nil
          end
          file = "#{label}/#{page}-#{arm}.json"
          artifact(file) { |out| out.write(response.body) }
          assert_page!(username, path, response)
          expected_path = active ? trace[:native_auth].positive? && trace[:qsql].positive? && trace[:ar].zero? : trace[:native_auth].zero? && trace[:qsql].zero? && trace[:ar].positive?
          raise "#{label}/#{page}/#{arm} took the wrong request path: #{trace}" unless expected_path
          original[page] = response.body if arm == "ar"
          raise "#{label}/#{page}/#{arm} differs from AR bytes" unless original.fetch(page) == response.body

          topics = JSON.parse(response.body).fetch("topic_list").fetch("topics")
          ids = topics.map { |topic| topic.fetch("id") }
          raise "#{label}/#{page}/#{arm} has missing/duplicate IDs" unless ids.uniq.size == @bench::PAGE_SIZE && ids.size == @bench::PAGE_SIZE
          op_likes_fields = topics.all? { |topic| %w[first_post_id op_can_like op_liked].all? { |key| topic.key?(key) } }
          [page, { file:, status: response.status, sha256: Digest::SHA256.hexdigest(response.body), ids:,
                   bumps: topics.map { |topic| topic.fetch("bumped_at") }, op_likes_fields:, trace: }]
        end
        overlap = pages.values.map { |row| row.fetch(:ids) }.reduce(:&)
        raise "#{label}/#{arm} pages overlap: #{overlap.inspect}" if overlap.any?
        [arm, pages]
      end
    ensure
      ActiveSupport::Notifications.unsubscribe(sql) if sql
      ActiveSupport::Notifications.unsubscribe(qsql) if qsql
      detach(auth)
    end
  end
end
