# frozen_string_literal: true

module QsqlTopicListPhase3
  module PreparedWorkload
    private

    def audit_boot
      describes = []
      native_compile_ns = 0
      load_queries_ns = 0
      describe_probe = Module.new do
        define_method(:describe) do |sql|
          describes << sql[/\A\/\* (.*?) \*\//, 1]
          super(sql)
        end
      end
      compile_probe = Module.new do
        define_method(:compile!) do |db|
          return super(db) if compiled? || name_for_boot_audit.start_with?("Phase2::")

          start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
          result = super(db)
          native_compile_ns += Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - start
          result
        end

        def name_for_boot_audit = query.name
      end
      load_probe = Module.new do
        define_method(:load_queries!) do
          start = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)
          super()
          load_queries_ns += Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - start
        end
      end
      Qsql::DB.prepend(describe_probe)
      Qsql::Statement.prepend(compile_probe)
      TopicListData.singleton_class.prepend(load_probe)
      started = @bench.clock
      QsqlTopicListPhase3.boot!
      elapsed = @bench.clock - started
      latest = TopicListData::TopicsQueries::Latest.known_statements.select(&:compiled?).map(&:label).sort
      native_describes = describes.reject { |label| label&.start_with?("Phase2::") }
      raise "Unattributed boot describe" if native_describes.any?(&:nil?)
      raise "Latest compile/describe counts disagree" unless native_describes.grep(/\ATopicListData::TopicsQueries::Latest(?:\[|\z)/).sort == latest

      write_json("boot-preparing.json", latest_compiled: latest, native_describes:, all_describes: describes.size,
        load_queries_ns:, native_compile_ns:, native_data_layer_ns: load_queries_ns + native_compile_ns, harness_boot_ns: elapsed)
    ensure
      [describe_probe, compile_probe, load_probe].each { |probe| detach(probe) }
    end

    def prepared_workload
      pool = ActiveRecord::Base.connection_pool
      pg = pool.with_connection(&:raw_connection)
      begin
        backend = pg.backend_pid
        initial_catalog = named_catalog(pg)
        raise "Request connection was not fresh" unless initial_catalog.empty?

        prepares = []
        closes = []
        scope = "initial-parity"
        verify_cap = lambda do
          db = pg.instance_variable_get(:@q_db)
          count = named_catalog(pg).size
          if db.respond_to?(:max_prepared) && count > db.max_prepared
            raise "PostgreSQL has #{count} named statements; qsql cap is #{db.max_prepared}"
          end
          count
        end
        # Check the live server after every successful named Parse; any increase
        # in the number of resident names must pass through this call.
        driver = Module.new do
          define_method(:prepare) do |name, sql, *args|
            result = super(name, sql, *args)
            unless name.empty?
              prepares << { name:, label: sql[/\A\/\* (.*?) \*\//, 1], scope:, resident: verify_cap.call }
            end
            result
          end
          if pg.respond_to?(:close_prepared)
            define_method(:close_prepared) do |name|
              result = super(name)
              closes << { name:, scope: }
              result
            end
          end
        end
        connection_check = Module.new do
          define_method(:exec) do |*args|
            if TopicListData.db.equal?(self) && (!self.pg.equal?(pg) || self.pg.backend_pid != backend)
              raise "Expected request backend #{backend}, got #{self.pg.backend_pid}"
            end
            super(*args)
          rescue StandardError => error
            warn "Preparation audit: #{error.class}: #{error.message}"
            raise
          end
        end
        pg.singleton_class.prepend(driver)
        Qsql::DB.prepend(connection_check)
        parity("parity", USERS)
        scope = "mute-pin-acl"
        perturbations = prepared_perturbations
        scope = "regressions"
        regressions = REGRESSIONS.to_h { |mode| [mode, regression_case(mode, prefix: "#{mode}-")] }
        scope = "restored-parity"
        parity("parity-after", USERS)
        final_db = QsqlTopicListPhase3.leased_db(prepare: true)
        names_after = named_catalog(pg)
        raise "Final catalog was not on the request connection" unless final_db.pg.equal?(pg) && pg.backend_pid == backend
        pool.release_connection
        if final_db.respond_to?(:prepared) && final_db.prepared.sort != names_after
          raise "qsql's LRU differs from the PostgreSQL catalog"
        end
        write_json("prepared-workload.json", passed: true, backend_pid: backend, libpq: PG.library_version,
          protocol_close: pg.respond_to?(:close_prepared), max_prepared: final_db.respond_to?(:max_prepared) ? final_db.max_prepared : nil,
          catalog_before: initial_catalog, catalog_after: names_after, peak_resident: prepares.map { |row| row.fetch(:resident) }.max,
          distinct_named: prepares.map { |row| row.fetch(:name) }.uniq.size, prepares: prepares.size,
          closes: closes.size, perturbations:, regressions:,
          latest_compiled_after: TopicListData::TopicsQueries::Latest.known_statements.select(&:compiled?).map(&:label).sort)
        artifact("prepared-events.jsonl") { |file| prepares.each { |event| jsonl(file, event) } }
        artifact("closed-events.jsonl") { |file| closes.each { |event| jsonl(file, event) } }
      ensure
        detach(driver)
        detach(connection_check)
      end
    end

    def named_catalog(pg)
      pg.exec("SELECT name FROM pg_prepared_statements ORDER BY name") { |result| result.column_values(0) }
    end

    def prepared_perturbations
      member = User.find_by!(username: USERS.first)
      initial = USERS.to_h { |username| [username, regression_capture("perturb-initial-#{username}", native: true, username:)] }
      member_pages = initial.fetch(member.username).fetch("ar").values
      member_ids = member_pages.flat_map { |row| row.fetch(:ids) }
      public_categories = Category.where(read_restricted: false).select(:id)
      category_id = Topic.where(id: member_ids, category_id: public_categories).group(:category_id).count.max_by(&:last).first
      tag_id = TopicTag.where(topic_id: member_ids).group(:tag_id).count.max_by(&:last).first
      pin = Topic.where(id: member_pages.first.fetch(:ids), pinned_globally: true).where.not(pinned_at: nil).order(pinned_at: :desc).first!
      category_rows = CategoryUser.where(user_id: member.id, category_id:)
      single_tag_topic = TopicTag.where(topic_id: member_pages.first.fetch(:ids).first(25))
        .group(:topic_id).having("count(*) = 1").pluck(:topic_id).find { |id| !Topic.find(id).pinned_globally? }
      only_muted_tag_id = TopicTag.find_by!(topic_id: single_tag_topic).tag_id
      pin_rows = TopicUser.where(user_id: member.id, topic_id: pin.id)
      group_rows = GroupUser.where(user_id: member.id, group_id: CategoryGroup.where(category_id: @restricted_ids).select(:group_id))
      cases = [
        prepared_perturbation("mute-category", category_rows, initial) do
          put_viewer_row(category_rows, { category_id:, user_id: member.id }, { notification_level: 0 })
        end,
      ]
      { "always" => tag_id, "only_muted" => only_muted_tag_id }.each do |policy, target_tag_id|
        tag_rows = TagUser.where(user_id: member.id, tag_id: target_tag_id)
        setting = Module.new { define_method(:remove_muted_tags_from_latest) { policy } }
        SiteSetting.singleton_class.prepend(setting)
        cases << prepared_perturbation("mute-tag-#{policy}", tag_rows, initial) do
          now = Time.current
          put_viewer_row(tag_rows, { tag_id: target_tag_id, user_id: member.id, created_at: now, updated_at: now }, { notification_level: 0 })
        end
      ensure
        detach(setting)
      end
      cases << prepared_perturbation("clear-pin", pin_rows, initial) do
        put_viewer_row(pin_rows, { topic_id: pin.id, user_id: member.id }, { cleared_pinned_at: pin.pinned_at + 1.second })
      end
      cases << prepared_perturbation("remove-acl", group_rows, initial) { group_rows.delete_all }
      cases
    end

    def prepared_perturbation(name, scope, initial)
      before = scope.reorder(:id).map(&:attributes)
      rows = nil
      ActiveRecord::Base.transaction do
        yield
        raise "#{name}: fixture did not change" if scope.reorder(:id).map(&:attributes) == before
        rows = USERS.to_h { |username| [username, regression_capture("#{name}-#{username}", native: true, username:)] }
        raise "#{name}: request left the perturbation transaction" unless ActiveRecord::Base.lease_connection.transaction_open?
        raise ActiveRecord::Rollback
      end
      raise "#{name}: fixture did not roll back" unless scope.reorder(:id).map(&:attributes) == before
      member = USERS.first
      changed = hashes(rows.fetch(member)) != hashes(initial.fetch(member))
      raise "#{name}: member saw no response change" unless changed
      if name == "remove-acl"
        ids = rows.fetch(member).fetch("ar").values.flat_map { |row| row.fetch(:ids) }
        raise "Restricted topics leaked after group removal" if Topic.where(id: ids, category_id: @restricted_ids).exists?
      end
      restored = regression_capture("#{name}-restored", native: true)
      raise "#{name}: member response did not restore" unless hashes(restored) == hashes(initial.fetch(member))
      { name:, database_restored: true, response_restored: true, member_bytes_changed: changed, responses: rows }
    end

    def put_viewer_row(scope, keys, values)
      if scope.exists?
        scope.update_all(values)
      else
        id = (-30..-2).find { |candidate| !scope.klass.exists?(candidate) } || raise("No unused fixture row ID")
        scope.insert_all!([keys.merge(values).merge(id:)])
      end
    end
  end
end
