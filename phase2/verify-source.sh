#!/usr/bin/env bash
set -euo pipefail
# From the Jarvis workspace, only after the measurement lease has finished.
bash phase1-exec.sh 'check pinned qsql and untouched tracked Discourse trees' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  dir=plugins/discourse-qsql-bench
  git diff --check
  test -z "$(git status --porcelain)"
  git -C "$dir/vendor/qsql" diff --check
  test -z "$(git -C "$dir/vendor/qsql" status --porcelain)"
  test "$(git -C "$dir/vendor/qsql" rev-parse HEAD)" = "$1"
  git -C "$dir/vendor/qsql" diff HEAD --
' bash "$(cat phase2/QSQL_REV)" > phase2/qsql.patch
sha256sum bench.rb phase2/{adapter,access,auth_data,topic_data,plugin_data,measure,redis_proof,run}.rb > phase2/local-source.sha256
bash phase1-exec.sh 'fingerprint installed benchmark source' -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  cd plugins/discourse-qsql-bench
  sha256sum bench.rb phase2/{adapter,access,auth_data,topic_data,plugin_data,measure,redis_proof,run}.rb
' > phase2/container-source.sha256
cmp phase2/local-source.sha256 phase2/container-source.sha256
