# frozen_string_literal: true
abort "Not benchmark production" unless Rails.env.production? &&
  ActiveRecord::Base.connection_db_config.database == "discourse_qsql_production"
User.real.where("id BETWEEN 1 AND 30").find_each { |user| user.activate unless user.email_confirmed? }
Group.refresh_automatic_groups!
