# Warm `/latest.json` SQL inventory — Phase 1

The complete ordered physical PG and logical AR records are in [`sql-requests.jsonl`](artifacts/results/all/sql-requests.jsonl). Each record includes the full statement, elapsed time, and up to six in-project caller frames. The table groups statements by call site and counts distinct SQL strings there, not unbound query shapes. Ownership follows the triggering plugin in the stack or the registered preload/SQL shape; issuing frames remain visible. Counts are physical driver executions and times are client-side; request-local AR cache events are tracked separately in the raw trace. The same statement emitted from two call sites can appear twice.

## P1: 20 instrumented requests

| Triggering code or preload owner | Physical PG executions/request (mean) | Driver ms/request (mean) |
| --- | ---: | ---: |
| core | 24.00 | 4.076 |
| discourse-solved | 11.00 | 0.782 |
| discourse-reactions | 8.00 | 1.520 |
| discourse-assign | 7.00 | 0.550 |
| core TopicQuery + AI/Voting | 4.00 | 3.117 |
| boards | 4.00 | 0.368 |
| discourse-topic-voting | 2.00 | 0.112 |
| discourse-events (core preloader) | 1.00 | 0.121 |
| background connection verify | 0.45 | 0.186 |

60 request SQL calls across this page's capture did not occur inside an uncached AR SQL event (MiniSql). There were also 9 off-thread connection verification calls (`;`), retained in the trace and identified separately above.

