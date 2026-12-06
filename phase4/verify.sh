#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
bash phase1-exec.sh 'Phase 4 focused Rails specs and lint' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -e
  files=$(git diff --name-only 1e2e11407f71a262e3a54d4856da0f0fe688ed3b -- "*.rb" Gemfile)
  test -n "$files"
  bundle check
  bundle exec stree check $files
  bundle exec rubocop $files
  git diff --check 1e2e11407f71a262e3a54d4856da0f0fe688ed3b
  bin/rspec spec/lib/topic_query_spec.rb spec/models/topic_list_spec.rb spec/lib/topic_list_data spec/integration/activerecord_preventing_writes_spec.rb
'
