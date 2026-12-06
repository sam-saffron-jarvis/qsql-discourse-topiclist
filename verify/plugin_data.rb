# frozen_string_literal: true

module Phase2
  # Data boundaries for the bundled plugins on Latest. The original serializers
  # and their inclusion conditions still run against these preloaded models.
  module PluginData
    extend Qsql::Queries

    AnswerAuthors = tuples <<~SQL
      SELECT DISTINCT s.topic_id, p.user_id
      FROM discourse_solved_solved_topics s
      JOIN discourse_solved_topic_answers a ON a.solved_topic_id = s.id
      JOIN posts p ON p.id = a.answer_post_id
      WHERE s.topic_id = ANY(:topic_ids)
    SQL

    SolvedTopics = many <<~SQL
      SELECT s.id, s.topic_id, s.topic_timer_id, s.created_at, s.updated_at
      FROM discourse_solved_solved_topics s
      WHERE s.topic_id = ANY(:topic_ids)
    SQL

    SolvedAnswers = many <<~SQL
      SELECT a.* FROM discourse_solved_topic_answers a
      WHERE a.solved_topic_id = ANY(:solved_ids)
    SQL

    SolvedCategoryFields = tuples <<~SQL
      SELECT category_id, name, value
      FROM category_custom_fields
      WHERE category_id = ANY(:category_ids)
      ORDER BY id
    SQL

    TopicFields = tuples <<~SQL
      SELECT topic_id, name, value
      FROM topic_custom_fields
      WHERE topic_id = ANY(:topic_ids) AND name = ANY(:fields)
      ORDER BY id
    SQL

    ReadableBoardIds = column <<~SQL
      SELECT b.id FROM discourse_kanban_boards b
      WHERE EXISTS (
        SELECT 1 FROM access_control_lists acl
        WHERE acl.target_id = b.id AND acl.target_type = 'Boards::Board'
          AND (
            (acl.permission IN ('view', 'edit', 'manage', 'owner') AND (
              acl.allowed_user_ids && :viewer_ids OR acl.allowed_group_ids && :viewer_group_ids
            )) OR
            (acl.permission IN ('view', 'owner') AND acl.allowed_group_ids && :anonymous_group_ids)
          )
      )
    SQL

    TopicCards = many <<~SQL
      SELECT id, topic_id, board_id, column_id
      FROM discourse_kanban_cards
      WHERE card_type = :topic_type AND column_id IS NOT NULL
        AND topic_id = ANY(:topic_ids) AND board_id = ANY(:board_ids)
    SQL

    CardColumns = many <<~SQL
      SELECT id, position, title, color, icon FROM discourse_kanban_columns
      WHERE id = ANY(:ids)
    SQL

    CardBoards = many <<~SQL
      SELECT id, name, slug FROM discourse_kanban_boards WHERE id = ANY(:ids)
    SQL

    AssignmentGroupIds = column <<~SQL
      SELECT g.id FROM groups g JOIN group_users gu ON gu.group_id = g.id
      WHERE gu.user_id = :user_id
    SQL

    ScopedAssignmentGroups = column <<~SQL
      SELECT value FROM category_custom_fields WHERE name = :name
    SQL

    CategoryAssignmentGroups = value <<~SQL
      SELECT value FROM category_custom_fields
      WHERE category_id = :category_id AND name = :name
      LIMIT 1
    SQL

    # Latest only uses the polymorphic target's post number for indirect
    # assignments. The assignee loads below also replace the redundant full
    # assignee preload that the plugin uses to classify those same records.
    Assignments = many <<~SQL
      SELECT a.topic_id, a.target_id, a.target_type, a.assigned_to_id, a.assigned_to_type,
             a.status, p.post_number
      FROM assignments a
      LEFT JOIN posts p ON a.target_type = 'Post' AND p.id = a.target_id AND p.deleted_at IS NULL
      WHERE a.active AND a.topic_id = ANY(:topic_ids)
    SQL

    AssignedUsers = many <<~SQL
      SELECT id, username, name, uploaded_avatar_id, primary_group_id, flair_group_id,
             admin, moderator, trust_level
      FROM users WHERE id = ANY(:ids)
    SQL

    AssignedGroups = many <<~SQL
      SELECT id, name, flair_bg_color, flair_color, flair_icon, flair_upload_id
      FROM groups WHERE id = ANY(:ids)
    SQL

    ReactionPostActions = many <<~SQL
      SELECT pa.* FROM post_actions pa
      WHERE pa.deleted_at IS NULL AND pa.post_id = ANY(:post_ids)
    SQL

    Reactions = many <<~SQL
      SELECT r.* FROM discourse_reactions_reactions r
      WHERE r.post_id = ANY(:post_ids)
    SQL

    ReactionUsers = many <<~SQL
      SELECT ru.* FROM discourse_reactions_reaction_users ru
      WHERE ru.reaction_id = ANY(:reaction_ids)
    SQL

    UsersForReactions = many <<~SQL
      SELECT u.* FROM users u WHERE u.id = ANY(:ids)
    SQL

    IgnoredUsers = column <<~SQL
      SELECT u.id FROM users u JOIN ignored_users iu ON iu.ignored_user_id = u.id
      WHERE iu.user_id = :user_id
    SQL

    ReactionUserCounts = tuples <<~SQL
      SELECT actions.post_id, COUNT(DISTINCT actions.user_id)
      FROM (
        SELECT pa.post_id, pa.user_id FROM post_actions pa
        WHERE pa.post_id = ANY(:post_ids) AND pa.post_action_type_id = :like_type
          AND pa.deleted_at IS NULL AND NOT (pa.user_id = ANY(:ignored_user_ids))
        UNION ALL
        SELECT p.id, ru.user_id FROM posts p
        LEFT JOIN discourse_reactions_reactions r ON r.post_id = p.id
        LEFT JOIN discourse_reactions_reaction_users ru ON ru.reaction_id = r.id
        WHERE p.id = ANY(:post_ids) AND NOT (ru.user_id = ANY(:ignored_user_ids))
      ) actions
      WHERE actions.post_id IS NOT NULL
      GROUP BY actions.post_id
    SQL

    PostActionsWithReactionUsers = many <<~SQL
      SELECT pa.* FROM post_actions pa
      LEFT JOIN discourse_reactions_reaction_users linked
        ON linked.post_id = pa.post_id AND linked.user_id = pa.user_id
      WHERE pa.deleted_at IS NULL AND pa.post_id = ANY(:post_ids)
        AND pa.post_action_type_id = :like_type
        AND pa.post_id IN (
          SELECT ru.post_id FROM discourse_reactions_reaction_users ru
          JOIN discourse_reactions_reactions r ON r.id = ru.reaction_id
          WHERE ru.post_id = pa.post_id AND ru.user_id = pa.user_id
            AND r.reaction_value = ANY(:valid_reactions)
        )
    SQL

    PlainLikeCounts = tuples <<~SQL
      SELECT pa.post_id, COUNT(*) FROM post_actions pa
      WHERE pa.deleted_at IS NULL AND pa.post_id = ANY(:post_ids)
        AND pa.post_action_type_id = :like_type AND NOT (pa.user_id = ANY(:ignored_user_ids))
        AND NOT EXISTS (
          SELECT 1 FROM discourse_reactions_reaction_users ru
          JOIN discourse_reactions_reactions r ON r.id = ru.reaction_id
          WHERE r.post_id = pa.post_id AND ru.user_id = pa.user_id
            AND r.reaction_value != :main_reaction AND NOT (r.reaction_value = ANY(:excluded))
        )
        AND NOT EXISTS (
          SELECT 1 FROM discourse_reactions_reaction_users ru
          JOIN discourse_reactions_reactions r ON r.id = ru.reaction_id
          WHERE r.post_id = pa.post_id AND ru.user_id = pa.user_id
            AND r.reaction_value = :main_reaction
        )
      GROUP BY pa.post_id
    SQL

    FlagDefinitions = tuples <<~SQL
      SELECT id, name, name_key, description, notify_type, auto_action_type, require_message,
             applies_to, position, enabled, score_type
      FROM flags ORDER BY position
    SQL

    SolvedEnabledCategoryIds = column <<~SQL
      SELECT category_id FROM category_custom_fields WHERE name = :name AND value = 'true'
    SQL

    module AssignUserGroups
      def group_ids
        return super unless Phase2.active?

        @phase2_assign_group_ids ||= Phase2.measure(:data) do
          AssignmentGroupIds.call(Phase2.db, user_id: id)
        end
      end
    end

    module AssignScopedGroups
      def all_scoped_group_ids
        return super unless Phase2.active?

        Phase2.measure(:data) do
          ScopedAssignmentGroups.call(Phase2.db, name: self::CATEGORY_ADDITIONAL_ASSIGN_ALLOWED_GROUPS)
            .flat_map { |value| group_ids_from_value(value) }.uniq
        end
      end

      def scoped_group_ids_for_category(category_id)
        return super unless Phase2.active?
        return [] if category_id.blank?

        Phase2.measure(:data) do
          group_ids_from_value(CategoryAssignmentGroups.call(
            Phase2.db, category_id:, name: self::CATEGORY_ADDITIONAL_ASSIGN_ALLOWED_GROUPS,
          ))
        end
      end
    end

    module FlagCache
      def all_flags
        return super unless Phase2.active?

        # The serializers still make the same calls to PostActionTypeView. Do
        # not hoist or memoize this Redis read anywhere the original does not.
        @all_flags ||= Discourse.cache.fetch(PostActionType::POST_ACTION_TYPE_ALL_FLAGS_KEY) do
          Phase2.measure(:data) do
            FlagDefinitions.call(Phase2.db).map { |row| PostActionTypeView::ATTRIBUTE_NAMES.zip(row).to_h }
          end
        end
      end
    end

    module SolvedCategoryCache
      def reset_accepted_answer_cache
        return super unless Phase2.active?

        # Only the cache miss is ported; retain the plugin's distributed cache.
        class_variable_get(:@@allowed_accepted_cache)["allowed"] = Phase2.measure(:data) do
          SolvedEnabledCategoryIds.call(
            Phase2.db,
            name: DiscourseSolved::ENABLE_ACCEPTED_ANSWERS_CUSTOM_FIELD,
          ).to_set
        end
      end
    end

    class << self
      def install!
        User.prepend(AssignUserGroups)
        DiscourseAssign::AssignmentPermissions.singleton_class.prepend(AssignScopedGroups)
        PostActionTypeView.prepend(FlagCache)
        DiscourseSolved::AcceptedAnswerCache.singleton_class.prepend(SolvedCategoryCache)
      end

      def preload(topics, viewer, topic_list)
        return if topics.empty?

        preload_solved(topics) if SiteSetting.solved_enabled
        preload_topic_fields(topics, topic_list.preloaded_custom_fields)
        preload_boards(topics, viewer) if SiteSetting.boards_enabled
        preload_assignments(topics, viewer) if SiteSetting.assign_enabled?
        preload_reactions(topics, viewer, topic_list) if SiteSetting.discourse_reactions_enabled
      end

      # TopicList#preload_user_ids runs before the UserLookup is built. Keep the
      # individual author IDs on each topic for TopicPostersSummary as well.
      def answer_user_ids(topics)
        return [] if topics.empty? || !SiteSetting.solved_enabled

        by_topic = {}
        AnswerAuthors.call(Phase2.db, topic_ids: topics.map(&:id)).each do |topic_id, user_id|
          (by_topic[topic_id] ||= []) << user_id
        end
        topics.each { |topic| topic.accepted_answer_user_ids = by_topic.fetch(topic.id, []) }
        by_topic.values.flatten.uniq
      end

      private

      def preload_solved(topics)
        solved = Phase2.rows(SolvedTopics, DiscourseSolved::SolvedTopic, topic_ids: topics.map(&:id))
        unless solved.empty?
          answers = Phase2.rows(SolvedAnswers, DiscourseSolved::TopicAnswer, solved_ids: solved.map(&:id))
          answers_by_solved = answers.group_by(&:solved_topic_id)
          solved.each { |record| Phase2.set(record, :topic_answers, answers_by_solved.fetch(record.id, [])) }
        end
        solved_by_topic = solved.index_by(&:topic_id)
        topics.each { |topic| Phase2.set(topic, :solved, solved_by_topic[topic.id]) }

        # Category#empty_box_on_unsolved? goes through the full custom-field
        # hash rather than the TopicList preloaded-field proxy.
        categories = topics.filter_map(&:category).group_by(&:id)
        return if categories.empty?

        fields = categories.transform_values { ActiveSupport::HashWithIndifferentAccess.new }
        SolvedCategoryFields.call(Phase2.db, category_ids: categories.keys).each do |id, name, value|
          Category.append_custom_field(fields.fetch(id), name, value)
        end
        categories.each do |id, records|
          target = fields.fetch(id)
          records.uniq(&:object_id).each do |record|
            record.instance_variable_set(:@custom_fields_orig, target)
            record.instance_variable_set(:@custom_fields, target.deep_dup)
          end
        end
      end

      # Events registers its three fields with TopicList. Reuse core field
      # descriptors and the Events serializers' parsing/inclusion methods.
      def preload_topic_fields(topics, fields)
        return if fields.blank?

        by_id = topics.index_by(&:id)
        empty = fields.index_with { nil }
        topics.each { |topic| topic.set_preloaded_custom_fields(empty.dup) }
        TopicFields.call(Phase2.db, topic_ids: by_id.keys, fields: fields.to_a).each do |id, name, value|
          preloaded = by_id.fetch(id).preloaded_custom_fields
          preloaded.delete(name) if preloaded[name].nil?
          Topic.append_custom_field(preloaded, name, value)
        end
      end

      def preload_assignments(topics, viewer)
        can_assign = viewer&.can_assign?
        return unless SiteSetting.assigns_public || can_assign

        assignments = Assignments.call(Phase2.db, topic_ids: topics.map(&:id))
        user_ids = assignments.filter_map { |a| a.assigned_to_id if a.assigned_to_type == "User" }.uniq
        group_ids = assignments.filter_map { |a| a.assigned_to_id if a.assigned_to_type == "Group" }.uniq
        users = user_ids.empty? ? {} : Phase2.rows(AssignedUsers, User, ids: user_ids).index_by(&:id)
        groups = group_ids.empty? ? {} : Phase2.rows(AssignedGroups, Group, ids: group_ids).index_by(&:id)
        assignees = { "User" => users, "Group" => groups }
        by_topic = assignments.group_by(&:topic_id)

        # Populate the plugin's original preload slots, including nils, so its
        # getters never fall back to lazy assignment/target relations.
        topics.each do |topic|
          direct = nil
          indirect = nil
          if (topic_assignments = by_topic[topic.id])
            direct = topic_assignments.find { |a| a.target_type == "Topic" && a.target_id == topic.id }
            indirect = {}
            topic_assignments.each do |a|
              next unless a.target_type == "Post" && a.post_number

              assignee = assignees[a.assigned_to_type]&.[](a.assigned_to_id)
              next unless assignee

              indirect[a.target_id] = { assigned_to: assignee, post_number: a.post_number }
            end
          end
          topic.preload_assigned_to(direct && assignees[direct.assigned_to_type]&.[](direct.assigned_to_id))
          topic.preload_assignment_status(direct&.status)
          topic.preload_indirectly_assigned_to(indirect)
        end
      end

      def preload_reactions(topics, viewer, topic_list)
        modifier = if topic_list.filter == :suggested
          :include_discourse_reactions_data_on_suggested_topics
        else
          :include_discourse_reactions_data_on_topic_list
        end
        return unless DiscoursePluginRegistry.apply_modifier(modifier, false, viewer)

        posts = topics.filter_map { |topic| topic.first_post if topic.association(:first_post).loaded? }
        return if posts.empty?

        post_ids = posts.map(&:id).uniq
        cache_reaction_associations(posts, post_ids)
        ignored_ids = if viewer
          viewer.instance_variable_get(:@ignored_user_ids) ||
            IgnoredUsers.call(Phase2.db, user_id: viewer.id).tap do |ids|
              viewer.instance_variable_set(:@ignored_user_ids, ids)
            end
        else
          []
        end
        ignored_set = ignored_ids.to_set
        like_type = PostActionType::LIKE_POST_ACTION_ID

        user_counts = ReactionUserCounts.call(Phase2.db, post_ids:, like_type:, ignored_user_ids: ignored_ids).to_h
        linked_actions = Phase2.rows(
          PostActionsWithReactionUsers,
          PostAction,
          post_ids:,
          like_type:,
          valid_reactions: DiscourseReactions::Reaction.reactions_counting_as_like.to_a,
        ).group_by(&:post_id)

        main_reaction = DiscourseReactions::Reaction.main_reaction_id
        likes_map = PlainLikeCounts.call(
          Phase2.db,
          post_ids:,
          like_type:,
          main_reaction:,
          ignored_user_ids: ignored_ids,
          excluded: DiscourseReactions::Reaction.reactions_excluded_from_like,
        ).to_h

        # This is the result-processing portion of ReactionsSerializerHelpers
        # .preload_post_reactions. Leave rendering (including all flag/Emoji
        # cache accesses and permission checks) to the original helpers.
        posts.each do |post|
          post.reaction_users_count = user_counts[post.id].to_i
          post.post_actions_with_reaction_users = linked_actions.fetch(post.id, []).index_by(&:id)
          reactions = post.emoji_reactions.filter_map do |reaction|
            next unless reaction.reaction_users_count.to_i > 0

            count = if ignored_set.present?
              reaction.reaction_users.count { |ru| !ignored_set.include?(ru.user_id) }
            else
              reaction.reaction_users_count
            end
            next if count.to_i.zero?

            { id: reaction.reaction_value, type: reaction.reaction_type.to_sym, count: }
          end
          likes = likes_map.fetch(post.id, 0)
          if likes > 0
            reaction_likes, reactions = reactions.partition { |reaction| reaction[:id] == main_reaction }
            reactions << {
              id: main_reaction,
              type: :emoji,
              count: likes + reaction_likes.sum { |reaction| reaction[:count] },
            }
          end
          post.precomputed_reactions = reactions.sort_by { |reaction| [-reaction[:count].to_i, reaction[:id]] }
        end
      end

      def cache_reaction_associations(posts, post_ids)
        actions = Phase2.rows(ReactionPostActions, PostAction, post_ids:).group_by(&:post_id)
        reactions = Phase2.rows(Reactions, DiscourseReactions::Reaction, post_ids:)
        reaction_ids = reactions.map(&:id)
        unless reaction_ids.empty?
          members = Phase2.rows(ReactionUsers, DiscourseReactions::ReactionUser, reaction_ids:)
          user_ids = members.filter_map(&:user_id).uniq
          users = user_ids.empty? ? {} : Phase2.rows(UsersForReactions, User, ids: user_ids).index_by(&:id)
          members.each { |member| Phase2.set(member, :user, users[member.user_id]) }
          members_by_reaction = members.group_by(&:reaction_id)
          reactions.each do |reaction|
            Phase2.set(reaction, :reaction_users, members_by_reaction.fetch(reaction.id, []))
          end
        end
        reactions_by_post = reactions.group_by(&:post_id)
        posts.each do |post|
          post_actions = actions.fetch(post.id, [])
          post_actions.each { |action| Phase2.set(action, :post, post) }
          Phase2.set(post, :post_actions, post_actions)
          Phase2.set(post, :reactions, reactions_by_post.fetch(post.id, []))
        end
      end

      def preload_boards(topics, viewer)
        auto_groups = Group::AUTO_GROUPS
        anonymous_group_ids = [auto_groups.fetch(:anonymous_users)]
        anonymous_group_ids << auto_groups.fetch(:everyone) unless SiteSetting.granular_anonymous_and_logged_in_groups_permissions
        viewer_group_ids = viewer ? viewer.belonging_to_group_ids + [auto_groups.fetch(:logged_in_users)] : anonymous_group_ids
        if viewer && !SiteSetting.granular_anonymous_and_logged_in_groups_permissions
          viewer_group_ids << auto_groups.fetch(:everyone)
        end
        if viewer&.is_system_user?
          viewer_group_ids.concat(auto_groups.values_at(:admins, :staff, :moderators))
        end
        board_ids = ReadableBoardIds.call(
          Phase2.db,
          viewer_ids: viewer ? [viewer.id] : [],
          viewer_group_ids:,
          anonymous_group_ids:,
        )
        cards = if board_ids.empty?
          []
        else
          Phase2.rows(TopicCards, Boards::Card, topic_type: Boards::Card.card_types.fetch(:topic), topic_ids: topics.map(&:id), board_ids:)
        end

        unless cards.empty?
          columns = Phase2.rows(CardColumns, Boards::Column, ids: cards.map(&:column_id).uniq).index_by(&:id)
          boards = Phase2.rows(CardBoards, Boards::Board, ids: cards.map(&:board_id).uniq).index_by(&:id)
          cards.each do |card|
            Phase2.set(card, :column, columns[card.column_id])
            Phase2.set(card, :board, boards[card.board_id])
          end
        end

        cards_by_topic = cards.group_by(&:topic_id)
        topics.each do |topic|
          # The service sorts board memberships by name, then ID. The serializer
          # independently orders each membership's cards by column and ID.
          topic.board_cards_map = cards_by_topic.fetch(topic.id, []).group_by(&:board_id).sort_by do |board_id, board_cards|
            [board_cards.first.board.name.downcase, board_id]
          end.to_h
        end
      end
    end
  end
end
