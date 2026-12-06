# frozen_string_literal: true

# Loaded explicitly by the benchmark runner after the normal production Rails boot;
# the experiment cannot select the alternate path on the normal site server.
require_relative "../vendor/qsql/lib/qsql"
require_relative "auth_data"
require_relative "access"
require_relative "topic_data"
require_relative "plugin_data"

module Phase2
  PATHS = ["", "page=1"].freeze
  MODES = %w[prepared unprepared rewritten_ar].freeze
  NO_EXTRA_TYPES = {}.freeze
  TOPIC_EXTRA_TYPES = { "current_user_voted" => ActiveModel::Type::Value.new }.freeze

  class << self
    def boot!
      return if @dbs
      abort "Not the dedicated production fixture" unless Rails.env.production? &&
        ActiveRecord::Base.connection_db_config.database == "discourse_qsql_production"

      config = ActiveRecord::Base.connection_db_config.configuration_hash
      connection = { dbname: config.fetch(:database), host: config.fetch(:socket), port: config[:port] || 5432,
                     user: config.fetch(:username), connect_timeout: config[:connect_timeout] }
      @dbs = MODES.to_h do |mode|
        [mode, mode == "rewritten_ar" ? QsqlTopicListVerify::ArExecutor.new : Qsql.connect(PG.connect(**connection), prepare: mode == "prepared")]
      end
      Qsql.boot!(@dbs.fetch("prepared"))
      @prepared_sql = Qsql.queries.flat_map(&:known_statements).to_h { |statement| [statement.pg_name, statement.sql] }
      # Warm schema and model attribute type metadata outside captured requests.
      schema_names = %w[UserAuthToken User UserOption Group Topic Post Category Upload TopicThumbnail OptimizedImage
        TopicTag Tag TopicUser CategoryUser DismissedTopicUser AiSummary Assignment PostAction
        DiscourseSolved::SolvedTopic DiscourseSolved::TopicAnswer DiscourseTopicVoting::TopicVoteCount
        DiscourseReactions::Reaction DiscourseReactions::ReactionUser Boards::Board Boards::Card Boards::Column]
      schema_names.each { |name| name.constantize.attribute_types }
      AuthData.install!
      Access.install!
      PluginData.install!
      TopicData.install!
      Rails.application.singleton_class.prepend(RequestSwitch)
      ApplicationController.prepend(SerializeTiming)
      TopicQuery.prepend(TopicQueryTiming)
      TopicList.prepend(TopicListTiming)
      ActiveRecord::Relation.prepend(RelationTiming)
      MiniSqlMultisiteConnection.prepend(MiniSqlTiming)
      ActiveRecord::ConnectionAdapters::PostgreSQLAdapter.prepend(ArExecutionTiming)
    end

    def active? = !!Thread.current[:phase2_qsql_db]
    def db = Thread.current[:phase2_qsql_db]
    def connection(mode) = @dbs.fetch(mode)
    def prepared_sql(name) = @prepared_sql[name]

    # The legacy serializer/plugin contract consumes Rails model methods. These
    # are transient read models initialized from qsql result rows, not AR queries.
    def hydrate(row, model)
      return unless row
      columns = row.to_h.transform_keys!(&:to_s)
      column_types = model == Topic && columns.key?("current_user_voted") ? TOPIC_EXTRA_TYPES : NO_EXTRA_TYPES
      model.instantiate(columns, column_types)
    end

    def record(statement, model, **binds)
      measure(:data) { hydrate(statement.call(db, **binds), model) }
    end

    def rows(statement, model, **binds)
      measure(:data) { statement.call(db, **binds).map { |row| hydrate(row, model) } }
    end

    def set(record, association, value)
      record.association(association).target = value
      value
    end

    # Exclusive categories: a lazy DB read inside a serializer counts as data,
    # not serialization. No clock reads or allocations on the uninstrumented path.
    def measure(kind)
      profile = Thread.current[:phase2_spans]
      return yield unless profile
      previous = profile[:current]
      return yield if previous == kind
      now = monotonic_ns
      finish_span(profile, previous, now)
      profile[:start] = now
      profile[:current] = kind
      switched = true
      yield
    ensure
      if switched
        stop = monotonic_ns
        finish_span(profile, kind, stop)
        profile[:start] = stop
        profile[:current] = previous
      end
    end

    def finish_span(profile, kind, stop)
      start = profile[:start]
      profile[kind] += stop - start
      profile[:spans][kind] << [start, stop] if kind != :rest
    end

    def monotonic_ns = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)

    def with_measurements
      started = monotonic_ns
      old = Thread.current[:phase2_spans]
      profile = { start: started, current: :rest, rest: 0, data: 0, serialization: 0, spans: { data: [], serialization: [] } }
      Thread.current[:phase2_spans] = profile
      ret = yield
      elapsed = monotonic_ns - started
      [ret, { request_ns: elapsed, data_ns: profile[:data], serialization_ns: profile[:serialization],
              rest_ns: elapsed - profile[:data] - profile[:serialization],
              data_spans: profile[:spans][:data], serialization_spans: profile[:spans][:serialization] }]
    ensure
      Thread.current[:phase2_spans] = old
    end
  end

  module RequestSwitch
    def call(env)
      mode = env["HTTP_X_QSQL_BENCH"]
      return super unless mode && MODES.include?(mode)
      unless env["REQUEST_METHOD"] == "GET" && env["PATH_INFO"] == "/latest.json" && PATHS.include?(env["QUERY_STRING"].to_s) &&
             env["REMOTE_ADDR"] == "127.0.0.1" && env["HTTP_X_REQUESTED_WITH"] == "XMLHttpRequest" &&
             !env["HTTP_API_KEY"] && !env["HTTP_USER_API_KEY"] && !env["HTTP_X_SHARED_SESSION_KEY"] && !env["HTTP_DISCOURSE_PRESENT"]
        return [400, { "Content-Type" => "text/plain" }, ["Unsupported benchmark request"]]
      end
      old = Thread.current[:phase2_qsql_db]
      Thread.current[:phase2_qsql_db] = Phase2.connection(mode)
      switched = true
      super
    ensure
      Thread.current[:phase2_qsql_db] = old if switched
    end
  end

  module SerializeTiming
    def serialize_data(...)
      Phase2.measure(:serialization) { super }
    end

    def render_json_dump(...)
      Phase2.measure(:serialization) { super }
    end
  end

  module TopicQueryTiming
    def list_latest(...)
      Phase2.measure(:data) { super }
    end
  end

  module TopicListTiming
    def load_topics(...)
      Phase2.measure(:data) { super }
    end
  end

  module RelationTiming
    def exec_queries(...)
      Phase2.measure(:data) { super }
    end

    def pluck(...)
      Phase2.measure(:data) { super }
    end

    def exists?(...)
      Phase2.measure(:data) { super }
    end

    private :exec_queries
  end

  module ArExecutionTiming
    def internal_exec_query(...)
      Phase2.measure(:data) { super }
    end
  end

  module MiniSqlTiming
    def run(...)
      Phase2.measure(:data) { super }
    end
  end
end
