#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
umask 077
bash phase1-exec.sh 'audit core and plugin source at pinned revision' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -e
  git diff --check
  git status --short
  d=plugins/discourse-qsql-bench
  git -C "$d/vendor/qsql" diff --check
  git -C "$d/vendor/qsql" status --short
  sha256sum "$d"/phase2/{adapter,access,auth_data,topic_data,plugin_data}.rb "$d"/verify/*.rb
  show() { printf "\n--- %s ---\n" "$1"; nl -ba "$1" | sed -n "$2"; }
  show app/models/user_auth_token.rb "6,49p;140,203p;228,302p"
  show lib/auth/default_current_user_provider.rb "90,175p;228,282p;408,418p"
  show app/models/user.rb "616,628p;1228,1255p;1636,1657p"
  show app/controllers/application_controller.rb "48,61p;95,109p"
  show lib/theme_resolver.rb "1,62p"
  show lib/guardian/category_guardian.rb "45,91p"
  show lib/guardian/tag_guardian.rb "1,62p"
  show lib/guardian/topic_guardian.rb "1,85p"
  show app/models/topic_list.rb "8,37p;82,174p"
  show lib/topic_query.rb "305,307p;535,591p;629,656p;754,772p;831,903p"
  show lib/discourse_plugin_registry.rb "294,335p"
  rg -n "UserVisit\.|:user_seen|increment_visits|log_visit|schedule_visit" lib auth app plugins -g "*.rb" -g "!*_spec.rb" -g "!**/vendor/**" -g "!**/discourse-qsql-bench/**" 2>/dev/null || true
  rg -n "def group_ids|def user_spam_stats|def all_flags|register_modifier\(.*topic_query|results_filter_callbacks|TopicList\.on_preload|register_topic_list_preload_user_ids|register_topic_preloader_associations" \
    app lib plugins/{boards,discourse-ai,discourse-assign,discourse-events,discourse-reactions,discourse-solved,discourse-topic-voting} -g "*.rb" -g "!*_spec.rb"
' > artifacts/verify/audit-source.txt
