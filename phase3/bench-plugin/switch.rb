# frozen_string_literal: true

module QsqlTopicListPhase3
  # Runner-only switch, before authentication. The frozen Phase 2 switch still
  # handles `prepared`, and no header still runs the original Rails path.
  module RequestSwitch
    def call(env)
      mode = env["HTTP_X_QSQL_BENCH"]
      return super unless mode == "native-prepared" || mode == "native-unprepared"

      unless env["REQUEST_METHOD"] == "GET" && env["PATH_INFO"] == "/latest.json" &&
             Phase2::PATHS.include?(env["QUERY_STRING"].to_s) && env["REMOTE_ADDR"] == "127.0.0.1" &&
             env["HTTP_X_REQUESTED_WITH"] == "XMLHttpRequest" &&
             !env["HTTP_API_KEY"] && !env["HTTP_USER_API_KEY"] && !env["HTTP_X_SHARED_SESSION_KEY"] && !env["HTTP_DISCOURSE_PRESENT"]
        return [400, { "Content-Type" => "text/plain" }, ["Unsupported benchmark request"]]
      end

      TopicListData.with_db(QsqlTopicListPhase3.connections.fetch(mode)) { super }
    end
  end

  class << self
    attr_reader :connections

    def open_pg
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      PG.connect(
        dbname: config.fetch(:database), host: config.fetch(:socket), port: config[:port] || 5432,
        user: config.fetch(:username), connect_timeout: config[:connect_timeout],
      )
    end

    def boot!
      TopicListData.load_queries!
      Phase2.boot! # Includes the dedicated production fixture guard.
      @connections = {
        "native-prepared" => Qsql.connect(open_pg, prepare: true),
        "native-unprepared" => Qsql.connect(open_pg, prepare: false),
      }.freeze
      Qsql.boot!(@connections.fetch("native-prepared"))
      Rails.application.singleton_class.prepend(RequestSwitch)
    end
  end
end
