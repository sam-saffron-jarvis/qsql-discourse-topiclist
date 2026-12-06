#!/usr/bin/env bash
set -euo pipefail
mode=${1:-smoke}
case "$mode" in smoke|timed|inventory|all) ;; *) echo 'Use smoke, timed, inventory or all' >&2; exit 2;; esac
for f in bench.rb verify-setup.rb; do
  bash phase1-exec.sh "upload $f" -i -u discourse -w /var/www/discourse qsql-topiclist bash -lc "cat > plugins/discourse-qsql-bench/$f" < "$f"
done
bash phase1-exec.sh "run production $mode" -u discourse -w /var/www/discourse qsql-topiclist bash -lc '
  set -eo pipefail
  dir=plugins/discourse-qsql-bench
  source "$dir/production.env"
  if [ "$1" = smoke ]; then
    bundle exec rails runner --skip-executor "$dir/verify-setup.rb" > "$dir/setup.json"
  fi
  QSQL_RESTRICTED_CATEGORY_ID=$(psql "$DISCOURSE_DB_NAME" -Atc "select id from categories where name = '\''Committee Room'\''")
  export QSQL_RESTRICTED_CATEGORY_ID
  bundle exec rails runner --skip-executor "$dir/bench.rb" "$1"
' bash "$mode"