| Execution label | Issuing frame | Calls/request (mean) | Driver ms/request (mean) | Exact SQL variants |
| --- | --- | ---: | ---: | ---: |
| CategoryCustomField Pluck | app/models/concerns/has_custom_fields.rb:350 `HasCustomFields#refresh_custom_fields_from_db` | 8.00 | 0.399 | 8 |
| Tag Load | lib/topic_query.rb:568 `TopicQuery#prioritize_pinned_topics` | 2.00 | 0.173 | 2 |
| TopicTag Load | lib/topic_query.rb:568 `TopicQuery#prioritize_pinned_topics` | 2.00 | 0.179 | 2 |
| SQL | lib/topic_query.rb:568 `TopicQuery#prioritize_pinned_topics` | 2.00 | 1.433 | 2 |
| Topic Eager Load | lib/topic_query.rb:568 `TopicQuery#prioritize_pinned_topics` | 2.00 | 1.684 | 2 |
| DiscourseTopicVoting::TopicVoteCount Load | lib/topic_query.rb:568 `TopicQuery#prioritize_pinned_topics` | 2.00 | 0.112 | 2 |
| Boards::Board Load | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:20 `Boards::Action::BuildTopicBoardMembershipsMap#call` | 1.00 | 0.046 | 1 |
| Boards::Board Pluck | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:48 `Boards::Action::BuildTopicBoardMembershipsMap#readable_board_ids` | 1.00 | 0.158 | 1 |
| Boards::Card Load | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:20 `Boards::Action::BuildTopicBoardMembershipsMap#call` | 1.00 | 0.111 | 1 |
| Boards::Column Load | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:20 `Boards::Action::BuildTopicBoardMembershipsMap#call` | 1.00 | 0.053 | 1 |
| Category Exists? | lib/guardian/topic_guardian.rb:51 `TopicGuardian#can_create_topic?` | 1.00 | 0.126 | 1 |
| Category Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.087 | 1 |
| Category Pluck | app/models/category_user.rb:271 `CategoryUser.indirectly_muted_category_ids` | 1.00 | 0.243 | 1 |
| Category Pluck | app/models/user.rb:1653 `User#secure_category_ids` | 1.00 | 0.370 | 1 |
| Category Pluck | lib/guardian/category_guardian.rb:64 `CategoryGuardian#allowed_category_ids` | 1.00 | 0.077 | 1 |
| CategoryUser Load | app/models/category_user.rb:228 `CategoryUser.create_lookup` | 1.00 | 0.059 | 1 |
| DismissedTopicUser Pluck | app/models/dismissed_topic_user.rb:11 `DismissedTopicUser.lookup_for` | 1.00 | 0.085 | 1 |
| GroupUser Pluck | app/models/user.rb:623 `User#belonging_to_group_ids` | 1.00 | 0.049 | 1 |
| OptimizedImage Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.062 | 1 |
| Post Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.270 | 1 |
| Tag Pluck | lib/guardian/tag_guardian.rb:44 `TagGuardian#visible_tag_ids` | 1.00 | 0.547 | 1 |
| TagUser Pluck | lib/topic_query.rb:1107 `TopicQuery.remove_muted_tags` | 1.00 | 0.057 | 1 |
| TopicThumbnail Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.076 | 1 |
| TopicUser Load | app/models/topic_user.rb:97 `TopicUser.create_lookup` | 1.00 | 0.127 | 1 |
| Upload Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.131 | 1 |
| User Load | app/models/user_auth_token.rb:36 `UserAuthToken#user` | 1.00 | 0.087 | 1 |
| User Load | lib/user_lookup.rb:65 `UserLookup#users` | 1.00 | 0.083 | 1 |
| UserAuthToken Load | app/models/user_auth_token.rb:156 `UserAuthToken.lookup` | 1.00 | 0.175 | 20 |
| UserOption Load | lib/theme_resolver.rb:14 `ThemeResolver.resolve_theme_id` | 1.00 | 0.149 | 1 |
| raw PG (async_exec) | app/models/tag.rb:163 `Tag.top_tags` | 1.00 | 0.863 | 1 |
| Assignment Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.097 | 1 |
| Group Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.064 | 1 |
| Group Load | plugins/discourse-assign/plugin.rb:215 `block (2 levels) in Plugin::Instance#activate!` | 1.00 | 0.059 | 1 |
| Group Pluck | plugins/discourse-assign/lib/discourse_assign/guardian_extensions.rb:19 `DiscourseAssign::GuardianExtensions#can_assign_globally?` | 1.00 | 0.105 | 1 |
| Topic Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.117 | 1 |
| User Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.063 | 1 |
| User Load | plugins/discourse-assign/plugin.rb:212 `block (2 levels) in Plugin::Instance#activate!` | 1.00 | 0.045 | 1 |
| TopicCustomField Pluck | app/models/concerns/has_custom_fields.rb:165 `HasCustomFields::ClassMethods#preload_custom_fields` | 1.00 | 0.121 | 1 |
| DiscourseReactions::Reaction Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.079 | 1 |
| DiscourseReactions::ReactionUser Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.053 | 1 |
| PostAction Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.146 | 1 |
| PostAction Load | plugins/discourse-reactions/lib/discourse_reactions/topic_view_serializer_extension.rb:18 `Enumerable#reduce` | 1.00 | 0.308 | 1 |
| User Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.053 | 1 |
| User Pluck | app/models/user.rb:728 `User#ignored_user_ids` | 1.00 | 0.091 | 1 |
| raw PG (async_exec) | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:39 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.394 | 1 |
| raw PG (async_exec) | plugins/discourse-reactions/lib/discourse_reactions/topic_view_serializer_extension.rb:46 `TopicViewSerializer.posts_reaction_users_count` | 1.00 | 0.397 | 1 |
| DiscourseSolved::SolvedTopic Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.071 | 1 |
| DiscourseSolved::SolvedTopic Pluck | plugins/discourse-solved/plugin.rb:475 `block (2 levels) in Plugin::Instance#activate!` | 1.00 | 0.260 | 1 |
| DiscourseSolved::TopicAnswer Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.052 | 1 |
| raw PG (query) | lib/scheduler/defer.rb:148 `Scheduler::Deferrable#do_work` | 0.45 | 0.186 | 1 |

## P2: 20 instrumented requests

