# frozen_string_literal: true

module QsqlTopicListPhase3
  # Load the exact sequential Page, declarations and extension loaders from the
  # predecessor commit. Isolate constants, not the Rack app or PostgreSQL lease.
  # Shared middleware, auth, renderer and qsql version are the Phase 4 versions.
  module Legacy
    REVISION = "d176082b9908328157a15f20cd058a6daa53f081"
    TREE = "1e2e11407f71a262e3a54d4856da0f0fe688ed3b"
    SOURCES = {
      "boards/lib/boards" => %w[latest_queries latest],
      "discourse-ai/lib/summarization" => %w[latest_queries latest],
      "discourse-assign/lib/discourse_assign" => %w[topic_list_queries assignment_permissions helpers],
      "discourse-events/lib/discourse_events" => %w[latest_queries latest],
      "discourse-post-voting/lib/post_voting" => %w[latest],
      "discourse-reactions/lib/discourse_reactions" => %w[topic_list_queries reactions_serializer_helpers],
      "discourse-solved/lib/discourse_solved" => %w[latest_queries latest],
      "discourse-topic-voting/lib/discourse_topic_voting" => %w[latest_queries latest],
    }.freeze

    module TopicListData
      Access = ::TopicListData::Access
      def self.db = ::TopicListData.db
      def self.extensions = @extensions
      def self.reject_undeclared_field!(...) = ::TopicListData.reject_undeclared_field!(...)
    end

    module DiscourseAi
      module Summarization
        def self.display_locale_for(...) = ::DiscourseAi::Summarization.display_locale_for(...)
      end
    end

    module DiscourseEvents
      Events = ::DiscourseEvents::Events
    end

    module DiscourseReactions
      Reaction = ::DiscourseReactions::Reaction
    end

    module DiscourseSolved
      EMPTY_BOX_ON_UNSOLVED_CUSTOM_FIELD = ::DiscourseSolved::EMPTY_BOX_ON_UNSOLVED_CUSTOM_FIELD
      ENABLE_ACCEPTED_ANSWERS_CUSTOM_FIELD = ::DiscourseSolved::ENABLE_ACCEPTED_ANSWERS_CUSTOM_FIELD
    end

    def self.boot!
      sources = %w[categories_queries media_queries topics_queries users_queries topics page].map do |name|
        "lib/topic_list_data/#{name}.rb"
      end
      sources += SOURCES.flat_map { |dir, names| names.map { |name| "plugins/#{dir}/#{name}.rb" } }
      sources.each do |path|
        code, status = Open3.capture2("git", "show", "#{TREE}:#{path}", chdir: Rails.root.to_s)
        raise "Could not load #{path} from #{REVISION}" unless status.success?

        code = code.sub(/^  class Page$/, "  class Page < ::TopicListData::Page") if path.end_with?("/page.rb")
        code = code.gsub(/^require_relative "latest_queries"$/, "")
        module_eval(code, "#{path}@#{REVISION}", 1)
      end
      extensions = ::TopicListData.extensions.transform_values do |extension|
        copy = extension.dup
        copy.loader = extension.loader.name.split("::").inject(self) { |mod, name| mod.const_get(name, false) }
        copy.freeze
      end
      TopicListData.instance_variable_set(:@extensions, extensions.freeze)
      Qsql.with do |db|
        Qsql.queries.select { |query| query.name.start_with?("#{name}::") }.each do |query|
          query.known_statements.each { |statement| statement.compile!(db) }
        end
      end
      ActiveRecord::Base.connection_pool.release_connection
      ::TopicListData::Page.singleton_class.prepend(PageSwitch)
    end

    module PageSwitch
      def load(...)
        return super unless Thread.current[:qsql_sequential_page]

        Legacy::TopicListData::Page.load(...)
      end
    end
  end
end
