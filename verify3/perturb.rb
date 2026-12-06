# frozen_string_literal: true

module Verify3
  module Perturbation
    NATIVE_ARMS = %i[ar native unprepared].freeze

    def perturb
      @member = User.find_by!(username: USERS.first)
      member_rows = @baseline.select { |r| r[:user] == USERS.first && r[:arm] == :ar }
      all_ids = member_rows.flat_map { |r| r[:topic_ids] }
      topics = Topic.where(id: all_ids)
      public_categories = Category.where(read_restricted: false).pluck(:id)
      category_id = topics.where(category_id: public_categories).group(:category_id).count.max_by(&:last).first
      tag_id = TopicTag.where(topic_id: all_ids).group(:tag_id).count.max_by(&:last).first
      pin = Topic.where(id: member_rows.first.fetch(:topic_ids), pinned_globally: true).where.not(pinned_at: nil).order(pinned_at: :desc).first!
      pin_user = TopicUser.find_by(user_id: @member.id, topic_id: pin.id)
      media_topic = topics.where.not(image_upload_id: nil).find { |t| TopicThumbnail.where(upload_id: t.image_upload_id).exists? }
      plans = []
      with_variant_capture do |variants|
        muted = CategoryUser.notification_levels.fetch(:muted)
        category_rows = CategoryUser.where(user_id: @member.id, category_id:)
        plans << db_case("mute-category", category_rows, { category_id:, notification_level: muted }, variants) do
          write_viewer_row(category_rows, { category_id:, user_id: @member.id }, { notification_level: muted })
        end
        tag_rows = TagUser.where(user_id: @member.id, tag_id:)
        plans << db_case("mute-tag", tag_rows, { tag_id:, notification_level: TagUser.notification_levels.fetch(:muted), policy: SiteSetting.remove_muted_tags_from_latest }, variants) do
          write_viewer_row(tag_rows, { tag_id:, user_id: @member.id }, { notification_level: TagUser.notification_levels.fetch(:muted) }, stamps: true)
        end
        with_setting(:remove_muted_tags_from_latest, "only_muted") do
          plans << db_case("mute-tag-only-muted", tag_rows, { tag_id:, mode: SiteSetting.remove_muted_tags_from_latest }, variants) do
            write_viewer_row(tag_rows, { tag_id:, user_id: @member.id }, { notification_level: TagUser.notification_levels.fetch(:muted) }, stamps: true)
          end
        end
        pin_rows = TopicUser.where(user_id: @member.id, topic_id: pin.id)
        plans << db_case("clear-global-pin", pin_rows, { topic_id: pin.id, old_pin: pin_user&.cleared_pinned_at }, variants) do
          write_viewer_row(pin_rows, { topic_id: pin.id, user_id: @member.id }, { cleared_pinned_at: pin.pinned_at + 1.second })
        end
        dismissed_id = member_rows.flat_map do |row|
          data = JSON.parse(File.binread(File.join(@dir, "initial", row.fetch(:file))))
          data.fetch("topic_list").fetch("topics").select { |t| t["unseen"] }.map { |t| t["id"] }
        end.first
        if dismissed_id
          dismissal_rows = DismissedTopicUser.where(user_id: @member.id, topic_id: dismissed_id)
          plans << db_case("dismiss-unseen-topic", dismissal_rows, { topic_id: dismissed_id }, variants) do
            dismissal_rows.insert_all!([{ id: spare_id(DismissedTopicUser), user_id: @member.id, topic_id: dismissed_id, created_at: Time.current }])
          end
        else
          plans << { case: "dismiss-unseen-topic", skipped: "fixture currently has no unseen topics" }
        end
        group_rows = GroupUser.where(user_id: @member.id, group_id: CategoryGroup.where(category_id: 11).select(:group_id))
        plans << db_case("remove-restricted-group", group_rows, { category_id: 11 }, variants) { group_rows.delete_all }
        if media_topic
          removed = TopicThumbnail.where(upload_id: media_topic.image_upload_id)
          events = []
          with_thumbnail_probe(media_topic.id, events) do
            plans << db_case("missing-thumbnails", removed, { topic_id: media_topic.id, upload_id: media_topic.image_upload_id }, variants) do
              removed.delete_all
            end
          end
          write("thumbnail-probe.json", events)
        end
      end
      plans << process_case("op-likes-modifier") do |run|
        with_modifier(:serialize_topic_op_likes_data) { |_value, *_| true }.call(run)
      end
      plans << process_case("legacy-list-modifier") do |run|
        with_modifier(:topic_query_create_list_topics) { |relation, *_| relation.where.not(topics: { id: pin.id }) }.call(run)
      end
      # Unsupported request-form guard. Do not send the AR presence request: it could
      # mutate real last-seen/visits off-thread and is deliberately excluded by the brief.
      presence = %i[native unprepared].map do |arm|
        r = request(:p1, arm, capture: true, strict: false, extra: { "HTTP_DISCOURSE_PRESENT" => "true" })
        { arm:, status: r[0], body: r[2] }
      end
      write("presence-guard.json", presence)
      write("perturbations.json", plans)
      restored = parity("restored", USERS, ARMS.keys, strict: true)
      restored_hashes = restored.map { |r| r.values_at(:user, :page, :arm, :sha256) }
      before_hashes = @baseline.map { |r| r.values_at(:user, :page, :arm, :sha256) }
      write("restored-proof.json", { original_response_hashes_restored: restored_hashes == before_hashes,
        unchanged_persistent_settings: { remove_muted_tags_from_latest: SiteSetting.remove_muted_tags_from_latest },
        all_db_snapshots_restored: plans.reject { |p| p[:skipped] || p[:process_local] }.all? { |p| p[:database_restored] } })
      raise "restored bytes differ from initial bytes" unless restored_hashes == before_hashes
      write("prepared-after-perturbations.json", prepared_catalog)
    end

    def edge_cases
      @member = User.find_by!(username: USERS.first)
      member = @baseline.select { |r| r[:user] == USERS.first && r[:arm] == :ar }
      seen = member.flat_map { |row| row[:topic_ids] }
      listable = Topic.where(archetype: Archetype.default).where(visible: true)
      findings = []
      with_variant_capture do |variants|
        single = TopicTag.where(topic_id: seen).group(:topic_id).having("count(*) = 1").pluck(:topic_id).find do |id|
          !Topic.find(id).pinned_globally && seen.first(25).include?(id)
        end
        tag_id = TopicTag.find_by!(topic_id: single).tag_id
        only = TagUser.where(user_id: @member.id, tag_id:)
        with_setting(:remove_muted_tags_from_latest, "only_muted") do
          findings << db_case("effective-only-muted-tag", only, { tag_id:, topic_id: single }, variants) do
            write_viewer_row(only, { tag_id:, user_id: @member.id }, { notification_level: 0 }, stamps: true)
          end
        end
        # The input is legal but makes ORDER BY bumped_at alone insufficient.
        scope = Topic.where(id: seen.first(42))
        findings << db_case("equal-bump-timestamps", scope, { tied_topic_ids: scope.pluck(:id).sort }, variants) do
          scope.update_all(bumped_at: scope.maximum(:bumped_at))
        end
        users_scope = TopicUser.where(user_id: @member.id, topic_id: listable.select(:id))
        findings << db_case("all-topics-muted", users_scope, {}, variants) do
          ids = listable.pluck(:id)
          unset = ids - users_scope.pluck(:topic_id)
          users_scope.update_all(notification_level: 0)
          spare = (-600..-5).to_a - TopicUser.where(id: -600..-5).pluck(:id)
          TopicUser.insert_all!(unset.zip(spare).map { |topic_id, id| { id:, topic_id:, user_id: @member.id, notification_level: 0 } })
        end
      end
      # Use the real registration API. The ephemeral handle becomes disabled in
      # ensure; the process exits afterwards, so nothing is installed or persisted.
      plugin = Struct.new(:enabled?).new(true)
      pin_id = member.first.fetch(:topic_ids).first
      DiscoursePluginRegistry.register_modifier(plugin, :topic_query_create_list_topics) do |relation, *_|
        relation.where.not(topics: { id: pin_id })
      end
      begin
        rows = parity("registered-legacy-filter", [USERS.first], NATIVE_ARMS)
        findings << { case: "registered-legacy-filter", process_local: true, removed_topic_id: pin_id, results: case_results(rows) }
      ensure
        plugin[0] = false
      end
      write("edge-cases.json", findings)
      restored = parity("restored", USERS, ARMS.keys, strict: true)
      raise "Edge cases did not restore original bytes" unless restored.map { |r| r[:sha256] } == @baseline.map { |r| r[:sha256] }
      write("restored-proof.json", { original_response_hashes_restored: true, all_db_snapshots_restored: true })
    end

    def spare_id(model)
      (-30..-2).find { |id| !model.exists?(id:) } || raise("No unused verifier row ID")
    end

    def write_viewer_row(scope, keys, changes, stamps: false)
      if scope.exists?
        scope.update_all(changes)
      else
        dates = stamps ? { created_at: Time.current, updated_at: Time.current } : {}
        scope.insert_all!([keys.merge(changes).merge(dates).merge(id: spare_id(scope.klass))])
      end
    end

    def snapshot_rows(scope)
      ActiveRecord::Base.uncached { scope.reorder(:id).map(&:attributes) }
    end

    def db_case(name, scope, detail, variants)
      before = snapshot_rows(scope)
      variants.clear
      during = after = result = nil
      # No COMMIT, no callbacks, no sequence advancement (inserts use unused explicit
      # IDs). AR and native borrow the exact same PG transaction; not true of Phase 2.
      ActiveRecord::Base.uncached do
        ActiveRecord::Base.transaction(requires_new: true) do
          yield
          during = snapshot_rows(scope)
          raise "#{name}: no database perturbation took effect" if before == during
          result = parity(name, [USERS.first], NATIVE_ARMS)
          raise "#{name}: Rack released transaction" unless ActiveRecord::Base.connection_pool.active_connection? &&
            ActiveRecord::Base.lease_connection.transaction_open?
          raise ActiveRecord::Rollback
        end
      end
      after = snapshot_rows(scope)
      raise "#{name}: fixture rollback failed" if before != after
      proof = { case: name, details: detail, rows_before: before, rows_during: during, rows_after: after,
        database_restored: true, variants: variants.dup, results: case_results(result) }
      write("proof-#{name}.json", proof)
      proof
    end

    def process_case(name)
      result = nil
      yield -> { result = parity(name, [USERS.first], NATIVE_ARMS) }
      { case: name, process_local: true, results: case_results(result) }
    end

    def case_results(rows)
      rows.map do |r|
        baseline = @baseline.find { |b| b.values_at(:user, :page, :arm) == r.values_at(:user, :page, :arm) }
        r.slice(:page, :arm, :status, :byte_equal, :valid).merge(changed_from_initial: r[:sha256] != baseline[:sha256],
          removed_ids: baseline[:topic_ids] - r[:topic_ids], added_ids: r[:topic_ids] - baseline[:topic_ids])
      end
    end

    def with_variant_capture
      found = []
      hook = Module.new do
        define_method(:statement_and_binds) do |*args|
          statement, binds = super(*args)
          found << [statement.label, !!args.first.prepare?, binds.keys]
          [statement, binds]
        end
      end
      TopicListData::Topics.singleton_class.prepend(hook)
      yield found
    ensure
      hook.remove_method(:statement_and_binds)
    end

    def with_setting(name, value)
      hook = Module.new { define_method(name) { value } }
      SiteSetting.singleton_class.prepend(hook)
      yield
    ensure
      hook.remove_method(name)
    end

    def with_modifier(modifier, &override)
      lambda do |run|
        hook = Module.new do
          define_method(:apply_modifier) do |name, value, *args|
            previous = super(name, value, *args)
            name == modifier ? override.call(previous, *args) : previous
          end
        end
        DiscoursePluginRegistry.singleton_class.prepend(hook)
        run.call
      ensure
        hook.remove_method(:apply_modifier)
      end
    end

    def with_thumbnail_probe(topic_id, events)
      key = "generate_topic_thumbnail_enqueue_#{topic_id}_"
      owner = Thread.current
      redis_hook = Module.new do
        define_method(:set) do |name, value, **kwargs|
          return super(name, value, **kwargs) unless Thread.current.equal?(owner) && name.start_with?(key)
          events << { kind: :would_set, key: name, options: kwargs }
          true # Simulate success of only this exact topic's NX key; no Redis mutation.
        end
      end
      jobs_hook = Module.new do
        define_method(:enqueue) do |job, opts = {}|
          return super(job, opts) unless Thread.current.equal?(owner) && job == :generate_topic_thumbnails && opts[:topic_id] == topic_id
          events << { kind: :would_enqueue, job:, opts: opts.dup }
          nil # Do not persist a Sidekiq job for the artificial IO fault.
        end
      end
      DiscourseRedis.prepend(redis_hook)
      Jobs.singleton_class.prepend(jobs_hook)
      yield
    ensure
      redis_hook.remove_method(:set)
      jobs_hook.remove_method(:enqueue)
    end
  end
end
