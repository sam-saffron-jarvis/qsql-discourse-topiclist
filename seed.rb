# frozen_string_literal: true

require "digest"
require "zlib"

abort "Not the dedicated production database" unless Rails.env.production? &&
  ActiveRecord::Base.connection_db_config.database == "discourse_qsql_production"
abort "Fixtures already exist; rebuild the dedicated database to repeat the seed" if
  User.exists?(username_lower: "qsql_viewer")

BASE_TIME = Time.utc(2026, 12, 5, 12)
PASSWORD = ENV.fetch("QSQL_PASSWORD", "QsqlPhaseOne!Bench927")
THUMBNAIL_SIZES = [[320, 180], [640, 360]].freeze

# Credential-dependent, external-service and developer-only features are deliberately omitted.
ENABLE = %i[
  discourse_automation_enabled blog_enabled boards_enabled chat_enabled checklist_enabled
  discourse_adplugin_enabled affiliate_enabled discourse_ai_enabled assign_enabled cakeday_enabled
  chat_integration_enabled data_explorer_enabled details_enabled discourse_events_enabled
  discourse_gamification_enabled discourse_graphviz_enabled lazy_videos_enabled
  discourse_local_dates_enabled discourse_math_enabled discourse_narrative_bot_enabled
  policy_enabled post_voting_enabled presence_enabled discourse_reactions_enabled
  discourse_rewind_enabled rss_polling_enabled solved_enabled discourse_templates_enabled
  topic_voting_enabled user_notes_enabled enable_discourse_workflows enable_markdown_footnotes
  live_enabled poll_enabled spoiler_enabled
].freeze
ENABLE.each { |setting| SiteSetting.public_send("#{setting}=", true) }
SiteSetting.title = "The Bench Workshop"
SiteSetting.disable_emails = "yes"
SiteSetting.tagging_enabled = true
SiteSetting.allow_solved_on_all_topics = true
SiteSetting.assigns_public = true
SiteSetting.enable_assign_status = true
SiteSetting.discourse_post_event_enabled = true
SiteSetting.sort_categories_by_event_start_date_enabled = true
SiteSetting.create_thumbnails = true
unique_posts_mins = SiteSetting.unique_posts_mins
SiteSetting.unique_posts_mins = 0

model = LlmModel.find_or_create_by!(name: "qsql-local-fixture") do |m|
  m.display_name = "Offline benchmark fixture (never called)"
  m.provider = "open_ai"
  m.tokenizer = "DiscourseAi::Tokenizer::OpenAiTokenizer"
  m.api_key = "only-a-fixture"
  m.url = "http://127.0.0.1:9/v1/chat/completions"
  m.max_prompt_tokens = 32_000
end
SiteSetting.ai_default_llm_model = model.id.to_s
SiteSetting.ai_summarization_enabled = true
# Enable the gist setting only after creating posts; no external AI jobs are needed.
SiteSetting.ai_summary_gists_enabled = false

# A normal persisted theme modifier activates genuine thumbnail and excerpt serialization.
theme = Theme.find(SiteSetting.default_theme_id)
modifier = theme.theme_modifier_set
modifier.topic_thumbnail_sizes = THUMBNAIL_SIZES
modifier.serialize_topic_excerpts = true
modifier.save!

rng = Random.new(61206)
first_posts = []
categories = []
counts = nil

# A valid, deterministic RGB PNG, generated locally with no network or extra toolchain.
def synthetic_png(seed)
  width = 960
  height = 600
  chunk = ->(type, content) { [content.bytesize].pack("N") + type + content + [Zlib.crc32(type + content)].pack("N") }
  scanlines = height.times.map do |y|
    "\x00".b + width.times.map { |x| [(x / 10 + seed * 25) % 256, (y / 8 + seed * 6) % 256, (x / 6 + y / 6 + seed * 12) % 256].pack("C3") }.join
  end.join
  "\x89PNG\r\n\x1a\n".b + chunk.call("IHDR", [width, height, 8, 2, 0, 0, 0].pack("NNC5")) +
    chunk.call("IDAT", Zlib.deflate(scanlines)) + chunk.call("IEND", "".b)
