# frozen_string_literal: true

require "json"

abort "Not benchmark production" unless Rails.env.production? &&
  ActiveRecord::Base.connection_db_config.database == "discourse_qsql_production"

connection = ActiveRecord::Base.connection
pool = ActiveRecord::Base.connection_pool
middleware = Rails.application.middleware.map { |entry| entry.klass.name }
viewer = User.find_by!(username: "qsql_viewer")
admin = User.find_by!(username: "qsql_steward")
newcomer = User.find_by!(username: "qsql_newcomer")
restricted = Category.find_by!(name: "Committee Room")
raise "Expected real restricted category" unless restricted.read_restricted?
raise "Expected viewer access" unless viewer.guardian.can_see?(restricted)
raise "Expected no newcomer access" if newcomer.guardian.can_see?(restricted)
raise "Expected staff fixture" unless admin.admin?
raise "Expected fixture email activation" unless [viewer, admin, newcomer].all?(&:email_confirmed?)
raise "Expected warmed gist visibility" unless viewer.guardian.can_see_gists?
raise "Unexpected plugin set" unless Discourse.plugins.size == 48
raise "Development middleware present" if middleware.grep(/MiniProfiler|BetterErrors|WebConsole|EmberCli|Reloader/i).any?
raise "YJIT not enabled" unless RubyVM::YJIT.enabled?
raise "Unexpected prepared statements" unless connection.prepared_statements == false

context = pool.migration_context
applied = context.get_all_versions
pending = context.migrations.reject { |migration| applied.include?(migration.version) }
raise "Pending migrations: #{pending.map(&:name).join(', ')}" unless pending.empty?

snapshot = {
  postgres: connection.select_value("SHOW server_version"),
  rails: Rails.version,
  environment: Rails.env.to_s,
  eager_load: Rails.application.config.eager_load,
  cache_classes: Rails.application.config.cache_classes,
  enable_reloading: Rails.application.config.enable_reloading,
  cache_store: Rails.cache.class.name,
  yjit: RubyVM::YJIT.enabled?,
  rails_static_assets: Rails.application.config.public_file_server.enabled,
  sprockets_compile: Rails.application.config.assets.compile,
  force_https: SiteSetting.force_https,
  database_config: pool.db_config.configuration_hash.except(:password, :url),
  pg_prepared_statements_effective: connection.prepared_statements,
  pg_connection_socket: connection.raw_connection.host,
  pg_connection_port: connection.raw_connection.port,
  pg_migrations_applied: applied.size,
  pg_migrations_pending: pending.size,
  redis_db: GlobalSetting.redis_db,
  sidekiq_redis_db: Discourse.sidekiq_redis_config[:db],
  message_bus_redis_db: GlobalSetting.message_bus_redis_db,
  plugins_loaded: Discourse.plugins.map { |plugin| File.basename(File.dirname(plugin.path)) }.sort,
  users: [viewer, admin, newcomer].map { |user| { username: user.username, id: user.id, trust_level: user.trust_level, admin: user.admin?, restricted_access: user.guardian.can_see?(restricted) } },
  restricted_category_id: restricted.id,
  viewer_can_see_gists: viewer.guardian.can_see_gists?,
  middleware: middleware,
}
puts JSON.pretty_generate(snapshot)
