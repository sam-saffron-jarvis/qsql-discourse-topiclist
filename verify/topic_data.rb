# frozen_string_literal: true

module Phase2
  module TopicData
    extend Qsql::Queries

    # Keep the ID/ordering pass narrow. Like prioritize_pinned_topics, only page
    # zero contains pins, and later pages discount at most one page of pins.
    LatestTopics = many <<~SQL
      WITH muted_tags AS (
        SELECT tag_id FROM tag_users
        WHERE :filter_muted_tags AND user_id = :viewer AND notification_level = :muted
      ), eligible AS (
        SELECT t.id, t.pinned_at, t.bumped_at,
               (t.pinned_globally AND t.pinned_at IS NOT NULL
                 AND (t.pinned_at > tu.cleared_pinned_at OR tu.cleared_pinned_at IS NULL)) AS pinned
        FROM topics t
        LEFT JOIN categories c ON c.id = t.category_id
        LEFT JOIN topic_users tu ON tu.topic_id = t.id AND tu.user_id = :viewer
        LEFT JOIN category_users cu ON cu.category_id = t.category_id AND cu.user_id = :viewer
        LEFT JOIN categories parent ON parent.id = c.parent_category_id
        LEFT JOIN category_users pu ON pu.category_id = parent.id AND pu.user_id = :viewer
        LEFT JOIN categories grandparent ON :three_levels AND grandparent.id = parent.parent_category_id
        LEFT JOIN category_users gu ON gu.category_id = grandparent.id AND gu.user_id = :viewer
        WHERE t.deleted_at IS NULL AND t.archetype <> :private_message
          AND (:all_categories OR c.id IS NULL OR NOT c.read_restricted OR EXISTS (
            SELECT 1 FROM category_groups cg
            WHERE cg.category_id = c.id AND (
              cg.group_id = :logged_in_group OR EXISTS (
                SELECT 1 FROM group_users membership JOIN groups g ON g.id = membership.group_id
                WHERE membership.user_id = :viewer AND g.id = cg.group_id
              )
            )
          ))
          AND (NOT :no_definitions OR COALESCE(c.topic_id, 0) <> t.id)
          AND (NOT :visible_only OR t.visible)
          AND (NOT :filter_topic_ids OR t.id = ANY(:topic_ids))
          AND (NOT :exclude_drafts OR t.category_id <> :drafts_category_id)
          AND COALESCE(tu.notification_level, :regular) > :muted
          AND (
            (COALESCE(cu.notification_level, :category_default) <> :muted AND NOT (
              c.parent_category_id IS NOT NULL AND cu.id IS NULL AND (
                COALESCE(pu.notification_level, :category_default) = :muted OR
                (:three_levels AND pu.id IS NULL AND
                  COALESCE(gu.notification_level, :category_default) = :muted)
              )
            )) OR tu.notification_level > :regular OR (:watch_precedence AND EXISTS (
              SELECT 1 FROM topic_tags tt JOIN tag_users tw ON tw.tag_id = tt.tag_id
              WHERE tt.topic_id = t.id AND tw.user_id = :viewer AND tw.notification_level >= :watching
            ))
          )
          AND (
            NOT EXISTS (SELECT 1 FROM muted_tags)
            OR COALESCE(cu.notification_level, :regular) >= :watching_category_threshold
            OR CASE WHEN :remove_any_muted_tag THEN NOT EXISTS (
              SELECT 1 FROM topic_tags tt JOIN muted_tags mt ON mt.tag_id = tt.tag_id
              WHERE tt.topic_id = t.id
            ) ELSE (
              NOT EXISTS (SELECT 1 FROM topic_tags tt WHERE tt.topic_id = t.id)
              OR EXISTS (
                SELECT 1 FROM topic_tags tt
                WHERE tt.topic_id = t.id AND tt.tag_id NOT IN (SELECT tag_id FROM muted_tags)
              )
            ) END
          )
      ), pins AS (
        SELECT id, pinned_at, bumped_at, pinned FROM eligible WHERE pinned
        ORDER BY pinned_at DESC LIMIT :per_page
      ), unpinned AS (
        SELECT id, pinned_at, bumped_at, pinned FROM eligible WHERE NOT pinned
        ORDER BY bumped_at DESC
        LIMIT (CASE WHEN :first_page THEN :per_page - (SELECT count(*) FROM pins) ELSE :per_page END)
        OFFSET GREATEST(:page_offset - (SELECT count(*) FROM pins), 0)
      ), page_topics AS (
        SELECT * FROM pins WHERE :first_page
        UNION ALL SELECT * FROM unpinned
      )
      SELECT t.*,
             CASE WHEN :include_votes THEN COALESCE((
               SELECT 1 FROM topic_voting_votes v WHERE v.user_id = :viewer AND v.topic_id = t.id
             ), 0) END AS current_user_voted
      FROM page_topics p JOIN topics t ON t.id = p.id
      ORDER BY p.pinned DESC,
               CASE WHEN p.pinned THEN p.pinned_at END DESC,
               CASE WHEN NOT p.pinned THEN p.bumped_at END DESC
    SQL

    TopicTags = many <<~SQL
      SELECT * FROM topic_tags WHERE topic_id = ANY(:ids)
    SQL

    Tags = many <<~SQL
      SELECT * FROM tags WHERE id = ANY(:ids)
    SQL

    Categories = many <<~SQL
      SELECT * FROM categories WHERE id = ANY(:ids)
        OR id IN (SELECT parent_category_id FROM categories WHERE id = ANY(:ids))
    SQL

    FirstPosts = many <<~SQL
      SELECT * FROM posts WHERE topic_id = ANY(:ids) AND post_number = 1 AND deleted_at IS NULL
    SQL

    Uploads = many <<~SQL
      SELECT * FROM uploads WHERE id = ANY(:ids)
    SQL

    Thumbnails = many <<~SQL
      SELECT * FROM topic_thumbnails WHERE upload_id = ANY(:ids)
    SQL

    OptimizedImages = many <<~SQL
      SELECT * FROM optimized_images WHERE id = ANY(:ids)
    SQL

    TopicUsers = many <<~SQL
      SELECT * FROM topic_users WHERE user_id = :viewer AND topic_id = ANY(:ids)
    SQL

    CategoryUsers = many <<~SQL
      SELECT * FROM category_users WHERE user_id = :viewer AND category_id = ANY(:ids)
    SQL

    DismissedTopics = column <<~SQL
      SELECT topic_id FROM dismissed_topic_users WHERE user_id = :viewer AND topic_id = ANY(:ids)
    SQL

    PosterUsers = many <<~SQL
      SELECT id, username, name, uploaded_avatar_id, primary_group_id, flair_group_id,
             admin, moderator, trust_level
      FROM users WHERE id = ANY(:ids)
    SQL

    PosterGroups = many <<~SQL
      SELECT id, name, flair_icon, flair_upload_id, flair_bg_color, flair_color
      FROM groups WHERE id = ANY(:ids)
    SQL

    GistSummaries = many <<~SQL
      SELECT * FROM ai_summaries WHERE target_id = ANY(:ids)
        AND target_type = :target_type AND summary_type = :summary_type
    SQL

    VoteCounts = many <<~SQL
      SELECT * FROM topic_voting_topic_vote_count WHERE topic_id = ANY(:ids)
    SQL

    VotableCategories = column <<~SQL
      SELECT category_id FROM topic_voting_category_settings
    SQL

    NestedTopics = many <<~SQL
      SELECT * FROM nested_topics WHERE topic_id = ANY(:ids)
    SQL

    # UserLookup methods that build poster/flair objects are unchanged; only its
    # record sources differ. Keep the same column projections as AR.
    class PosterLookup < UserLookup
      private

      def users
        @users ||= TopicData.records(PosterUsers, User, @user_ids.compact.uniq).index_by(&:id)
      end

      def groups
        @group_lookup ||=
          begin
            ids = users.values.flat_map { |user| [user.primary_group_id, user.flair_group_id] }
            groups = TopicData.records(PosterGroups, Group, ids.compact.uniq)
            uploads = TopicData.records(Uploads, Upload, groups.filter_map(&:flair_upload_id).uniq)
            uploads = uploads.index_by(&:id)
            groups.each { |group| Phase2.set(group, :flair_upload, uploads[group.flair_upload_id]) }
            groups.index_by(&:id)
          end
      end
    end

    module LatestQuery
      def list_latest
        return super unless Phase2.active?

        TopicData.check_scope!(@user, @options)
        Phase2.measure(:data) { TopicData.build_list(@user, @guardian, @options, per_page_setting) }
      end
    end

    # Keep TopicList lazy: the controller sets pagination URLs before loading the
    # list, and the preload hooks see that same fully configured list object.
    module TopicListLoad
      def load_topics
        return super unless @phase2_latest && Phase2.active?

        Phase2.measure(:data) { TopicData.load_topics(self, @current_user, @topics_input) }
      end
    end

    module VotingCategoryCache
      def reset_voting_cache
        return super unless Phase2.active?

        @allowed_voting_cache["allowed"] = Phase2.measure(:data) { VotableCategories.call(Phase2.db) }
      end
    end

    def self.install!
      TopicQuery.prepend(LatestQuery)
      TopicList.prepend(TopicListLoad)
      Category.singleton_class.prepend(VotingCategoryCache)
    end

    # A selected benchmark request must not silently fall back to AR. Only the
    # authenticated, untranslated global Latest path has been ported.
    def self.check_scope!(viewer, options)
      raise ArgumentError, "qsql Latest requires an authenticated viewer" unless viewer
      if SiteSetting.content_localization_enabled
        raise ArgumentError, "qsql Latest does not support content localization"
      end

      options.each do |key, value|
        supported =
          case key
          when :page, :per_page, :topic_ids, :visible, :no_definitions
            true
          when :order
            value.nil? || %w[activity default].include?(value)
          when :ascending
            value != "true"
          else
            value.nil?
          end
        raise ArgumentError, "Unsupported qsql Latest option: #{key.inspect}" unless supported
      end
    end

    def self.build_list(viewer, guardian, options, default_per_page)
      page = options[:page].to_i
      per_page = options[:per_page]&.to_i || default_per_page
      visible = options[:visible]
      visible = viewer.regular? && !guardian.can_see_unlisted_topics? if visible.nil?
      levels = TopicUser.notification_levels
      tagging = SiteSetting.tagging_enabled
      tag_filter = SiteSetting.remove_muted_tags_from_latest
      watch_precedence = !!viewer.user_option.watched_precedence_over_muted
      watched_category = watch_precedence ? CategoryUser.notification_levels.fetch(:watching) : 99
      drafts = SiteSetting.shared_drafts_category

      topics =
        Phase2.rows(
          LatestTopics,
          Topic,
          viewer: viewer.id,
          private_message: Archetype.private_message,
          all_categories: guardian.is_admin? && !SiteSetting.suppress_secured_categories_from_admin,
          logged_in_group: Group::AUTO_GROUPS.fetch(:logged_in_users),
          no_definitions: !!options[:no_definitions],
          visible_only: !!visible,
          filter_topic_ids: !options[:topic_ids].nil?,
          topic_ids: options[:topic_ids] || [],
          exclude_drafts: drafts.present?,
          drafts_category_id: drafts.to_i,
          regular: levels.fetch(:regular),
          muted: levels.fetch(:muted),
          category_default: CategoryUser.default_notification_level,
          three_levels: SiteSetting.max_category_nesting == 3,
          watch_precedence: watch_precedence,
          watching: levels.fetch(:watching),
          filter_muted_tags: tagging && tag_filter != "never",
          remove_any_muted_tag: tag_filter == "always",
          watching_category_threshold: watched_category,
          per_page: per_page,
          first_page: page.zero?,
          page_offset: page * per_page,
          include_votes: SiteSetting.topic_voting_enabled,
        )

      topics.each do |topic|
        topic.allowed_user_ids = []
        topic.allowed_group_ids = []
      end

      TopicList.new(:latest, viewer, topics, { filter: :latest }.merge(options)).tap do |list|
        list.per_page = per_page
        list.instance_variable_set(:@phase2_latest, true)
      end
    end

    def self.records(statement, model, ids, **binds)
      ids.empty? ? [] : Phase2.rows(statement, model, ids:, **binds)
    end

    def self.load_topics(list, viewer, topics)
      list.instance_variable_set(:@topics, topics)
      ids = topics.map(&:id)
      category_ids = topics.filter_map(&:category_id).uniq
      topic_users = TopicUser.create_lookup(records(TopicUsers, TopicUser, ids, viewer: viewer.id))
      category_users =
        CategoryUser.create_lookup(records(CategoryUsers, CategoryUser, category_ids, viewer: viewer.id))
      dismissed = ids.empty? ? Set.new : DismissedTopics.call(Phase2.db, viewer: viewer.id, ids:).to_set

      load_tags(topics, ids) if SiteSetting.tagging_enabled
      load_categories(topics, category_ids)
      load_content(topics, ids)
      load_voting_and_gists(topics, ids)

      answer_user_ids = Phase2::PluginData.answer_user_ids(topics)
      user_ids = topics.flat_map do |topic|
        [topic.user_id, topic.last_post_user_id, *topic.featured_user_ids]
      end
      user_ids.concat(Array(answer_user_ids).flatten)
      user_lookup = PosterLookup.new(user_ids)
      translations = TopicPostersSummary.translations
      topics.each do |topic|
        topic.user_data = topic_users[topic.id]
        topic.category_user_data = category_users[topic.category_id] if topic.regular?
        topic.dismissed = dismissed.include?(topic.id)
        topic.posters = topic.posters_summary(user_lookup:, translations:)
        topic.participants = topic.participants_summary(user_lookup:, user: viewer)
        topic.participant_groups = topic.participant_groups_summary
        topic.topic_list = list
      end

      Phase2::PluginData.preload(topics, viewer, list)
      topics
    end

    def self.load_tags(topics, ids)
      topic_tags = records(TopicTags, TopicTag, ids).group_by(&:topic_id)
      tag_ids = topic_tags.values.flatten.map(&:tag_id).uniq
      tags = records(Tags, Tag, tag_ids).index_by(&:id)
      topics.each do |topic|
        links = topic_tags.fetch(topic.id, [])
        links.each { |link| Phase2.set(link, :tag, tags[link.tag_id]) }
        Phase2.set(topic, :topic_tags, links)
        Phase2.set(topic, :tags, links.filter_map { |link| tags[link.tag_id] })
      end
    end

    def self.load_categories(topics, category_ids)
      categories = records(Categories, Category, category_ids).index_by(&:id)
      category_ids.each do |id|
        if category = categories[id]
          Phase2.set(category, :parent_category, categories[category.parent_category_id])
        end
      end
      topics.each { |topic| Phase2.set(topic, :category, categories[topic.category_id]) }
    end

    def self.load_content(topics, ids)
      first_posts = records(FirstPosts, Post, ids).index_by(&:topic_id)
      upload_ids = topics.filter_map(&:image_upload_id).uniq
      uploads = records(Uploads, Upload, upload_ids).index_by(&:id)
      thumbnails = records(Thumbnails, TopicThumbnail, uploads.keys).group_by(&:upload_id)
      optimized_ids = thumbnails.values.flatten.filter_map(&:optimized_image_id).uniq
      optimized = records(OptimizedImages, OptimizedImage, optimized_ids).index_by(&:id)
      uploads.each_value do |upload|
        images = thumbnails.fetch(upload.id, [])
        images.each do |thumbnail|
          Phase2.set(thumbnail, :optimized_image, optimized[thumbnail.optimized_image_id])
        end
        Phase2.set(upload, :topic_thumbnails, images)
      end
      nested =
        records(NestedTopics, NestedTopic, ids).index_by(&:topic_id) if SiteSetting.nested_replies_enabled
      topics.each do |topic|
        first_post = first_posts[topic.id]
        Phase2.set(first_post, :topic, topic) if first_post
        Phase2.set(topic, :first_post, first_post)
        Phase2.set(topic, :image_upload, uploads[topic.image_upload_id])
        Phase2.set(topic, :topic_thumbnails, thumbnails.fetch(topic.image_upload_id, []))
        Phase2.set(topic, :nested_topic, nested[topic.id]) if nested
      end
    end

    def self.load_voting_and_gists(topics, ids)
      if SiteSetting.topic_voting_enabled
        counts = records(VoteCounts, DiscourseTopicVoting::TopicVoteCount, ids).index_by(&:topic_id)
        topics.each { |topic| Phase2.set(topic, :topic_vote_count, counts[topic.id]) }
      end

      if SiteSetting.ai_summarization_enabled && SiteSetting.ai_summary_gists_enabled
        summaries =
          records(GistSummaries, AiSummary, ids, target_type: Topic.polymorphic_name,
                  summary_type: AiSummary.summary_types.fetch(:gist)).group_by(&:target_id)
        topics.each do |topic|
          gists = summaries.fetch(topic.id, [])
          gists.each { |gist| Phase2.set(gist, :target, topic) }
          Phase2.set(topic, :ai_gist_summaries, gists)
        end
      end
    end
  end
end
