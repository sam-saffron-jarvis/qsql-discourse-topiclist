# frozen_string_literal: true

module QsqlTopicListPhase3
  module RequestSwitch
    def call(env)
      mode = env["HTTP_X_QSQL_BENCH"]
      return super unless %w[phase3-native native-prepared native-unprepared].include?(mode)

      unless env["REQUEST_METHOD"] == "GET" && env["PATH_INFO"] == "/latest.json" &&
             Phase2::PATHS.include?(env["QUERY_STRING"].to_s) && env["REMOTE_ADDR"] == "127.0.0.1" &&
             env["HTTP_X_REQUESTED_WITH"] == "XMLHttpRequest" &&
             !env["HTTP_API_KEY"] && !env["HTTP_USER_API_KEY"] && !env["HTTP_X_SHARED_SESSION_KEY"] && !env["HTTP_DISCOURSE_PRESENT"]
        return [400, { "Content-Type" => "text/plain" }, ["Unsupported benchmark request"]]
      end

      return super unless TopicListData::Compatibility.supported?

      previous = Thread.current[:qsql_sequential_page]
      Thread.current[:qsql_sequential_page] = mode == "phase3-native"
      switched = true
      Qsql.with do |db|
        TopicListData.with_db(mode == "native-unprepared" ? db.unprepared : db) { super }
      end
    ensure
      Thread.current[:qsql_sequential_page] = previous if switched
    end
  end

  def self.boot!
    abort "Not the dedicated production fixture" unless Rails.env.production? &&
      ActiveRecord::Base.connection_db_config.database == "discourse_qsql_production"

    TopicListData::Compatibility.prime_theme_cache!
    Rails.application.singleton_class.prepend(RequestSwitch)
  end
end