end

names = ["Avery Chen", "Morgan Li", "Jo Patel", "Nora Ellis", "Ravi Shah", "Leila Ahmed",
         "Parker Ng", "Maya Rivera", "Owen Park", "Tess Kim", "Noah Singh", "Samira Cole",
         "Jules Wang", "Alex Reed", "Sofia Lin", "Eli Rossi", "Kai Wong", "Amira Ford",
         "Remy Silva", "Inez Yu", "Jamie Wu", "Arun Das", "Eva Blake", "Robin Ito", "Ana Costa",
         "Ari Clarke", "Zoe Bennett", "Milo Jones", "Taylor Brooks", "Nico Scott"]
subjects = ["workbench lighting", "a wall-mounted tool rail", "the community repair cafe", "soldering station ventilation",
            "shared laser cutter settings", "a printed cable bracket", "quiet dust extraction", "the workshop inventory",
            "reclaiming plywood", "a weekend safety induction", "bench power supplies", "a mobile clamp rack",
            "hand plane sharpening", "a low-cost parts washer", "the monthly tool swap", "an enclosure temperature logger",
            "drill press runout", "the lending-library labels", "a folding assembly table", "noise at the north entrance"]
angles = ["Field notes", "What worked for you", "Troubleshooting", "Planning notes", "Lessons learned"]
opening = ["I wrote up the latest changes after trying them in the shared space",
           "I am comparing the options before buying parts this weekend",
           "Several people asked for a single place to keep notes and measurements",
           "The first attempt was promising but exposed a trade-off worth discussing",
           "This is a follow-up to the conversation after last month's open workshop"]
reply_text = ["I measured mine this morning and got similar results once everything warmed up.",
              "Our group tried this last winter. The cheap version held up much better than expected.",
              "Worth checking the clearance before ordering anything; the drawing is easy to misread.",
              "That matches what I saw at the lab. I can bring the spare parts on Wednesday.",
              "Thanks for posting the details. We should add the final measurements to the workshop notes.",
              "Another option is to borrow the test equipment first and decide once we know the numbers.",
              "I found the maintenance log from last summer. It makes the change in results easier to explain."]

