#!/usr/bin/env bash
set -euo pipefail
mode=${1:-all}
case "$mode" in smoke|parity|inventory|timed|all) ;; *) exit 2;; esac
bash phase1-exec.sh "phase 2 $mode" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  dir=plugins/discourse-qsql-bench
  source "$dir/production.env"
  export QSQL_RESTRICTED_CATEGORY_ID=11
  bundle exec rails runner --skip-executor "$dir/phase2/run.rb" "$1"
' bash "$mode"