| Triggering code or preload owner | Physical PG executions/request (mean) | Driver ms/request (mean) |
| --- | ---: | ---: |
| core | 24.00 | 3.746 |
| discourse-solved | 10.00 | 0.659 |
| discourse-reactions | 8.00 | 1.459 |
| discourse-assign | 7.00 | 0.513 |
| core TopicQuery + AI/Voting | 4.00 | 3.197 |
| boards | 4.00 | 0.341 |
| discourse-topic-voting | 2.00 | 0.102 |
| discourse-events (core preloader) | 1.00 | 0.103 |
| background connection verify | 0.25 | 0.153 |

60 request SQL calls across this page's capture did not occur inside an uncached AR SQL event (MiniSql). There were also 5 off-thread connection verification calls (`;`), retained in the trace and identified separately above.

| Execution label | Issuing frame | Calls/request (mean) | Driver ms/request (mean) | Exact SQL variants |
| --- | --- | ---: | ---: | ---: |
| CategoryCustomField Pluck | app/models/concerns/has_custom_fields.rb:350 `HasCustomFields#refresh_custom_fields_from_db` | 7.00 | 0.291 | 7 |
| Boards::Board Load | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:20 `Boards::Action::BuildTopicBoardMembershipsMap#call` | 1.00 | 0.038 | 1 |
| Boards::Board Pluck | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:48 `Boards::Action::BuildTopicBoardMembershipsMap#readable_board_ids` | 1.00 | 0.147 | 1 |
| Boards::Card Load | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:20 `Boards::Action::BuildTopicBoardMembershipsMap#call` | 1.00 | 0.111 | 1 |
| Boards::Column Load | plugins/boards/app/services/boards/action/build_topic_board_memberships_map.rb:20 `Boards::Action::BuildTopicBoardMembershipsMap#call` | 1.00 | 0.045 | 1 |
| Category Exists? | lib/guardian/topic_guardian.rb:51 `TopicGuardian#can_create_topic?` | 1.00 | 0.119 | 1 |
| Category Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.080 | 1 |
| Category Pluck | app/models/category_user.rb:271 `CategoryUser.indirectly_muted_category_ids` | 1.00 | 0.242 | 1 |
| Category Pluck | app/models/user.rb:1653 `User#secure_category_ids` | 1.00 | 0.353 | 1 |
| Category Pluck | lib/guardian/category_guardian.rb:64 `CategoryGuardian#allowed_category_ids` | 1.00 | 0.065 | 1 |
| CategoryUser Load | app/models/category_user.rb:228 `CategoryUser.create_lookup` | 1.00 | 0.050 | 1 |
| DismissedTopicUser Pluck | app/models/dismissed_topic_user.rb:11 `DismissedTopicUser.lookup_for` | 1.00 | 0.054 | 1 |
| GroupUser Pluck | app/models/user.rb:623 `User#belonging_to_group_ids` | 1.00 | 0.041 | 1 |
| OptimizedImage Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.050 | 1 |
| Post Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.228 | 1 |
| Tag Load | lib/topic_query.rb:570 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.048 | 1 |
| Tag Load | lib/topic_query.rb:572 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.072 | 1 |
| Tag Pluck | lib/guardian/tag_guardian.rb:44 `TagGuardian#visible_tag_ids` | 1.00 | 0.529 | 1 |
| TagUser Pluck | lib/topic_query.rb:1107 `TopicQuery.remove_muted_tags` | 1.00 | 0.050 | 1 |
| TopicTag Load | lib/topic_query.rb:570 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.067 | 1 |
| TopicTag Load | lib/topic_query.rb:572 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.120 | 1 |
| TopicThumbnail Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.052 | 1 |
| TopicUser Load | app/models/topic_user.rb:97 `TopicUser.create_lookup` | 1.00 | 0.104 | 1 |
| Upload Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.108 | 1 |
| User Load | app/models/user_auth_token.rb:36 `UserAuthToken#user` | 1.00 | 0.093 | 1 |
| User Load | lib/user_lookup.rb:65 `UserLookup#users` | 1.00 | 0.089 | 1 |
| UserAuthToken Load | app/models/user_auth_token.rb:156 `UserAuthToken.lookup` | 1.00 | 0.166 | 20 |
| UserOption Load | lib/theme_resolver.rb:14 `ThemeResolver.resolve_theme_id` | 1.00 | 0.159 | 1 |
| raw PG (async_exec) | app/models/tag.rb:163 `Tag.top_tags` | 1.00 | 0.805 | 1 |
| SQL | lib/topic_query.rb:570 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.590 | 1 |
| SQL | lib/topic_query.rb:572 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.791 | 1 |
| Topic Eager Load | lib/topic_query.rb:570 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.777 | 1 |
| Topic Eager Load | lib/topic_query.rb:572 `TopicQuery#prioritize_pinned_topics` | 1.00 | 1.040 | 1 |
| Assignment Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.071 | 1 |
| Group Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.068 | 1 |
| Group Load | plugins/discourse-assign/plugin.rb:215 `block (2 levels) in Plugin::Instance#activate!` | 1.00 | 0.057 | 1 |
| Group Pluck | plugins/discourse-assign/lib/discourse_assign/guardian_extensions.rb:19 `DiscourseAssign::GuardianExtensions#can_assign_globally?` | 1.00 | 0.102 | 1 |
| Topic Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.122 | 1 |
| User Load | plugins/discourse-assign/plugin.rb:209 `Enumerable#group_by` | 1.00 | 0.053 | 1 |
| User Load | plugins/discourse-assign/plugin.rb:212 `block (2 levels) in Plugin::Instance#activate!` | 1.00 | 0.041 | 1 |
| TopicCustomField Pluck | app/models/concerns/has_custom_fields.rb:165 `HasCustomFields::ClassMethods#preload_custom_fields` | 1.00 | 0.103 | 1 |
| DiscourseReactions::Reaction Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.052 | 1 |
| DiscourseReactions::ReactionUser Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.049 | 1 |
| PostAction Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.139 | 1 |
| PostAction Load | plugins/discourse-reactions/lib/discourse_reactions/topic_view_serializer_extension.rb:18 `Enumerable#reduce` | 1.00 | 0.303 | 1 |
| User Load | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:11 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.050 | 1 |
| User Pluck | app/models/user.rb:728 `User#ignored_user_ids` | 1.00 | 0.088 | 1 |
| raw PG (async_exec) | plugins/discourse-reactions/lib/discourse_reactions/reactions_serializer_helpers.rb:39 `DiscourseReactions::ReactionsSerializerHelpers.preload_post_reactions` | 1.00 | 0.404 | 1 |
| raw PG (async_exec) | plugins/discourse-reactions/lib/discourse_reactions/topic_view_serializer_extension.rb:46 `TopicViewSerializer.posts_reaction_users_count` | 1.00 | 0.375 | 1 |
| DiscourseSolved::SolvedTopic Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.082 | 1 |
| DiscourseSolved::SolvedTopic Pluck | plugins/discourse-solved/plugin.rb:475 `block (2 levels) in Plugin::Instance#activate!` | 1.00 | 0.240 | 1 |
| DiscourseSolved::TopicAnswer Load | app/models/topic_list.rb:164 `TopicList#load_topics` | 1.00 | 0.046 | 1 |
| DiscourseTopicVoting::TopicVoteCount Load | lib/topic_query.rb:570 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.043 | 1 |
| DiscourseTopicVoting::TopicVoteCount Load | lib/topic_query.rb:572 `TopicQuery#prioritize_pinned_topics` | 1.00 | 0.059 | 1 |
| raw PG (query) | lib/scheduler/defer.rb:148 `Scheduler::Deferrable#do_work` | 0.25 | 0.153 | 1 |

## Response byte fingerprints

- P1: 63555 bytes, SHA-256 `1da44c7b42cd8c8856bab28ec7512069efc28d0c195ab0fed7327c53331512db`; before/after byte-identical: **yes**.
- P2: 64103 bytes, SHA-256 `cb8059c013a5f36df763153a0ed964f61a84ed5bf3fe8edd3bff3363e8dd8fc8`; before/after byte-identical: **yes**.