ActiveRecord::Base.transaction do
  people = names.each_with_index.map do |name, i|
    username = case i
    when 0 then "qsql_viewer"
    when 1 then "qsql_steward"
    when 29 then "qsql_newcomer"
    else name.downcase.tr(" ", "_")
    end
    person = User.create!(username: username, name: name, email: "#{username}@example.test", password: PASSWORD,
                 active: true, approved: true, admin: i == 1,
                 trust_level: i == 0 ? 2 : (i == 29 ? 0 : (i % 4)),
                 created_at: i == 29 ? BASE_TIME : BASE_TIME - (60 + i * 7).days,
                 last_seen_at: BASE_TIME, first_seen_at: BASE_TIME - (i == 29 ? 0 : 60).days)
    person.activate
    person
  end
  viewer, admin = people.first(2)
  Group.refresh_automatic_groups!
  bookmark_manager = BookmarkManager.new(viewer)
  crew = Group.create!(name: "workshop_committee", full_name: "Workshop Committee", assignable_level: 1)
  ([viewer, admin] + people[4, 8]).each { |user| crew.add(user) }
  SiteSetting.assign_allowed_on_groups = "#{Group::AUTO_GROUPS[:staff]}|#{crew.id}"

  create_category = lambda do |name, color, parent = nil, restricted = false|
    category = Category.new(name:, color:, text_color: "FFFFFF", user: admin, parent_category: parent)
    category.set_permissions(crew.name => :full) if restricted
    category.save!
    categories << category
    category
  end
  workshop = create_category.call("Workshop", "0088CC")
  projects = create_category.call("Projects", "3AB54A")
  help = create_category.call("Help Desk", "BF6C3C", workshop)
  builds = create_category.call("Build Logs", "8161AE", projects)
  ideas = create_category.call("Ideas & Requests", "E79400", projects)
  events = create_category.call("Meetups & Events", "C73155")
  committee = create_category.call("Committee Room", "405874", nil, true)
  [ideas, projects, workshop].each { |category| DiscourseTopicVoting::CategorySetting.create!(category:) }
  events.custom_fields["sort_topics_by_event_start_date"] = true
  events.save!
  SiteSetting.events_calendar_categories = events.id.to_s

  tags = %w[tools advice workshop meetup safety design budget materials repairs electronics woodworking printing
             announcement accessibility].map { |name| Tag.create!(name: name) }
  board = Boards::Board.create!(name: "Workshop improvements", created_by: admin)
  permission_rows = [AccessControlList.flat_acl_for(admin, Acl::Permissions::OWNER), AccessControlList.flat_acl_for(crew, "view")]
  AccessControlList.bulk_insert_flattened_acl!(AccessControlList.inject_mandatory_acl(permission_rows, board), board, Boards::PLUGIN_NAME)
  columns = ["Planning", "In progress", "Complete"].each_with_index.map { |title, position| board.columns.create!(title:, position:) }

  # Draw thread lengths from a fixed heavy-tailed mix, while tightly controlling
  # where list features appear (including a visible restricted row on each page).
  100.times do |i|
    is_event = [4, 18, 31, 45, 60, 74, 85, 93, 97].include?(i)
    is_policy = [9, 41, 65, 91].include?(i)
    is_poll = [6, 22, 38, 52, 70, 88, 96].include?(i)
    is_image = (i % 5 == 1 || i == 98)
    is_post_voting = [12, 27, 40, 56, 67, 78, 90, 99].include?(i)
    category = if is_event then events
    elsif i % 11 == 3 then committee
    else [workshop, projects, help, builds, ideas][i % 5]
    end
    pool = category == committee ? ([viewer, admin] + people[4, 8]) : people[0...29]
    author = is_policy || is_event || is_poll ? admin : pool.sample(random: rng)
    title = "#{angles[i / subjects.length]}: #{subjects[i % subjects.length]}"
    raw = "#{opening[i % opening.size]}. This thread is about #{subjects[i % subjects.length]}. " \
          "The aim is to have something that works in the shared workshop, rather than only on one person's bench. " \
          "If you have tried a similar setup, please share what you kept and what you would change."
    raw += "\n\n[poll]\n* Keep the current setup\n* Run a four-week pilot\n* Replace it in stages\n[/poll]" if is_poll
    raw += "\n\n[policy group=workshop_committee]\nRead the checklist before closing the workshop.\n[/policy]" if is_policy
    upload = nil
    if is_image
      Tempfile.create(["qsql-fixture", ".png"]) do |image|
        image.binmode
        image.write(synthetic_png(i % 4))
        image.rewind
        upload = UploadCreator.new(image, "workshop-sketch-#{i % 4}.png").create_for(author.id)
      end
      raise upload.errors.full_messages.join(", ") unless upload.persisted?
      raw += "\n\n![Workshop layout sketch|960x600](#{upload.short_url})"
    end
    date = BASE_TIME - (99 - i) * 19.hours
    opts = { title:, raw:, category: category.id, created_at: date, skip_rate_limits: true, skip_jobs: true,
             tags: tags.sample(1 + i % 3, random: rng).map(&:name) }
    opts[:subtype] = Topic::POST_VOTING_SUBTYPE if is_post_voting
    if [14, 59, 87].include?(i)
      opts[:pinned_at] = date
      opts[:pinned_globally] = [59, 87].include?(i)
    end
    first = PostCreator.create!(author, opts)
    topic = first.topic
    first_posts << first.id
    topic.update_columns(locale: "en", views: 20 + rng.rand(3500), image_upload_id: upload&.id)

    reply_count = case rng.rand(100)
    when 0...12 then 0
    when 12...52 then rng.rand(1..4)
    when 52...82 then rng.rand(5..9)
    when 82...96 then rng.rand(10..18)
    else rng.rand(22..41)
    end
    reply_count = [reply_count, 1].max if i % 4 == 0 || is_post_voting
    replies = reply_count.times.map do |j|
      person = pool[(i + j * 7 + 4) % pool.length]
      message = "#{reply_text[(i + j) % reply_text.length]} For #{subjects[i % subjects.length]}, " \
                "my note #{j + 1} is to retest the #{%w[fit wiring controls finish measurements][j % 5]} first."
      PostCreator.create!(person, raw: message, topic_id: topic.id, skip_rate_limits: true,
                          skip_jobs: true, created_at: date + (j + 1) * 9.minutes)
    end

    if i % 6 != 0
      read_number = [1, 2, replies.length + 1, replies.length / 2 + 1][i % 4].clamp(1, replies.length + 1)
      level = %i[regular tracking watching muted regular regular][i % 6]
      topic_user = TopicUser.find_or_initialize_by(topic_id: topic.id, user_id: viewer.id)
      topic_user.update!(last_read_post_number: read_number, first_visited_at: date + 10.minutes,
                         last_visited_at: date + 2.hours, notification_level: TopicUser.notification_levels[level],
                         notifications_reason_id: TopicUser.notification_reasons[:user_changed])
    end
    if i % 7 == 0
      bookmarkable = i.even? ? topic : first
      bookmark = bookmark_manager.create_for(bookmarkable_id: bookmarkable.id,
                                              bookmarkable_type: bookmarkable.class.name,
                                              name: "Workshop follow-up #{i + 1}")
      raise "Could not create fixture bookmark: #{bookmark_manager.errors.full_messages}" unless bookmark.is_a?(Bookmark) && bookmark.persisted?
    end
    ([first] + replies).each_with_index do |post, j|
      next unless j == 0 || (i + j) % 4 == 0
      (pool - [post.user]).sample(1 + (i + j) % 3, random: rng).each do |fan|
        PostAction.create!(user: fan, post: post,
                           post_action_type_id: PostActionType::LIKE_POST_ACTION_ID, created_at: date + 3.hours)
      end
    end
    if i % 3 == 0
      reactor = (pool - [author]).find { |person| !PostAction.exists?(user: person, post: first) }
      DiscourseReactions::ReactionManager.new(reaction_value: %w[clap hugs laughing][(i / 3) % 3], user: reactor, post: first).toggle!
    end
    if i % 4 == 0 && replies.first
      solved = DiscourseSolved::SolvedTopic.create!(topic: topic)
      solved.topic_answers.create!(post: replies.first, accepter: author)
    end
    if i % 4 == 1
      Assignment.create!(topic:, target: topic, assigned_by_user: admin,
                         assigned_to: i % 8 == 1 ? people[5] : crew, active: true, status: "In Progress")
    end
    if [ideas, projects, workshop].include?(category)
      voters = ([viewer] + people[2, 7]).rotate(i % 8).first(1 + i % 6)
      voters.each { |user| DiscourseTopicVoting::Vote.create!(user:, topic:) }
      DiscourseTopicVoting::TopicVoteCount.create!(topic:, votes_count: voters.size)
    end
    if is_post_voting
      voted_post = replies.find { |reply| reply.user != viewer } || first
      voter = (pool - [voted_post.user]).first
      PostVotingVote.create!(votable: voted_post, user: voter, direction: "up")
    end
    if is_poll
      poll = Poll.find_by!(post_id: first.id)
      [viewer, people[4], people[9]].zip(poll.poll_options.order(:id)).each do |user, option|
        PollVote.create!(poll:, poll_option: option, user: user)
      end
    end
    if is_event
      event_class = DiscourseEvents::Events::Event
      starts = BASE_TIME + (i - 79).days
      event_class.create!(id: first.id, name: "Workshop: #{subjects[i % subjects.length]}",
                          original_starts_at: starts, original_ends_at: starts + 90.minutes,
                          status: event_class.statuses[:public])
    end
    if is_policy
      policy = PostPolicy.create!(post: first)
      policy.groups << crew
    end
    if i % 9 == 0
      column = columns[i % 3]
      Boards::Card.create!(board:, column:, topic:, card_type: :topic, position: i)
    end
    if i % 5 == 2
      gist = "#{author.name} shares practical options for #{subjects[i % subjects.length]}. The group compares cost, access and maintenance."
      AiSummary.create!(target: topic, summary_type: :gist, origin: :human,
                        locale: "en", summarized_text: gist, algorithm: "offline-fixture",
                        original_content_sha: Digest::SHA256.hexdigest(raw), highest_target_number: replies.size + 1)
    end
    puts "seeded #{i + 1} topics" if (i + 1) % 10 == 0
  end

  CategoryUser.set_notification_level_for_category(viewer, CategoryUser.notification_levels[:tracking], help.id)
  TagUser.change(viewer.id, tags.first.id, TagUser.notification_levels[:watching])
  counts = { viewer_id: viewer.id, admin_id: admin.id, newcomer_id: people.last.id,
             restricted_category_id: committee.id, category_ids: categories.map(&:id), first_post_ids: first_posts }
