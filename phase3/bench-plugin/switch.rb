# frozen_string_literal: true

module QsqlTopicListPhase3
  # qsql's default (1000, like Rails' statement_limit). The full parity/perturbation
  # suite used 46 names on one connection; override only to force eviction.
  MAX_PREPARED = Integer(ENV.fetch("QSQL_PHASE3_MAX_PREPARED", Qsql::DB::MAX_PREPARED.to_s))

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

      return super unless TopicListData::Compatibility.supported?

      # This fixture is single-site. Borrow the same configured pool lease as Rails;
      # the standard Rails executor releases the lease at the end of the request.
      TopicListData.with_db(QsqlTopicListPhase3.leased_db(prepare: mode == "native-prepared")) { super }
    end
  end

  class << self
    def leased_db(prepare:)
      pg = ActiveRecord::Base.lease_connection.raw_connection
      db = if prepare
        Qsql.connect(pg, max_prepared: MAX_PREPARED)
      else
        # The same PG lease is reused across arms; qsql.connect deliberately
        # returns one wrapper per PG connection. An unprepared wrapper keeps
        # separate type/signature state and creates no prepared statements.
        @unprepared ||= ObjectSpace::WeakKeyMap.new
        @unprepared[pg] ||= Qsql::DB.new(pg, prepare: false)
      end
      db
    end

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
      ActiveRecord::Base.connection_pool.with_connection do |adapter|
        Qsql.boot!(Qsql.connect(adapter.raw_connection, max_prepared: MAX_PREPARED))
      end
      TopicListData::Compatibility.prime_theme_cache!
      Rails.application.singleton_class.prepend(RequestSwitch)
    end
  end
end
