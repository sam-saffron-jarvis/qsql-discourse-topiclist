# frozen_string_literal: true

# name: discourse-qsql-bench
# about: Opt the benchmark site into the stock first-post topic-list reactions integration.
# version: 0.1

# Bundled Reactions exposes this configuration hook but does not turn it on for
# the stock list; sites using topic-list reactions opt in via an integration.
after_initialize do
  register_modifier(:include_discourse_reactions_data_on_topic_list) { |_value, _user| true }
end