end

SiteSetting.unique_posts_mins = unique_posts_mins
SiteSetting.ai_summary_gists_enabled = true
first_posts.each do |post_id|
  topic = Post.find(post_id).topic
  next unless topic.image_upload_id
  topic.generate_thumbnails!(extra_sizes: THUMBNAIL_SIZES)
end

ids = Post.where(id: first_posts).pluck(:topic_id)
threads = Topic.where(id: ids)
counts.merge!(fixtures: {
  topics: ids.size, users: names.size, posts: Post.where(topic_id: ids).count,
  min_posts: threads.minimum(:highest_post_number), max_posts: threads.maximum(:highest_post_number),
  like_actions: PostAction.where(post_id: Post.where(topic_id: ids).select(:id), post_action_type_id: PostActionType::LIKE_POST_ACTION_ID).count,
  restricted_topics: threads.where(category_id: counts[:restricted_category_id]).count,
  tagged_topics: TopicTag.where(topic_id: ids).distinct.count(:topic_id), tags: Tag.count,
  image_topics: threads.where.not(image_upload_id: nil).count, thumbnail_rows: TopicThumbnail.count,
  globally_pinned: threads.where(pinned_globally: true).count, pinned: threads.where.not(pinned_at: nil).count,
  viewer_topic_user_rows: TopicUser.where(topic_id: ids, user_id: counts[:viewer_id]).count,
  viewer_notification_levels: TopicUser.where(topic_id: ids, user_id: counts[:viewer_id]).group(:notification_level).count,
  bookmarks: Bookmark.where(user_id: counts[:viewer_id]).count,
  solved: DiscourseSolved::SolvedTopic.where(topic_id: ids).count, assignments: Assignment.where(topic_id: ids).count,
  topic_votes: DiscourseTopicVoting::Vote.where(topic_id: ids).count, post_votes: PostVotingVote.count,
  reactions: DiscourseReactions::Reaction.count, polls: Poll.where(post_id: first_posts).count,
  poll_votes: PollVote.count, events: DiscourseEvents::Events::Event.where(id: first_posts).count,
  policy_posts: PostPolicy.where(post_id: first_posts).count, gists: AiSummary.where(target_type: "Topic", target_id: ids).count,
  board_cards: Boards::Card.where(topic_id: ids).count,
})
counts[:plugin_states] = Discourse.plugins.to_h { |plugin| [plugin.name, { directory: File.basename(File.dirname(plugin.path)), enabled: plugin.enabled? }] }
counts[:theme] = { id: theme.id, name: theme.name, thumbnail_sizes: THUMBNAIL_SIZES, excerpts: true }
File.write(Rails.root.join("plugins/discourse-qsql-bench/fixtures.json"), JSON.pretty_generate(counts) + "\n")
puts JSON.pretty_generate(counts.except(:first_post_ids, :plugin_states))
