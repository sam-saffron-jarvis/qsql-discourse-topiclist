# frozen_string_literal: true

module Phase2
  module Access
    extend Qsql::Queries

    PublicCategories = column <<~SQL
      SELECT id FROM categories WHERE NOT read_restricted
    SQL
    AdminSecureCategories = column <<~SQL
      SELECT id FROM categories WHERE read_restricted ORDER BY id
    SQL
    SecureCategories = column <<~SQL
      SELECT DISTINCT cg.category_id
      FROM category_groups cg
      WHERE cg.group_id = :logged_in OR cg.group_id IN (
        SELECT gu.group_id FROM group_users gu WHERE gu.user_id = :user_id
      )
      ORDER BY cg.category_id
    SQL
    Groups = column <<~SQL
      SELECT group_id FROM group_users WHERE user_id = :user_id
    SQL
    CanPost = value <<~SQL
      SELECT EXISTS (
        SELECT 1 FROM categories c
        WHERE (:allow_uncategorized::boolean OR c.id <> :uncategorized)
        AND ((:staged::boolean AND length(coalesce(c.email_in, '')) > 0 AND c.email_in_allow_strangers)
          OR (NOT c.read_restricted AND NOT EXISTS (SELECT 1 FROM category_groups WHERE category_id = c.id))
          OR EXISTS (SELECT 1 FROM category_groups cg WHERE cg.category_id = c.id AND cg.permission_type = :full
            AND (cg.group_id = :everyone OR cg.group_id = :logged_in OR cg.group_id IN (
              SELECT group_id FROM group_users WHERE user_id = :user_id
            ))))
      ) AS allowed
    SQL

    SpamStats = one <<~SQL
      SELECT COALESCE(SUM(rs.score), 0) AS total_spam_score,
             COUNT(DISTINCT rs.user_id) AS spam_user_count
      FROM reviewables r JOIN reviewable_scores rs ON rs.reviewable_id = r.id
      WHERE r.target_created_by_id = :user_id AND rs.reviewable_score_type = :spam_type
        AND rs.status IN (:pending, :agreed)
    SQL
    StoreValue = one <<~SQL
      SELECT type_name, value FROM plugin_store_rows WHERE plugin_name = :plugin_name AND key = :key LIMIT 1
    SQL

    module SpamRuleData
      def user_spam_stats
        return super unless Phase2.active?
        @user_spam_stats ||= Phase2.measure(:data) do
          SpamStats.call(Phase2.db, user_id: @user.id, spam_type: PostActionType.types[:spam],
                         pending: ReviewableScore.statuses[:pending], agreed: ReviewableScore.statuses[:agreed])
        end
      end
    end

    module PluginStoreData
      def get(plugin_name, key)
        return super unless Phase2.active?
        Phase2.measure(:data) do
          row = StoreValue.call(Phase2.db, plugin_name:, key:)
          cast_value(row.type_name, row.value) if row
        end
      end
    end

    # Mirrors DiscourseTagging.visible_tags: both tag-group authorization and
    # category-scoped tags matter, even if this fixture has no restricted tags.
    fragment :tag_visibility, <<~SQL
      (NOT EXISTS (
        SELECT 1 FROM tag_group_memberships tgm
        JOIN tag_group_permissions tgp ON tgp.tag_group_id = tgm.tag_group_id
        WHERE tgm.tag_id = t.id
      ) OR EXISTS (
        SELECT 1 FROM tag_group_memberships tgm
        JOIN tag_group_permissions tgp ON tgp.tag_group_id = tgm.tag_group_id
        WHERE tgm.tag_id = t.id AND (tgp.group_id = :everyone OR tgp.group_id IN (
          SELECT group_id FROM group_users WHERE user_id = :user_id
        ))
      )) AND (
        NOT EXISTS (SELECT 1 FROM category_tags ct WHERE ct.tag_id = t.id)
        AND NOT EXISTS (
          SELECT 1 FROM tag_group_memberships tgm
          JOIN category_tag_groups ctg ON ctg.tag_group_id = tgm.tag_group_id
          WHERE tgm.tag_id = t.id
        ) OR EXISTS (
          SELECT 1 FROM category_tags ct WHERE ct.tag_id = t.id AND ct.category_id = ANY(:category_ids)
        ) OR EXISTS (
          SELECT 1 FROM tag_group_memberships tgm
          JOIN category_tag_groups ctg ON ctg.tag_group_id = tgm.tag_group_id
          WHERE tgm.tag_id = t.id AND ctg.category_id = ANY(:category_ids)
        )
      )
    SQL

    AllTags = column <<~SQL
      SELECT id FROM tags
    SQL
    VisibleTags = column <<~SQL
      SELECT t.id FROM tags t WHERE {tag_visibility}
    SQL
    fragment :top_tags, <<~SQL
      SELECT t.id AS tag_id, t.name AS tag_name, t.slug AS tag_slug, SUM(stats.topic_count) AS sum_topic_count
      FROM category_tag_stats stats
      JOIN tags t ON stats.tag_id = t.id AND stats.topic_count > 0
      WHERE stats.category_id = ANY(:category_ids) AND t.target_tag_id IS NULL
    SQL
    TopTags = many "{top_tags} GROUP BY t.id ORDER BY sum_topic_count DESC, tag_name ASC LIMIT :limit"
    TopTagsRestricted = many "{top_tags} AND {tag_visibility} GROUP BY t.id ORDER BY sum_topic_count DESC, tag_name ASC LIMIT :limit"

    module Categories
      def allowed_category_ids
        return super unless Phase2.active?
        @allowed_category_ids ||= Phase2.measure(:data) { PublicCategories.call(Phase2.db).concat(secure_category_ids) }
      end
    end

    module UserGroups
      def secure_category_ids
        return super unless Phase2.active?
        Phase2.measure(:data) do
          if admin? && !SiteSetting.suppress_secured_categories_from_admin
            AdminSecureCategories.call(Phase2.db)
          else
            SecureCategories.call(Phase2.db, user_id: id, logged_in: Group::AUTO_GROUPS[:logged_in_users])
          end
        end
      end

      def belonging_to_group_ids
        return super unless Phase2.active?
        @belonging_to_group_ids ||= Phase2.measure(:data) { Groups.call(Phase2.db, user_id: id) }
      end
    end

    module TagPermissions
      def visible_tag_ids
        return super unless Phase2.active?
        @visible_tag_ids ||= Phase2.measure(:data) do
          if is_admin?
            AllTags.call(Phase2.db).to_set
          else
            VisibleTags.call(Phase2.db, **Phase2::Access.tag_binds(self)).to_set
          end
        end
      end
    end

    module TopicPermissions
      def can_create_topic?(parent)
        return super unless Phase2.active?
        is_staff? || (user && user.in_any_groups?(SiteSetting.create_topic_allowed_groups_map) &&
          can_create_post?(parent) && Phase2.measure(:data) do
            CanPost.call(Phase2.db, staged: is_staged?, user_id: user.id,
                         allow_uncategorized: SiteSetting.allow_uncategorized_topics,
                         uncategorized: SiteSetting.uncategorized_category_id,
                         full: CategoryGroup.permission_types[:full],
                         everyone: Group::AUTO_GROUPS[:everyone], logged_in: Group::AUTO_GROUPS[:logged_in_users])
          end)
      end
    end

    module TopTagReader
      def top_tags(limit_arg: nil, category: nil, guardian: Guardian.new)
        return super unless Phase2.active?
        raise "qsql Latest supports the global untranslated tag list only" if category || SiteSetting.content_localization_enabled
        Phase2.measure(:data) do
          ids = guardian.allowed_category_ids
          next [] if ids.empty?
          limit = limit_arg || SiteSetting.max_tags_in_filter_list + 1
          rows = if guardian.is_admin?
            TopTags.call(Phase2.db, category_ids: ids, limit: limit)
          else
            TopTagsRestricted.call(Phase2.db, limit: limit, **Phase2::Access.tag_binds(guardian))
          end
          rows.map { |row| { id: row.tag_id, name: row.tag_name, slug: row.tag_slug.presence || "#{row.tag_id}-tag" } }
        end
      end
    end

    def self.tag_binds(guardian)
      { user_id: guardian.user&.id, everyone: Group::AUTO_GROUPS[:everyone], category_ids: guardian.allowed_category_ids }
    end

    def self.install!
      CategoryGuardian.prepend(Categories)
      User.prepend(UserGroups)
      TagGuardian.prepend(TagPermissions)
      TopicGuardian.prepend(TopicPermissions)
      Tag.singleton_class.prepend(TopTagReader)
      SpamRule::AutoSilence.prepend(SpamRuleData)
      PluginStore.singleton_class.prepend(PluginStoreData)
    end
  end
end
